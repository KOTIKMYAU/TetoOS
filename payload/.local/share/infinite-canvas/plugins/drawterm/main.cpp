// drawterm: mod+drag on the empty desktop draws a rectangle, release opens a terminal filling it

#include <algorithm>
#include <array>
#include <optional>
#include <chrono>
#include <cmath>
#include <cstring>
#include <format>
#include <string>

#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/config/ConfigValue.hpp>
#include <hyprland/src/config/supplementary/executor/Executor.hpp>
#include <hyprland/src/config/values/types/BoolValue.hpp>
#include <hyprland/src/config/values/types/ColorValue.hpp>
#include <hyprland/src/config/values/types/FloatValue.hpp>
#include <hyprland/src/config/values/types/IntValue.hpp>
#include <hyprland/src/config/values/types/StringValue.hpp>
#include <hyprland/src/desktop/state/ViewHitTester.hpp>
#include <hyprland/src/desktop/state/ViewState.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/event/EventBus.hpp>
#include <hyprland/src/keybinds/Resolver.hpp>
#include <hyprland/src/managers/SessionLockManager.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/output/Monitor.hpp>
#include <hyprland/src/layout/LayoutManager.hpp>
#include <hyprland/src/layout/target/Target.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/render/pass/RectPassElement.hpp>
#include <hyprland/protocols/wlr-layer-shell-unstable-v1.hpp>
#include <hyprland/src/state/MonitorQuery.hpp>
#include <hyprland/src/state/MonitorState.hpp>

inline HANDLE PHANDLE = nullptr;

static struct {
    SP<Config::Values::CBoolValue>   enabled;
    SP<Config::Values::CStringValue> mods;
    SP<Config::Values::CIntValue>    button;
    SP<Config::Values::CStringValue> command;
    SP<Config::Values::CColorValue>  color;
    SP<Config::Values::CFloatValue>  opacity;
    SP<Config::Values::CIntValue>    rounding;
    SP<Config::Values::CBoolValue>   blur;
    SP<Config::Values::CIntValue>    minSize;
    SP<Config::Values::CIntValue>    inset;
    SP<Config::Values::CBoolValue>   floating;
} g_cfg;

static struct {
    bool         active = false;
    PHLMONITORREF monitor;
    Vector2D     start, cur; // global logical px
    CBox         lastDamage;
    int          spawned = 0, cancelled = 0;
    std::string  last;
    double       zoom = 1.0; // canvaszoom factor on the monitor at selection start
    int64_t      pendingPid = 0;
    Vector2D     pendingPos; // global world px of the window's top-left
    std::chrono::steady_clock::time_point pendingUntil;
} g_s;

static CHyprSignalListener g_buttonListener, g_moveListener, g_keyListener, g_renderListener, g_openListener;
static SP<IPC::Socket1::SCommand> g_cmd;

static constexpr uint32_t KEY_ESCAPE = 1;

// selection box clamped to its monitor (global logical px)
static CBox selection() {
    const auto MON = g_s.monitor.lock();
    Vector2D   a = g_s.start, b = g_s.cur;
    if (MON) {
        const Vector2D lo = MON->m_position, hi = MON->m_position + MON->m_size;
        b = {std::clamp(b.x, lo.x, hi.x), std::clamp(b.y, lo.y, hi.y)};
    }
    return CBox{std::min(a.x, b.x), std::min(a.y, b.y), std::abs(b.x - a.x), std::abs(b.y - a.y)}.round();
}

static void damage() {
    CBox box = selection();
    box.expand(2);
    if (!g_s.lastDamage.empty())
        g_pHyprRenderer->damageBox(g_s.lastDamage);
    g_pHyprRenderer->damageBox(box);
    g_s.lastDamage = box;
}

static Input::ModifierMask relevantMods(Input::ModifierMask m) {
    // caps lock and num lock never matter
    return Input::ModifierMask{sc<uint8_t>(sc<uint8_t>(m) & ~(sc<uint8_t>(Input::HL_MODIFIER_CAPS) | sc<uint8_t>(Input::HL_MODIFIER_MOD2)))};
}

