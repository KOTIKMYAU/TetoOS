// touchcanvas: touchpad pan / pinch zoom of the infinite desktop with a gesture HUD

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <format>
#include <optional>
#include <sstream>
#include <string>
#include <vector>

#include <sys/socket.h>
#include <sys/un.h>

#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/config/ConfigValue.hpp>
#include <hyprland/src/config/values/types/BoolValue.hpp>
#include <hyprland/src/config/values/types/ColorValue.hpp>
#include <hyprland/src/config/values/types/FloatValue.hpp>
#include <hyprland/src/config/values/types/IntValue.hpp>
#include <hyprland/src/config/values/types/StringValue.hpp>
#include <hyprland/src/devices/IPointer.hpp>
#include <hyprland/src/event/EventBus.hpp>
#include <hyprland/src/keybinds/Resolver.hpp>
#include <hyprland/src/managers/SessionLockManager.hpp>
#include <hyprland/src/managers/eventLoop/EventLoopManager.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/output/Monitor.hpp>
#include <hyprland/src/plugins/HookSystem.hpp>
#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/render/pass/RectPassElement.hpp>
#include <hyprland/src/state/MonitorQuery.hpp>
#include <hyprland/src/state/MonitorState.hpp>

inline HANDLE PHANDLE = nullptr;
using Clock           = std::chrono::steady_clock;

static struct {
    SP<Config::Values::CBoolValue>   enabled;
    SP<Config::Values::CStringValue> mods;
    SP<Config::Values::CBoolValue>   pan;
    SP<Config::Values::CBoolValue>   scrollPan;
    SP<Config::Values::CBoolValue>   pinch;
    SP<Config::Values::CFloatValue>  panSpeed;
    SP<Config::Values::CFloatValue>  pinchSpeed;
    SP<Config::Values::CBoolValue>   hud;
    SP<Config::Values::CStringValue> hudPos;
    SP<Config::Values::CIntValue>    hudMargin;
    SP<Config::Values::CFloatValue>  hudScale;
    SP<Config::Values::CIntValue>    hudHold;
    SP<Config::Values::CColorValue>  color;
    SP<Config::Values::CFloatValue>  opacity;
    SP<Config::Values::CIntValue>    rounding;
    SP<Config::Values::CBoolValue>   blur;
    SP<Config::Values::CBoolValue>   invert;
    SP<Config::Values::CColorValue>  fg;
} g_cfg;

enum eMode : uint8_t {
    MODE_NONE = 0,
    MODE_PAN,
    MODE_SCROLL,
    MODE_PINCH,
};

static struct {
    // gesture
    bool              pinching = false;
    double            pinchZ0 = 1.0, pinchScale = 1.0, pinchRot = 0.0, zoomTarget = 1.0;
    PHLMONITORREF     pinchMon;
    unsigned long     panEvents = 0, scrollEvents = 0, pinchEvents = 0, viaDaemon = 0, viaPlugin = 0;
    std::string       last;
    // hud
    eMode             mode = MODE_NONE;
    PHLMONITORREF     mon;
    float             alpha     = 0.F;
    bool              shown     = false;
    Clock::time_point lastEvent, lastTick;
    Vector2D          finger; // HUD pad px from the pad center (logical)
    Vector2D          total; // screen px panned in this gesture
    CBox              lastDamage;
} g_s;

static CHyprSignalListener g_pinchBegin, g_pinchUpdate, g_pinchEnd, g_axisListener, g_renderListener;
static CFunctionHook*      g_hMouseMoved = nullptr;
static wl_event_source*    g_hudTimer    = nullptr;
static SP<IPC::Socket1::SCommand> g_cmd;

static std::string runtimeDir() {
    const char* rt = getenv("XDG_RUNTIME_DIR");
    return rt && *rt ? rt : "/tmp";
}