// nothing but wallpaper / bottom-layer widgets under the cursor
static bool emptyAt(const Vector2D& pos, const PHLMONITOR& mon) {
    const auto& HT = Desktop::viewState()->hitTest();
    if (HT.windowAt(pos, Desktop::View::RESERVED_EXTENTS | Desktop::View::INPUT_EXTENTS | Desktop::View::ALLOW_FLOATING))
        return false;
    for (const auto L : {ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, ZWLR_LAYER_SHELL_V1_LAYER_TOP}) {
        Vector2D local;
        PHLLS    ls;
        if (HT.layerSurfaceAt(pos, &mon->m_layerSurfaceLayers[L], &local, &ls))
            return false;
    }
    return true;
}

// canvaszoom (if loaded) on this monitor: {zoom, tx, ty}
static std::optional<std::array<double, 3>> zoomState(const PHLMONITOR& mon) {
    const std::string R = HyprlandAPI::invokeHyprctlCommand("canvaszoom", "get");
    auto num = [&](const char* key) -> std::optional<double> {
        const auto i = R.find(std::format("\"{}\":", key));
        if (i == std::string::npos)
            return std::nullopt;
        try {
            return std::stod(R.substr(i + std::strlen(key) + 3));
        } catch (...) { return std::nullopt; }
    };
    if (R.find("\"active\":true") == std::string::npos || R.find(std::format("\"monitor\":\"{}\"", mon->m_name)) == std::string::npos)
        return std::nullopt;
    const auto Z = num("zoom"), TX = num("tx"), TY = num("ty");
    if (!Z || !TX || !TY || *Z <= 0)
        return std::nullopt;
    return std::array<double, 3>{*Z, *TX, *TY};
}

// screen point of this monitor -> world point, so the window lands where it was drawn
static Vector2D toWorld(const PHLMONITOR& mon, const Vector2D& p) {
    const auto Z = zoomState(mon);
    return Z ? mon->m_position + (p - mon->m_position - Vector2D{(*Z)[1], (*Z)[2]}) / (*Z)[0] : p;
}

static int insetPx() {
    static auto PBORDER = CConfigValue<Config::INTEGER>("general:border_size");
    return g_cfg.inset->value() >= 0 ? g_cfg.inset->value() : *PBORDER;
}

static void finish(bool spawn) {
    if (!g_s.active)
        return;
    damage();
    g_s.active     = false;
    g_s.lastDamage = {};
    const auto MON = g_s.monitor.lock();
    const CBox SEL = selection();

    if (!spawn || !MON) {
        g_s.cancelled++;
        return;
    }
    if (SEL.w < g_cfg.minSize->value() || SEL.h < g_cfg.minSize->value()) {
        g_s.cancelled++;
        g_s.last = std::format("too small {:.0f}x{:.0f}", SEL.w, SEL.h);
        return;
    }

    const int INSET = insetPx();

    // window content box (borders sit in the inset), monitor-relative world px
    const Vector2D TL = toWorld(MON, SEL.pos()), BR = toWorld(MON, SEL.pos() + SEL.size());
    const Vector2D POS  = (TL - MON->m_position + Vector2D{INSET, INSET}).round();
    const Vector2D SIZE = (BR - TL - Vector2D{INSET * 2, INSET * 2}).round();
    if (SIZE.x < 10 || SIZE.y < 10) {
        g_s.cancelled++;
        return;
    }

    const std::string RULES = g_cfg.floating->value() ? std::format("[float; size {:.0f} {:.0f}; move {:.0f} {:.0f}] ", SIZE.x, SIZE.y, POS.x, POS.y) : "";
    g_s.last                = RULES + g_cfg.command->value();
    const auto PID          = Config::Supplementary::executor()->spawn(g_s.last);
    if (!PID || !*PID)
        return;
    g_s.spawned++;
    if (g_cfg.floating->value()) {
        g_s.pendingPid   = *PID;
        g_s.pendingPos   = MON->m_position + POS;
        g_s.pendingUntil = std::chrono::steady_clock::now() + std::chrono::seconds(15);
    }
}

// new_float_force_onscreen pulls windows drawn off the unzoomed screen back in: put ours where it was drawn
static void onOpen(PHLWINDOW w) {
    if (!g_s.pendingPid || !w || w->backend().pid() != g_s.pendingPid)
        return;
    const bool LIVE = std::chrono::steady_clock::now() < g_s.pendingUntil;
    g_s.pendingPid  = 0;
    const auto T    = w->layoutTarget();
    if (!LIVE || !T || !w->isFloating())
        return;
    const Vector2D D = (g_s.pendingPos - T->position().pos()).round();
    if (D.x == 0 && D.y == 0)
        return;
    g_layoutManager->moveTarget(D, T);
    w->positionAnimation()->warp();
}

static void onButton(IPointer::SButtonEvent e, Event::SCallbackInfo& info) {
    if (g_s.active) {
        if (e.button == sc<uint32_t>(g_cfg.button->value())) {
            info.cancelled = true;
            if (e.state == WL_POINTER_BUTTON_STATE_RELEASED)
                finish(true);
        } else if (e.state == WL_POINTER_BUTTON_STATE_PRESSED) {
            // another button aborts the selection
            info.cancelled = true;
            finish(false);
        }
        return;
    }

    if (e.state != WL_POINTER_BUTTON_STATE_PRESSED || !g_cfg.enabled->value() || e.button != sc<uint32_t>(g_cfg.button->value()))
        return;
    if (g_pSessionLockManager && g_pSessionLockManager->isSessionLocked())
        return;
    if (relevantMods(g_pInputManager->getModsFromAllKBs()) != relevantMods(Keybinds::modMaskFromString(g_cfg.mods->value())))
        return;

    const Vector2D POS = g_pInputManager->getMouseCoordsInternal();
    const auto     MON = State::monitorState()->query().vec(POS).run();
    if (!MON || !emptyAt(POS, MON))
        return; // a window/bar is there: the normal bind (drag) handles it

    info.cancelled = true;
    g_s.active     = true;
    g_s.monitor    = MON;
    g_s.start = g_s.cur = POS;
    const auto Z        = zoomState(MON);
    g_s.zoom            = Z ? (*Z)[0] : 1.0;
    g_s.lastDamage      = {};
    damage();
}

static void onMove(Vector2D pos, Event::SCallbackInfo&) {
    if (!g_s.active)
        return;
    g_s.cur = g_pInputManager->getMouseCoordsInternal();
    damage();
}

static void onKey(IKeyboard::SKeyEvent e, Event::SCallbackInfo& info) {
    if (!g_s.active || e.keycode != KEY_ESCAPE)
        return;
    info.cancelled = true;
    if (e.state == WL_KEYBOARD_KEY_STATE_PRESSED)
        finish(false);
}

static void onRender(const Event::SRenderStageEvent& ev) {
    if (!g_s.active || ev.stage != RENDER_POST_WINDOWS || !ev.context || !ev.monitor || ev.monitor != g_s.monitor.lock())
        return;
    const auto& MON = ev.monitor;
    CBox        box = selection();
    if (box.w < 1 || box.h < 1)
        return;
    box.translate(-MON->m_position).scale(MON->m_scale).round();

    // -1 = the outer edge of a window border: window rounding + border, same squircle correction as Hyprland
    static auto PROUNDING = CConfigValue<Config::INTEGER>("decoration:rounding");
    static auto PPOWER    = CConfigValue<Config::FLOAT>("decoration:rounding_power");
    const float POWER     = *PPOWER;
    double      radius    = g_cfg.rounding->value();
    if (radius < 0) {
        const double BASE = *PROUNDING, B = insetPx();
        radius            = BASE <= 0 ? 0 : BASE + B - B * (M_SQRT2 - 1) * std::max(2.0 - POWER, 0.0);
    }

    CRectPassElement::SRectData data;
    data.box           = box;
    data.color         = CHyprColor(sc<uint64_t>(g_cfg.color->value()));
    data.color.a      *= std::clamp<double>(g_cfg.opacity->value(), 0.0, 1.0);
    data.round         = std::max(0.0, radius) * g_s.zoom * MON->m_scale;
    data.roundingPower = POWER;
    if (g_cfg.blur->value()) {
        data.blur           = true;
        data.blurPatternBox = box;
    }
    Render::IHyprRenderer::addPassElement(ev.context->get(), makeUnique<CRectPassElement>(data));
}