static Input::ModifierMask relevantMods(Input::ModifierMask m) {
    // caps lock and num lock never matter
    return Input::ModifierMask{sc<uint8_t>(sc<uint8_t>(m) & ~(sc<uint8_t>(Input::HL_MODIFIER_CAPS) | sc<uint8_t>(Input::HL_MODIFIER_MOD2)))};
}

static bool modsHeld() {
    if (!g_cfg.enabled->value())
        return false;
    if (g_pSessionLockManager && g_pSessionLockManager->isSessionLocked())
        return false;
    return relevantMods(g_pInputManager->getModsFromAllKBs()) == relevantMods(Keybinds::modMaskFromString(g_cfg.mods->value()));
}

static bool isTouchpad(const SP<IPointer>& dev) {
    if (!dev)
        return false;
    if (dev->m_isTouchpad)
        return true;
    // libinput reports no size for a few old touchpads: fall back to the name
    std::string n = dev->m_deviceName;
    std::ranges::transform(n, n.begin(), [](unsigned char c) { return std::tolower(c); });
    for (const char* k : {"touchpad", "trackpad", "clickpad", "glidepoint"})
        if (n.contains(k))
            return true;
    return false;
}

static PHLMONITOR cursorMonitor() {
    return State::monitorState()->query().vec(g_pInputManager->getMouseCoordsInternal()).run();
}

// ── canvaszoom / daemon ──
static std::optional<double> zoomField(const std::string& key) {
    const std::string R = HyprlandAPI::invokeHyprctlCommand("canvaszoom", "get");
    const auto        i = R.find(std::format("\"{}\":", key));
    if (i == std::string::npos)
        return std::nullopt;
    try {
        return std::stod(R.substr(i + key.size() + 3));
    } catch (...) { return std::nullopt; }
}

// canvas.invert_pan, passed by the Lua config
static bool inverted() {
    return g_cfg.invert->value();
}