static std::string status() {
    const CBox S = selection();
    return std::format("enabled {}\nmods {}\nbutton {}\ncommand {}\nactive {}\nselection {:.0f} {:.0f} {:.0f} {:.0f}\nspawned {}\ncancelled {}\nlast {}\n", g_cfg.enabled->value() ? 1 : 0,
                       g_cfg.mods->value(), g_cfg.button->value(), g_cfg.command->value(), g_s.active ? 1 : 0, S.x, S.y, S.w, S.h, g_s.spawned, g_s.cancelled, g_s.last);
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    PHANDLE = handle;

    if (std::string{__hyprland_api_get_hash()} != std::string{__hyprland_api_get_client_hash()}) {
        HyprlandAPI::addNotification(PHANDLE, "[drawterm] built for a different Hyprland: rebuild it", CHyprColor{1.0, 0.3, 0.3, 1.0}, 8000);
        throw std::runtime_error("drawterm: version mismatch");
    }

    using namespace Config::Values;
    g_cfg.enabled  = makeShared<CBoolValue>("plugin:drawterm:enabled", "Draw a rectangle on empty desktop to open a terminal there", true);
    g_cfg.mods     = makeShared<CStringValue>("plugin:drawterm:mods", "Modifiers held while dragging (same syntax as binds)", "SUPER");
    g_cfg.button   = makeShared<CIntValue>("plugin:drawterm:button", "Mouse button (272 left, 273 right, 274 middle)", 272, SIntValueOptions{.min = 0, .max = 1000});
    g_cfg.command  = makeShared<CStringValue>("plugin:drawterm:command", "Command launched in the rectangle", "kitty");
    g_cfg.color    = makeShared<CColorValue>("plugin:drawterm:color", "Rectangle fill (its alpha counts too)", 0xff000000);
    g_cfg.opacity  = makeShared<CFloatValue>("plugin:drawterm:opacity", "Rectangle opacity 0-1 (multiplies the colour alpha)", 0.4F, SFloatValueOptions{.min = 0.F, .max = 1.F});
    g_cfg.rounding = makeShared<CIntValue>("plugin:drawterm:rounding", "Rectangle corner radius (px, -1 = like the windows)", -1, SIntValueOptions{.min = -1, .max = 200});
    g_cfg.blur     = makeShared<CBoolValue>("plugin:drawterm:blur", "Blur behind the rectangle", false);
    g_cfg.minSize  = makeShared<CIntValue>("plugin:drawterm:min_size", "Smaller rectangles (px) open nothing", 40, SIntValueOptions{.min = 0, .max = 10000});
    g_cfg.inset    = makeShared<CIntValue>("plugin:drawterm:inset", "Space kept for the window borders (px, -1 = general:border_size)", -1, SIntValueOptions{.min = -1, .max = 200});
    g_cfg.floating = makeShared<CBoolValue>("plugin:drawterm:floating", "Open floating at the rectangle (false = just run the command)", true);
    for (const SP<IValue>& v : std::initializer_list<SP<IValue>>{g_cfg.enabled, g_cfg.mods, g_cfg.button, g_cfg.command, g_cfg.color, g_cfg.opacity, g_cfg.rounding, g_cfg.blur, g_cfg.minSize,
                                                                   g_cfg.inset, g_cfg.floating})
        HyprlandAPI::addConfigValueV2(PHANDLE, v);

    g_buttonListener = Event::bus()->m_events.input.mouse.button.listen(onButton);
    g_moveListener   = Event::bus()->m_events.input.mouse.move.listen(onMove);
    g_keyListener    = Event::bus()->m_events.input.keyboard.key.listen(onKey);
    g_renderListener = Event::bus()->m_events.render.stage.listen(onRender);
    g_openListener   = Event::bus()->m_events.window.open.listen(onOpen);

    g_cmd = HyprlandAPI::registerHyprCtlCommand(PHANDLE, IPC::Socket1::SCommand{
                                                             .name    = "drawterm",
                                                             .match   = IPC::Socket1::COMMAND_MATCH_PREFIX,
                                                             .handler = [](const IPC::Socket1::SRequest&) { return IPC::Socket1::SResponse{status()}; },
                                                         });

    HyprlandAPI::reloadConfig();
    return {"drawterm", "Draw a rectangle on the empty desktop to open a terminal in it", "near", "1.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    if (g_s.active)
        finish(false);
    g_buttonListener.reset();
    g_moveListener.reset();
    g_keyListener.reset();
    g_renderListener.reset();
    g_openListener.reset();
    if (g_cmd)
        HyprlandAPI::unregisterHyprCtlCommand(PHANDLE, g_cmd);
    g_cmd.reset();
}