// screen px; the daemon adds them to its Super+Alt pan (same inertia and inverse setting as the mouse)
static bool sendToDaemon(const Vector2D& d) {
    static int         fd = -1;
    static sockaddr_un addr{};
    if (fd < 0) {
        fd              = socket(AF_UNIX, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
        addr.sun_family = AF_UNIX;
        const char* ovr = getenv("TOUCHCANVAS_DAEMON_SOCK"); // override the socket path
        snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", ovr && *ovr ? ovr : (runtimeDir() + "/infinite-canvas-touch.sock").c_str());
    }
    if (fd < 0)
        return false;
    const auto msg = std::format("{:.3f} {:.3f}", d.x, d.y);
    return sendto(fd, msg.data(), msg.size(), 0, rc<sockaddr*>(&addr), sizeof(addr)) >= 0;
}

static void panScreen(Vector2D d) {
    d = d * g_cfg.panSpeed->value();
    if (d.x == 0 && d.y == 0)
        return;
    if (sendToDaemon(d)) {
        g_s.viaDaemon++;
        return;
    }
    // no daemon: pan through the plugin (spring, parallax), no inertia
    if (inverted())
        d = -d;
    g_s.viaPlugin++;
    HyprlandAPI::invokeHyprctlCommand("canvaszoom", std::format("pan {:.3f} {:.3f} screen", d.x, d.y));
}

// ── HUD ──
static constexpr double HUD_W = 300, HUD_H = 200, PAD_INSET = 16, DOT_R = 11, PINCH_D0 = 50;

static CBox hudBox(const PHLMONITOR& m) {
    const double S  = std::clamp<double>(g_cfg.hudScale->value(), 0.5, 3.0);
    const double M  = g_cfg.hudMargin->value();
    const auto&  RA = m->m_reservedArea;
    const CBox   WA = {m->m_position.x + RA.left(), m->m_position.y + RA.top(), m->m_size.x - RA.left() - RA.right(), m->m_size.y - RA.top() - RA.bottom()};
    const auto   P  = g_cfg.hudPos->value();
    const double W = HUD_W * S, H = HUD_H * S;
    const double X = P.contains("left") ? WA.x + M : P.contains("center") && !P.contains("right") ? WA.x + (WA.w - W) / 2 : WA.x + WA.w - W - M;
    const double Y = P.contains("top") ? WA.y + M : WA.y + WA.h - H - M;
    return CBox{X, Y, W, H}.round();
}

static void damageHud() {
    const auto M = g_s.mon.lock();
    if (!M)
        return;
    CBox b = hudBox(M);
    b.expand(4);
    if (!g_s.lastDamage.empty() && g_s.lastDamage != b)
        g_pHyprRenderer->damageBox(g_s.lastDamage);
    g_pHyprRenderer->damageBox(b);
    g_s.lastDamage = b;
}

static void kickHud(eMode mode, const PHLMONITOR& mon) {
    if (!g_cfg.hud->value() || !mon)
        return;
    const auto now = Clock::now();
    if (!g_s.shown || g_s.mode != mode || g_s.mon.lock() != mon) {
        if (g_s.mon.lock() != mon && !g_s.lastDamage.empty())
            g_pHyprRenderer->damageBox(g_s.lastDamage);
        if (g_s.mode != mode || !g_s.shown) {
            g_s.finger = {};
            g_s.total = {};
        }
        g_s.mode     = mode;
        g_s.mon      = mon;
        g_s.lastTick = now;
        if (!g_s.shown && g_hudTimer)
            wl_event_source_timer_update(g_hudTimer, 1);
        g_s.shown = true;
    }
    g_s.lastEvent = now;
}

static void moveFinger(const Vector2D& d) {
    const Vector2D HALF = Vector2D{HUD_W / 2 - PAD_INSET - DOT_R * 2 - 5, HUD_H / 2 - PAD_INSET - DOT_R};
    g_s.finger = g_s.finger + d * 0.22;
    g_s.finger = {std::clamp(g_s.finger.x, -HALF.x, HALF.x), std::clamp(g_s.finger.y, -HALF.y, HALF.y)};
}

static int hudTick(void*) {
    const auto  now  = Clock::now();
    const float dt   = std::clamp(std::chrono::duration<float>(now - g_s.lastTick).count(), 0.F, 0.1F);
    g_s.lastTick     = now;
    const auto  idle = std::chrono::duration<float>(now - g_s.lastEvent).count();
    const float hold = g_cfg.hudHold->value() / 1000.F;
    const bool  busy = g_s.pinching || idle < hold;
    // fade in ~120 ms, out ~250 ms
    g_s.alpha = busy ? std::min(1.F, g_s.alpha + dt / 0.12F) : std::max(0.F, g_s.alpha - dt / 0.25F);
    // a resting finger drifts back to the pad center
    if (idle > 0.15F && g_s.mode != MODE_PINCH)
        g_s.finger = g_s.finger * std::exp(-6.0 * dt);
    damageHud();
    if (!busy && g_s.alpha <= 0.F) {
        g_s.shown = false;
        g_s.mode  = MODE_NONE;
        return 0;
    }
    wl_event_source_timer_update(g_hudTimer, 16);
    return 0;
}

static void addRect(const Event::SRenderStageEvent& ev, const CBox& box, CHyprColor c, double round, float power, bool blur = false) {
    CRectPassElement::SRectData d;
    d.box           = box;
    d.color         = c;
    d.round         = std::max(0.0, round);
    d.roundingPower = power;
    if (blur) {
        d.blur           = true;
        d.blurPatternBox = box;
    }
    Render::IHyprRenderer::addPassElement(ev.context->get(), makeUnique<CRectPassElement>(d));
}

static void onRender(const Event::SRenderStageEvent& ev) {
    if (!g_s.shown || g_s.alpha <= 0.F || ev.stage != RENDER_POST_WINDOWS || !ev.context || !ev.monitor || ev.monitor != g_s.mon.lock())
        return;
    const auto&  MON = ev.monitor;
    const double SC  = MON->m_scale;
    const double S   = std::clamp<double>(g_cfg.hudScale->value(), 0.5, 3.0);
    const double K   = S * SC; // HUD logical units -> physical px
    const float  A   = g_s.alpha;

    CBox box = hudBox(MON);
    box.translate(-MON->m_position).scale(SC).round();

    // look of drawterm's rectangle: -1 = window rounding + border, same squircle correction
    static auto PROUNDING = CConfigValue<Config::INTEGER>("decoration:rounding");
    static auto PBORDER   = CConfigValue<Config::INTEGER>("general:border_size");
    static auto PPOWER    = CConfigValue<Config::FLOAT>("decoration:rounding_power");
    const float POWER     = *PPOWER;
    double      radius    = g_cfg.rounding->value();
    if (radius < 0) {
        const double BASE = *PROUNDING, B = *PBORDER;
        radius            = BASE <= 0 ? 0 : BASE + B - B * (M_SQRT2 - 1) * std::max(2.0 - POWER, 0.0);
    }

    CHyprColor bg = CHyprColor(sc<uint64_t>(g_cfg.color->value()));
    bg.a *= std::clamp<double>(g_cfg.opacity->value(), 0.0, 1.0) * A;
    addRect(ev, box, bg, radius * SC, POWER, g_cfg.blur->value());

    CHyprColor fg = CHyprColor(sc<uint64_t>(g_cfg.fg->value()));
    auto       fgA = [&](double a) {
        CHyprColor c = fg;
        c.a *= a * A;
        return c;
    };

    const Vector2D C = box.middle();

    auto dot = [&](const Vector2D& p, double r, double a) {
        addRect(ev, CBox{C.x + p.x * K - r * K, C.y + p.y * K - r * K, 2 * r * K, 2 * r * K}.round(), fgA(a), r * K, 2.F);
    };

    if (g_s.mode == MODE_PINCH) {
        const double   D   = std::clamp(PINCH_D0 * g_s.pinchScale, DOT_R + 2, HUD_W / 2 - PAD_INSET - DOT_R);
        const double   RAD = g_s.pinchRot * M_PI / 180.0;
        const Vector2D U   = {std::cos(RAD), std::sin(RAD)};
        dot(U * D, DOT_R, 0.95);
        dot(U * -D, DOT_R, 0.95);
    } else {
        const Vector2D OFS = g_s.mode == MODE_SCROLL ? Vector2D{DOT_R + 5, 0.0} : Vector2D{};
        dot(g_s.finger - OFS, DOT_R, 0.95);
        if (g_s.mode == MODE_SCROLL)
            dot(g_s.finger + OFS, DOT_R, 0.95);
    }
}

// ── Input ──
static void onPanDelta(const Vector2D& d, eMode mode) {
    const auto M = cursorMonitor();
    panScreen(d);
    kickHud(mode, M);
    moveFinger(d);
    g_s.total = g_s.total + d * g_cfg.panSpeed->value();
}

typedef void (*origMouseMoved)(void*, IPointer::SMotionEvent);
static void hkMouseMoved(void* thisptr, IPointer::SMotionEvent e) {
    if (g_cfg.pan->value() && isTouchpad(e.device) && !g_s.pinching && modsHeld()) {
        // the cursor stays put: the finger drags the canvas
        g_s.panEvents++;
        onPanDelta(e.delta, MODE_PAN);
        return;
    }
    rc<origMouseMoved>(g_hMouseMoved->m_original)(thisptr, e);
}

static void onAxis(IPointer::SAxisEvent e, Event::SCallbackInfo& info) {
    if (!g_cfg.scrollPan->value() || e.source != WL_POINTER_AXIS_SOURCE_FINGER || !modsHeld())
        return;
    info.cancelled = true;
    if (e.delta == 0)
        return;
    // windows follow the fingers whatever the scroll direction setting
    static auto PNATURAL = CConfigValue<Config::INTEGER>("input:touchpad:natural_scroll");
    const double v = *PNATURAL ? -e.delta : e.delta;
    g_s.scrollEvents++;
    onPanDelta(e.axis == WL_POINTER_AXIS_HORIZONTAL_SCROLL ? Vector2D{v, 0.0} : Vector2D{0.0, v}, MODE_SCROLL);
}

static void onPinchBegin(IPointer::SPinchBeginEvent e, Event::SCallbackInfo& info) {
    if (!g_cfg.pinch->value() || !modsHeld())
        return;
    info.cancelled  = true;
    g_s.pinching    = true;
    g_s.pinchMon    = cursorMonitor();
    g_s.pinchZ0     = zoomField("target").value_or(1.0);
    g_s.zoomTarget  = g_s.pinchZ0;
    g_s.pinchScale  = 1.0;
    g_s.pinchRot    = 0.0;
    g_s.last        = std::format("pinch begin fingers {} z0 {:.3f}", e.fingers, g_s.pinchZ0);
    kickHud(MODE_PINCH, g_s.pinchMon.lock());
}

static void onPinchUpdate(IPointer::SPinchUpdateEvent e, Event::SCallbackInfo& info) {
    if (!g_s.pinching)
        return;
    info.cancelled = true;
    g_s.pinchEvents++;
    g_s.pinchScale = e.scale > 0 ? e.scale : g_s.pinchScale;
    g_s.pinchRot += e.rotation;
    const double Z = g_s.pinchZ0 * std::pow(g_s.pinchScale, std::clamp<double>(g_cfg.pinchSpeed->value(), 0.1, 4.0));
    // anchored at the cursor, like Super+wheel
    const auto R = HyprlandAPI::invokeHyprctlCommand("canvaszoom", std::format("set {:.5f}", Z));
    g_s.last       = std::format("pinch scale {:.3f} -> {}", g_s.pinchScale, R);
    g_s.zoomTarget = zoomField("target").value_or(Z);
    kickHud(MODE_PINCH, g_s.pinchMon.lock());
}

static void onPinchEnd(IPointer::SPinchEndEvent e, Event::SCallbackInfo& info) {
    if (!g_s.pinching)
        return;
    info.cancelled = true;
    g_s.pinching   = false;
    g_s.last       = std::format("pinch end cancelled {}", e.cancelled ? 1 : 0);
    g_s.lastEvent  = Clock::now();
}

// ── hyprctl ──
static std::string status() {
    return std::format("enabled {}\nmods {}\npinching {}\nzoom_target {:.4f}\nevents pan {} scroll {} pinch {}\nsent daemon {} plugin {}\nhud shown {} alpha {:.2f} mode {}\nlast {}\n",
                       g_cfg.enabled->value() ? 1 : 0, g_cfg.mods->value(), g_s.pinching ? 1 : 0, g_s.zoomTarget, g_s.panEvents, g_s.scrollEvents, g_s.pinchEvents, g_s.viaDaemon,
                       g_s.viaPlugin, g_s.shown ? 1 : 0, g_s.alpha, (int)g_s.mode, g_s.last);
}

// sim: same code paths as real touchpad events (mods are still checked), for tests without a touchpad
static std::string simCommand(const std::vector<std::string>& a) {
    if (a.size() < 3)
        return "usage: touchcanvas sim motion dx dy | scroll v|h d | pinch begin|update <scale> [rot]|end";
    Event::SCallbackInfo info;
    if (a[2] == "motion" && a.size() >= 5) {
        if (!g_cfg.pan->value() || g_s.pinching || !modsHeld())
            return "ignored: mods not held";
        g_s.panEvents++;
        onPanDelta({std::stod(a[3]), std::stod(a[4])}, MODE_PAN);
        return "ok";
    }
    if (a[2] == "scroll" && a.size() >= 5) {
        IPointer::SAxisEvent e;
        e.source = WL_POINTER_AXIS_SOURCE_FINGER;
        e.axis   = a[3] == "h" ? WL_POINTER_AXIS_HORIZONTAL_SCROLL : WL_POINTER_AXIS_VERTICAL_SCROLL;
        e.delta  = std::stod(a[4]);
        onAxis(e, info);
        return info.cancelled ? "ok" : "ignored";
    }
    if (a[2] == "pinch" && a.size() >= 4) {
        if (a[3] == "begin")
            onPinchBegin({.timeMs = 0, .fingers = 2}, info);
        else if (a[3] == "update" && a.size() >= 5)
            onPinchUpdate({.timeMs = 0, .fingers = 2, .delta = {}, .scale = std::stod(a[4]), .rotation = a.size() >= 6 ? std::stod(a[5]) : 0.0}, info);
        else if (a[3] == "end")
            onPinchEnd({.timeMs = 0, .cancelled = false}, info);
        else
            return "error: pinch begin|update <scale> [rot]|end";
        return info.cancelled ? "ok" : "ignored";
    }
    return "error: bad sim command";
}

static std::string cmdHandler(const std::string& full) {
    std::istringstream       in(full);
    std::vector<std::string> a;
    for (std::string w; in >> w;)
        a.push_back(w);
    try {
        if (a.size() >= 2 && a[1] == "sim")
            return simCommand(a);
    } catch (std::exception& e) { return std::string{"error: "} + e.what(); }
    return status();
}

static CFunctionHook* hookFn(const std::string& name, const std::string& mustContain, void* dst) {
    for (auto const& f : HyprlandAPI::findFunctionsByName(PHANDLE, name)) {
        if (f.demangled.find("::" + name + "(") == std::string::npos || f.demangled.find(mustContain) == std::string::npos)
            continue;
        auto h = HyprlandAPI::createFunctionHook(PHANDLE, f.address, dst);
        if (!h || !h->hook())
            throw std::runtime_error("touchcanvas: failed to hook " + name);
        return h;
    }
    throw std::runtime_error("touchcanvas: symbol not found: " + name);
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    PHANDLE = handle;

    if (std::string{__hyprland_api_get_hash()} != std::string{__hyprland_api_get_client_hash()}) {
        HyprlandAPI::addNotification(PHANDLE, "[touchcanvas] built for a different Hyprland: rebuild it", CHyprColor{1.0, 0.3, 0.3, 1.0}, 8000);
        throw std::runtime_error("touchcanvas: version mismatch");
    }

    using namespace Config::Values;
#define P(k) "plugin:touchcanvas:" k
    g_cfg.enabled   = makeShared<CBoolValue>(P("enabled"), "Touchpad pan/zoom of the infinite desktop", true);
    g_cfg.mods      = makeShared<CStringValue>(P("mods"), "Modifiers held for touchpad pan/zoom (bind syntax)", "SUPER ALT");
    g_cfg.pan       = makeShared<CBoolValue>(P("pan"), "One-finger move pans the canvas", true);
    g_cfg.scrollPan = makeShared<CBoolValue>(P("scroll_pan"), "Two-finger scroll pans the canvas", true);
    g_cfg.pinch     = makeShared<CBoolValue>(P("pinch"), "Pinch zooms the canvas", true);
    g_cfg.panSpeed  = makeShared<CFloatValue>(P("pan_speed"), "Pan speed multiplier", 1.F, SFloatValueOptions{.min = 0.1F, .max = 5.F});
    g_cfg.pinchSpeed = makeShared<CFloatValue>(P("pinch_speed"), "Zoom = start zoom * pinch scale ^ this", 1.F, SFloatValueOptions{.min = 0.1F, .max = 4.F});
    g_cfg.hud       = makeShared<CBoolValue>(P("hud"), "Show the gesture box", true);
    g_cfg.hudPos    = makeShared<CStringValue>(P("hud_position"), "top-left, top-right, bottom-left, bottom-right, top-center, bottom-center", "bottom-right");
    g_cfg.hudMargin = makeShared<CIntValue>(P("hud_margin"), "Gap to the work area edge (px)", 20, SIntValueOptions{.min = 0, .max = 1000});
    g_cfg.hudScale  = makeShared<CFloatValue>(P("hud_scale"), "Box size multiplier", 1.F, SFloatValueOptions{.min = 0.5F, .max = 3.F});
    g_cfg.hudHold   = makeShared<CIntValue>(P("hud_hold"), "ms the box stays after the last event", 900, SIntValueOptions{.min = 0, .max = 10000});
    g_cfg.color     = makeShared<CColorValue>(P("color"), "Box fill (its alpha counts too)", 0xff000000);
    g_cfg.opacity   = makeShared<CFloatValue>(P("opacity"), "Box opacity 0-1", 0.55F, SFloatValueOptions{.min = 0.F, .max = 1.F});
    g_cfg.rounding  = makeShared<CIntValue>(P("rounding"), "Corner radius (px, -1 = like the windows)", -1, SIntValueOptions{.min = -1, .max = 200});
    g_cfg.blur      = makeShared<CBoolValue>(P("blur"), "Blur behind the box", false);
    g_cfg.invert    = makeShared<CBoolValue>(P("invert"), "Reverse the pan direction (canvas.invert_pan)", false);
    g_cfg.fg        = makeShared<CColorValue>(P("fg"), "Finger dots colour", 0xffffffff);
    for (const SP<IValue>& v :
         std::initializer_list<SP<IValue>>{g_cfg.enabled, g_cfg.mods, g_cfg.pan, g_cfg.scrollPan, g_cfg.pinch, g_cfg.panSpeed, g_cfg.pinchSpeed, g_cfg.hud, g_cfg.hudPos, g_cfg.hudMargin,
                                           g_cfg.hudScale, g_cfg.hudHold, g_cfg.color, g_cfg.opacity, g_cfg.rounding, g_cfg.blur, g_cfg.fg, g_cfg.invert})
        HyprlandAPI::addConfigValueV2(PHANDLE, v);
#undef P

    g_hMouseMoved = hookFn("onMouseMoved", "CInputManager::onMouseMoved", (void*)hkMouseMoved);

    g_pinchBegin     = Event::bus()->m_events.gesture.pinch.begin.listen(onPinchBegin);
    g_pinchUpdate    = Event::bus()->m_events.gesture.pinch.update.listen(onPinchUpdate);
    g_pinchEnd       = Event::bus()->m_events.gesture.pinch.end.listen(onPinchEnd);
    g_axisListener   = Event::bus()->m_events.input.mouse.axis.listen(onAxis);
    g_renderListener = Event::bus()->m_events.render.stage.listen(onRender);
    g_hudTimer       = wl_event_loop_add_timer(g_pCompositor->m_wlEventLoop, hudTick, nullptr);

    g_cmd = HyprlandAPI::registerHyprCtlCommand(PHANDLE, IPC::Socket1::SCommand{
                                                             .name    = "touchcanvas",
                                                             .match   = IPC::Socket1::COMMAND_MATCH_PREFIX,
                                                             .handler = [](const IPC::Socket1::SRequest& r) { return IPC::Socket1::SResponse{cmdHandler(r.command)}; },
                                                         });

    HyprlandAPI::reloadConfig();
    return {"touchcanvas", "Touchpad pan/pinch-zoom for the infinite desktop, with a gesture HUD", "near", "1.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    if (!g_s.lastDamage.empty())
        g_pHyprRenderer->damageBox(g_s.lastDamage);
    if (g_hudTimer)
        wl_event_source_remove(g_hudTimer);
    g_hudTimer = nullptr;
    g_pinchBegin.reset();
    g_pinchUpdate.reset();
    g_pinchEnd.reset();
    g_axisListener.reset();
    g_renderListener.reset();
    if (g_cmd)
        HyprlandAPI::unregisterHyprCtlCommand(PHANDLE, g_cmd);
    g_cmd.reset();
}
