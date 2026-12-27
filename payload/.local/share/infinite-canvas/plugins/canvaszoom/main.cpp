// canvaszoom: render-side zoom of the infinite desktop's windows (screen = z * world + t); commands in README

#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/plugins/HookSystem.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/render/scene/SceneSelection.hpp>
#include <hyprland/src/desktop/state/WindowState.hpp>
#include <hyprland/src/render/pass/RendererHintsPassElement.hpp>
#include <hyprland/src/render/pass/TexPassElement.hpp>
#include <hyprland/src/render/pass/BorderPassElement.hpp>
#include <hyprland/src/render/pass/RectPassElement.hpp>
#include <hyprland/src/render/decorations/CHyprDropShadowDecoration.hpp>
#include <hyprland/src/render/decorations/IHyprWindowDecoration.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/desktop/view/WLSurface.hpp>
#include <hyprland/src/desktop/state/ViewHitTester.hpp>
#include <hyprland/src/managers/SeatManager.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/keybinds/Manager.hpp>
#include <hyprland/src/desktop/state/FocusState.hpp>
#include <hyprland/src/desktop/state/GlobalWindowController.hpp>
#include <hyprland/src/managers/eventLoop/EventLoopManager.hpp>
#include <hyprland/src/managers/fullscreen/FullscreenController.hpp>
#include <hyprland/src/layout/LayoutManager.hpp>
#include <hyprland/src/layout/supplementary/DragController.hpp>
#include <hyprland/src/layout/target/Target.hpp>
#include <hyprland/src/layout/space/Space.hpp>
#include <hyprland/src/output/Monitor.hpp>
#include <hyprland/src/state/MonitorState.hpp>
#include <hyprland/src/state/WorkspaceState.hpp>
#include <hyprland/src/workspace/HLWorkspace.hpp>
#include <hyprland/src/pointer/PointerManager.hpp>
#include <hyprland/src/ipc/s1/S1.hpp>
#include <hyprland/src/ipc/s2/S2.hpp>

#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/config/values/types/BoolValue.hpp>
#include <hyprland/src/config/values/types/StringValue.hpp>
#include <hyprland/src/keybinds/Resolver.hpp>
#include <hyprland/src/config/values/types/FloatValue.hpp>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <algorithm>
#include <array>
#include <linux/input-event-codes.h>
#include <chrono>
#include <cmath>
#include <format>
#include <sstream>
#include <unordered_map>

using namespace Hyprutils::Math;

inline HANDLE PHANDLE = nullptr;

// ── Settings ──
static double g_step     = 1.12; // zoom factor per wheel click
static double g_minZoom  = 0.2;
static double g_maxZoom  = 10.0;
static double g_speed    = 16.0; // 1/s, exponential approach in log space (~250 ms)

// ── Per-monitor state ──
struct SZoom {
    double   z = 1.0, target = 1.0;
    Vector2D t;                // translation, logical px, monitor-local
    Vector2D anchorScreen;     // monitor-local screen point kept fixed while animating
    Vector2D anchorWorld;      // monitor-local world point under it
    bool     animating = false;
    bool     bakePending = false;
    bool     bakeAfterDrag = false; // settled during a move/resize drag: bake on release
    bool     tiledReset  = false; // smooth return to 1 queued because the workspace is tiled
    double   speed       = 0;     // 0 = g_speed; the tiled reset animates slower
    // tiled reset: t = t0 * (1 - z) / (1 - z0), so it reaches 0 exactly at z = 1
    bool     tToZero = false;
    Vector2D t0;
    double   z0 = 1.0;
    std::string ws; // workspace whose canvas this zoom/translation belongs to (bake target)
    std::chrono::steady_clock::time_point last;
};
static std::unordered_map<MONITORID, SZoom> g_zoom;
// Running total of the world moves bake() applied (all monitors)
static Vector2D g_bakedTotal;

static bool isIdentity(const SZoom& s) {
    return !s.animating && std::abs(s.z - 1.0) < 1e-6 && std::abs(s.t.x) < 1e-6 && std::abs(s.t.y) < 1e-6;
}

static SZoom* stateFor(const PHLMONITOR& m) {
    if (!m)
        return nullptr;
    auto it = g_zoom.find(m->m_id);
    if (it == g_zoom.end() || isIdentity(it->second))
        return nullptr;
    return &it->second;
}

// The zoom only applies to a normal workspace without a fullscreen window.
static bool workspaceZoomable(const PHLMONITOR& m) {
    if (!m || !m->m_activeWorkspace)
        return false;
    if (m->m_activeWorkspace->type() == Workspace::eWorkspaceType::SPECIAL)
        return false;
    if (Fullscreen::controller()->hasFullscreen(m->m_activeWorkspace))
        return false;
    return true;
}

static SZoom* activeFor(const PHLMONITOR& m) {
    auto s = stateFor(m);
    return (s && workspaceZoomable(m)) ? s : nullptr;
}

static bool windowZoomable(const PHLWINDOW& w, const PHLMONITOR& m) {
    if (!w || !m || !w->m_workspace)
        return false;
    if (w->m_state & Desktop::View::WINDOW_STATE_PINNED)
        return false;
    if (w->m_workspace != m->m_activeWorkspace)
        return false;
    if (Fullscreen::controller()->isFullscreen(w))
        return false;
    return true;
}

// global logical screen point -> global logical world point
static Vector2D toWorld(const PHLMONITOR& m, const SZoom& s, const Vector2D& screen) {
    const Vector2D local = screen - m->m_position;
    return m->m_position + (local - s.t) / s.z;
}
// global logical world box -> global logical screen box
static CBox toScreen(const PHLMONITOR& m, const SZoom& s, const CBox& world) {
    CBox b = world;
    b.x    = m->m_position.x + (world.x - m->m_position.x) * s.z + s.t.x;
    b.y    = m->m_position.y + (world.y - m->m_position.y) * s.z + s.t.y;
    b.w    = world.w * s.z;
    b.h    = world.h * s.z;
    return b;
}

// ── Hooks ──
static CFunctionHook* g_hRenderWsWindows   = nullptr;
static CFunctionHook* g_hShouldRender      = nullptr;
static CFunctionHook* g_hDamageSurface     = nullptr;
static CFunctionHook* g_hDamageWindow      = nullptr;
static CFunctionHook* g_hDamageBox         = nullptr;
static CFunctionHook* g_hWindowAtInternal  = nullptr;
static CFunctionHook* g_hWindowSurfaceAt   = nullptr;
static CFunctionHook* g_hSendPointerMotion = nullptr;
static CFunctionHook* g_hSetPointerFocus   = nullptr;
static CFunctionHook* g_hDragMouseMove     = nullptr;
static CFunctionHook* g_hDragBegin         = nullptr;
static CFunctionHook* g_hDragUpdate        = nullptr;
static CFunctionHook* g_hDragEnd           = nullptr;
static CFunctionHook* g_hMouseCoords       = nullptr;
static CFunctionHook* g_hMouseDown         = nullptr;
static CFunctionHook* g_hBindMouse         = nullptr;
static CFunctionHook* g_hBorderIcon        = nullptr;
static CFunctionHook* g_hPointerPos        = nullptr;
static CFunctionHook* g_hDrawTex           = nullptr;
static CFunctionHook* g_hDrawBorder        = nullptr;
static bool           g_blurFix             = true;
static CFunctionHook* g_hPreDrawTex        = nullptr;
static CFunctionHook* g_hAllClients        = nullptr;
static CFunctionHook* g_hShadow1           = nullptr;
static CFunctionHook* g_hShadow2           = nullptr;
static unsigned long  g_cntAll             = 0;
using origAllClients = void (*)(void*, Render::CRenderContext&, PHLMONITOR, PHLWORKSPACE, const Time::steady_tp&, Render::eSceneMode, const Vector2D&, const float&);
static void hkAllClients(void* thisptr, Render::CRenderContext& ctx, PHLMONITOR m, PHLWORKSPACE ws, const Time::steady_tp& now, Render::eSceneMode mode, const Vector2D& tr, const float& sc) {
    g_cntAll++;
    rc<origAllClients>(g_hAllClients->m_original)(thisptr, ctx, m, ws, now, mode, tr, sc);
}

using origRenderWsWindows   = void (*)(void*, Render::CRenderContext&, PHLMONITOR, PHLWORKSPACE, const Time::steady_tp&, Render::eSceneMode);
using origShouldRender      = bool (*)(void*, PHLWINDOW, PHLMONITOR);
using origDamageSurface     = void (*)(void*, SP<CWLSurfaceResource>, double, double, double);
using origDamageWindow      = void (*)(void*, PHLWINDOW, bool);
using origDamageBox         = void (*)(void*, const CBox&, bool);
using origWindowAtInternal  = PHLWINDOW (*)(const void*, const Vector2D&, uint16_t, PHLWINDOW, PHLWORKSPACE);
using origWindowSurfaceAt   = SP<CWLSurfaceResource> (*)(const void*, const Vector2D&, PHLWINDOW, Vector2D&);
using origSendPointerMotion = void (*)(void*, uint32_t, const Vector2D&);
using origSetPointerFocus   = void (*)(void*, SP<CWLSurfaceResource>, const Vector2D&);
using origDragMouseMove     = void (*)(void*, const Vector2D&);
using origDragBegin         = void (*)(void*, SP<Layout::ITarget>, eMouseBindMode, std::optional<Layout::eRectCorner>, bool);
using origDragVoid          = bool (*)(void*);
using origDragEnd           = bool (*)(void*);
using origMouseCoords       = Vector2D (*)(void*);
using origMouseDown         = void (*)(void*, const IPointer::SButtonEvent&, SP<IPointer>);
using origBindMouse         = bool (*)(void*, const IPointer::SButtonEvent&, SP<IPointer>, bool);
using origBorderIcon        = void (*)(void*, PHLWINDOW);
using origPointerPos        = Vector2D (*)(void*);
using origDrawTex           = void (*)(void*, Render::CRenderContext&, WP<CTexPassElement>, const CRegion&);
using origDrawBorder        = void (*)(void*, Render::CRenderContext&, WP<CBorderPassElement>, const CRegion&);

static std::vector<std::string> g_hookInfo;
static double g_dmgArea = 0; // diagnostics: sum of frame-damage extents seen by zoomed texture draws
static unsigned long g_dmgN = 0;
static int g_inDrag = 0; // > 0 while Hyprland's drag code reads the cursor
// resize-on-border hover/click compare the cursor with world boxes: hand them the world cursor
static int       g_inBorderIcon = 0;
static int       g_clickPhase   = 0; // 1 inside processMouseDownNormal, 2 = next coords read is the border/hit-test one
static bool      g_clickWorldOn = false;
static Vector2D  g_clickWorld;
static PHLMONITORREF g_clickMon;
static unsigned long g_cntRender = 0, g_cntRenderZoomed = 0; // diagnostics (canvaszoom get)
static unsigned long g_cntShould = 0, g_cntDamage = 0, g_cntCoords = 0, g_cntHit = 0;

static Vector2D rawCursor() {
    return Pointer::mgr()->position();
}

static PHLMONITOR monitorAt(const Vector2D& p) {
    return State::monitorState()->query().vec(p).run();
}

static void damageZoomed() {
    for (auto& [id, s] : g_zoom) {
        if (isIdentity(s))
            continue;
        for (auto const& m : State::monitorState()->monitors()) {
            if (m->m_id == id)
                g_pHyprRenderer->damageMonitor(m);
        }
    }
}

// Total world px each workspace's windows were moved by the plugin (pan + bake)
static std::unordered_map<std::string, Vector2D> g_wsMoved;

static void moveCanvasWindows(const PHLMONITOR& m, const Vector2D& delta, std::string wsName = "") {
    if (delta.x == 0 && delta.y == 0)
        return;
    if (wsName.empty()) {
        if (!m->m_activeWorkspace)
            return;
        wsName = m->m_activeWorkspace->addressableName();
    }
    g_wsMoved[wsName] = g_wsMoved[wsName] + delta;
    const auto DRAGGED = g_layoutManager->dragController()->target();
    for (auto const& w : Desktop::windowState()->windows()) {
        if (!w->mapped() || !w->isFloating() || !w->m_workspace)
            continue;
        if (w->m_state & Desktop::View::WINDOW_STATE_PINNED)
            continue;
        // only the zoomed canvas: other and special workspaces keep their positions
        if (w->m_workspace->addressableName() != wsName)
            continue;
        if (Fullscreen::controller()->isFullscreen(w))
            continue;
        const auto target = w->layoutTarget();
        if (!target || target == DRAGGED)
            continue;
        const auto&    pa   = w->positionAnimation();
        const bool     ANIM = pa->isBeingAnimated();
        const Vector2D VAL  = pa->value();
        g_layoutManager->moveTarget(delta, target);
        if (ANIM && pa->goal() != VAL + delta)
            pa->setValue(VAL + delta); // restart from the shifted spot towards the shifted goal
        else
            pa->warp();
    }
}

static PHLMONITOR monitorById(MONITORID id);

// Pan: one spring per monitor moves all windows by the same whole-px step (rigid, in order)
static bool   g_panSmooth    = true;
static double g_panStiffness = 140.0;
static double g_panDamping   = 16.0;

struct SPan {
    Vector2D    goal, pos, vel; // world px, relative to where the pan started
    Vector2D    rem;            // sub-px not yet applied to windows
    std::string ws;             // workspace being panned: a switch drops the rest
    bool        active = false;
    std::chrono::steady_clock::time_point last;
};
static std::unordered_map<MONITORID, SPan> g_pan;
static wl_event_source*                    g_panTimer = nullptr;

static void sendParallax(const Vector2D& d) {
    static int  fd = -1;
    static sockaddr_un addr{};
    if (fd < 0) {
        fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
        const char* rt  = getenv("XDG_RUNTIME_DIR");
        const char* ovr = getenv("CANVASZOOM_PARALLAX_SOCK"); // override the socket path
        addr.sun_family = AF_UNIX;
        if (ovr && *ovr)
            snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", ovr);
        else
            snprintf(addr.sun_path, sizeof(addr.sun_path), "%s/infinite-canvas-parallax.sock", rt ? rt : "/tmp");
    }
    if (fd < 0 || (d.x == 0 && d.y == 0))
        return;
    const auto msg = std::format("{:.2f} {:.2f}", d.x, d.y);
    sendto(fd, msg.data(), msg.size(), 0, rc<sockaddr*>(&addr), sizeof(addr));
}

static void applyPanStep(const PHLMONITOR& m, SPan& p, const Vector2D& step) {
    p.rem = p.rem + step;
    const Vector2D d = {std::round(p.rem.x), std::round(p.rem.y)};
    p.rem            = p.rem - d;
    moveCanvasWindows(m, d);
    sendParallax(step);
}

static int panTick(void*) {
    bool       any = false;
    const auto now = std::chrono::steady_clock::now();
    for (auto& [id, p] : g_pan) {
        if (!p.active)
            continue;
        const auto m = monitorById(id);
        if (!m || !m->m_activeWorkspace || m->m_activeWorkspace->addressableName() != p.ws) {
            p = {};
            continue;
        }
        double dt = std::clamp(std::chrono::duration<double>(now - p.last).count(), 0.0, 0.05);
        p.last    = now;
        const Vector2D before = p.pos;
        // semi-implicit Euler in 1 ms substeps (stable for any stiffness we allow)
        for (; dt > 1e-9; dt -= 0.001) {
            const double h = std::min(dt, 0.001);
            const Vector2D acc = (p.goal - p.pos) * g_panStiffness - p.vel * g_panDamping;
            p.vel = p.vel + acc * h;
            p.pos = p.pos + p.vel * h;
        }
        const Vector2D err = p.goal - p.pos;
        if (std::abs(err.x) < 0.3 && std::abs(err.y) < 0.3 && std::abs(p.vel.x) < 5 && std::abs(p.vel.y) < 5) {
            applyPanStep(m, p, p.goal - before);
            p = {};
            continue;
        }
        applyPanStep(m, p, p.pos - before);
        any = true;
    }
    if (any && g_panTimer)
        wl_event_source_timer_update(g_panTimer, 6);
    return 0;
}

static void traceLogIfActive(const std::string& line);
static void panCanvas(const PHLMONITOR& m, const Vector2D& world) {
    traceLogIfActive(std::format("pan {:.1f} {:.1f}", world.x, world.y));
    auto& p = g_pan[m->m_id];
    const std::string WS = m->m_activeWorkspace ? m->m_activeWorkspace->addressableName() : "";
    if (!g_panSmooth || !g_panTimer) {
        applyPanStep(m, p, world);
        return;
    }
    if (!p.active || p.ws != WS) {
        p        = {};
        p.ws     = WS;
        p.active = true;
        p.last   = std::chrono::steady_clock::now();
        wl_event_source_timer_update(g_panTimer, 1);
    }
    p.goal = p.goal + world;
}

static bool panAnimating() {
    for (auto& [id, p] : g_pan)
        if (p.active)
            return true;
    return false;
}
static float zoomScale(Render::CRenderContext& ctx);

// Magnet edge lock applied inside Hyprland's drag motion (world px, NaN = free)
struct SEdgeLock {
    uintptr_t addr = 0;
    double    l = NAN, t = NAN, r = NAN, b = NAN;
};
static SEdgeLock g_lock;

static void applyEdgeLock() {
    if (!g_lock.addr)
        return;
    const auto& DC = g_layoutManager->dragController();
    const auto T  = DC->target();
    if (!T || !T->window() || rc<uintptr_t>(T->window().get()) != g_lock.addr || DC->draggingTiled())
        return;
    CBox       b    = T->position();
    const CBox OLD  = b;
    const auto MODE = DC->mode();
    if (MODE == MBIND_MOVE) {
        if (!std::isnan(g_lock.l))
            b.x = g_lock.l;
        else if (!std::isnan(g_lock.r))
            b.x = g_lock.r - b.w;
        if (!std::isnan(g_lock.t))
            b.y = g_lock.t;
        else if (!std::isnan(g_lock.b))
            b.y = g_lock.b - b.h;
    } else if (MODE == MBIND_RESIZE || MODE == MBIND_RESIZE_BLOCK_RATIO || MODE == MBIND_RESIZE_FORCE_RATIO) {
        constexpr double MINS = 40;
        if (!std::isnan(g_lock.l) && b.x + b.w - g_lock.l >= MINS) {
            b.w = b.x + b.w - g_lock.l;
            b.x = g_lock.l;
        }
        if (!std::isnan(g_lock.r) && g_lock.r - b.x >= MINS)
            b.w = g_lock.r - b.x;
        if (!std::isnan(g_lock.t) && b.y + b.h - g_lock.t >= MINS) {
            b.h = b.y + b.h - g_lock.t;
            b.y = g_lock.t;
        }
        if (!std::isnan(g_lock.b) && g_lock.b - b.y >= MINS)
            b.h = g_lock.b - b.y;
    } else
        return;
    if (b == OLD)
        return;
    T->damageEntire();
    T->setPositionGlobal(b);
    T->warpPositionSize();
}

// t -> window positions, so the rest state is screen = z * world.
static void bake(MONITORID id) {
    auto it = g_zoom.find(id);
    if (it == g_zoom.end())
        return;
    auto& s       = it->second;
    s.bakePending = false;
    if (s.animating)
        return;
    // moving windows under an active drag desyncs Hyprland's drag state: wait for the release
    if (g_layoutManager->dragController()->target()) {
        s.bakeAfterDrag = true;
        return;
    }
    s.bakeAfterDrag = false;
    PHLMONITOR mon;
    for (auto const& m : State::monitorState()->monitors())
        if (m->m_id == id)
            mon = m;
    if (!mon)
        return;
    if (std::abs(s.t.x) > 1e-6 || std::abs(s.t.y) > 1e-6) {
        // round the world move to whole px and keep the remainder in t
        Vector2D d = {std::round(s.t.x / s.z), std::round(s.t.y / s.z)};
        moveCanvasWindows(mon, d, s.ws);
        g_bakedTotal = g_bakedTotal + d;
        s.t = s.t - d * s.z;
        if (std::abs(s.t.x) < 0.5 && std::abs(s.t.y) < 0.5)
            s.t = {};
    }
    if (std::abs(s.z - 1.0) < 1e-6) {
        s.z = s.target = 1.0;
        s.t            = {};
    }
    g_pHyprRenderer->damageMonitor(mon);
}

static void advance(const PHLMONITOR& m, SZoom& s) {
    if (!s.animating)
        return;
    const auto now = std::chrono::steady_clock::now();
    double     dt  = std::chrono::duration<double>(now - s.last).count();
    s.last         = now;
    dt             = std::clamp(dt, 0.0, 0.05);
    const double lz = std::log(s.z), lt = std::log(s.target);
    double       nl = lt + (lz - lt) * std::exp(-(s.speed > 0 ? s.speed : g_speed) * dt);
    if (std::abs(nl - lt) < 2e-4) {
        nl          = lt;
        s.animating = false;
    }
    s.z = std::exp(nl);
    if (s.tToZero)
        s.t = std::abs(1.0 - s.z0) < 1e-9 ? Vector2D{} : s.t0 * ((1.0 - s.z) / (1.0 - s.z0));
    else
        s.t = s.anchorScreen - s.anchorWorld * s.z;
    if (s.animating) {
        g_pHyprRenderer->damageMonitor(m);
    } else if (!s.bakePending) {
        s.bakePending  = true;
        const auto id  = m->m_id;
        g_pEventLoopManager->doLater([id] { bake(id); });
    }
}

// Zoom is for the floating canvas: one tiled window makes the workspace tiled
static double g_tiledSpeed = 9.0; // ~0.5 s exponential approach
static bool   g_toggleHandoff = true; // config togglehandoff 0 = old animated zoom reset on Super+D/V

static bool workspaceTiled(const PHLWORKSPACE& ws) {
    if (!ws || ws->type() == Workspace::eWorkspaceType::SPECIAL)
        return false;
    for (auto const& w : Desktop::windowState()->windows()) {
        if (w->m_workspace == ws && w->mapped() && !w->isHidden() && !w->isFloating())
            return true;
    }
    return false;
}

#include "windowbar.hpp"

static void zoomTo(const PHLMONITOR& m, double target, std::optional<Vector2D> anchorLocal, double speed = 0);

// Tiled workspace: zoom eases back to 1 and the floating zoom is saved per workspace
static std::unordered_map<MONITORID, std::string> g_zoomWs;    // last floating ws shown per monitor
static std::unordered_map<std::string, double>    g_savedZoom; // ws -> zoom to restore

static PHLMONITOR monitorById(MONITORID id) {
    for (auto const& m : State::monitorState()->monitors())
        if (m->m_id == id)
            return m;
    return nullptr;
}

// Layout toggle while zoomed: zoom switches at once, windows keep their look and animate to their goals
struct SParked {
    PHLWINDOWREF w;
    Vector2D     stored, placed;
    bool         wentTiled = false; // was tiled at some point while parked
};
static std::unordered_map<std::string, std::vector<SParked>> g_parked; // ws -> parked windows
static std::unordered_map<MONITORID, std::string>             g_lastWs; // active ws seen last frame

// Diagnostics: `config trace 1` logs window animations after tiled<->floating to $XDG_RUNTIME_DIR/canvaszoom-trace.log
static bool                                  g_trace      = false;
static wl_event_source*                      g_traceTimer = nullptr;
static std::chrono::steady_clock::time_point g_traceStart, g_traceUntil;
static std::unordered_map<MONITORID, int>    g_wasTiled; // -1 unknown

static void traceLog(const std::string& line) {
    if (!g_trace)
        return;
    const char* rt   = getenv("XDG_RUNTIME_DIR");
    std::string path = std::string{rt ? rt : "/tmp"} + "/canvaszoom-trace.log";
    struct stat st{};
    const bool big = stat(path.c_str(), &st) == 0 && st.st_size > 2 * 1024 * 1024;
    if (FILE* f = fopen(path.c_str(), big ? "w" : "a")) {
        const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::system_clock::now().time_since_epoch()).count();
        fprintf(f, "%lld.%03lld %s\n", (long long)(ms / 1000), (long long)(ms % 1000), line.c_str());
        fclose(f);
    }
}

static void traceSample() {
    const auto mon = State::monitorState()->monitors().empty() ? nullptr : State::monitorState()->monitors().front();
    for (auto const& m : State::monitorState()->monitors()) {
        const auto ws = m->m_activeWorkspace;
        if (!ws)
            continue;
        auto&       s = g_zoom[m->m_id];
        std::string l = std::format("+{:.2f} {} ws={} z={:.3f} tgt={:.3f} t=({:.0f},{:.0f}) anim={} tiled={}",
                                    std::chrono::duration<double>(std::chrono::steady_clock::now() - g_traceStart).count(), m->m_name, ws->addressableName(), s.z, s.target,
                                    s.t.x, s.t.y, s.animating ? 1 : 0, workspaceTiled(ws) ? 1 : 0);
        for (auto const& w : Desktop::windowState()->windows()) {
            if (!w->mapped() || w->m_workspace != ws)
                continue;
            const auto& pa = w->positionAnimation();
            const auto& sa = w->sizeAnimation();
            l += std::format(" | {:x}{} v({:.0f},{:.0f} {:.0f}x{:.0f}) g({:.0f},{:.0f} {:.0f}x{:.0f}){}{}", rc<uintptr_t>(w.get()) & 0xffff, w->isFloating() ? "F" : "T", pa->value().x,
                             pa->value().y, sa->value().x, sa->value().y, pa->goal().x, pa->goal().y, sa->goal().x, sa->goal().y, pa->isBeingAnimated() ? " P" : "",
                             sa->isBeingAnimated() ? " S" : "");
        }
        traceLog(l);
    }
    (void)mon;
}

static void traceLogIfActive(const std::string& line) {
    if (std::chrono::steady_clock::now() < g_traceUntil)
        traceLog(line);
}

static int traceTick(void*) {
    traceSample();
    if (std::chrono::steady_clock::now() < g_traceUntil && g_traceTimer)
        wl_event_source_timer_update(g_traceTimer, 100);
    return 0;
}

static void traceStart(const std::string& why) {
    if (!g_trace || !g_traceTimer)
        return;
    const auto now = std::chrono::steady_clock::now();
    if (now >= g_traceUntil)
        g_traceStart = now;
    g_traceUntil = now + std::chrono::milliseconds(3500);
    traceLog("== " + why);
    wl_event_source_timer_update(g_traceTimer, 1);
}

static void handoffZoom(const PHLMONITOR& m, double newZ, bool park, bool unpark) {
    traceStart(std::format("handoff z {:.3f} -> {:.3f} park={} unpark={}", g_zoom[m->m_id].z, newZ, park, unpark));
    // same as a layout toggle seen by the render hook: no pan tail after the handoff
    if (auto pp = g_pan.find(m->m_id); pp != g_pan.end() && pp->second.active)
        pp->second = {};
    auto& s = g_zoom[m->m_id];
    SZoom old;
    if (activeFor(m)) {
        old.z = s.z;
        old.t = s.t;
    }
    const auto ws = m->m_activeWorkspace;
    if (!ws)
        return;
    const std::string WSN = ws->addressableName();
    std::vector<SParked> parked;
    auto                 parkedOld = g_parked.find(WSN);

    for (auto const& w : Desktop::windowState()->windows()) {
        if (!w->mapped() || w->m_workspace != ws || (w->m_state & Desktop::View::WINDOW_STATE_PINNED) || Fullscreen::controller()->isFullscreen(w))
            continue;
        auto&      pa     = w->positionAnimation();
        auto&      sa     = w->sizeAnimation();
        const CBox SCREEN = toScreen(m, old, CBox{pa->value(), sa->value()});
        const auto target = w->layoutTarget();

        if (park && w->isFloating() && target) {
            const CBox     G  = target->position();
            const Vector2D SC = toScreen(m, old, G).middle();
            const Vector2D C  = m->m_position + (SC - m->m_position) / newZ;
            const Vector2D d  = {std::round(C.x - G.w / 2.0 - G.x), std::round(C.y - G.h / 2.0 - G.y)};
            if (d.x != 0 || d.y != 0)
                g_layoutManager->moveTarget(d, target);
            parked.push_back({w, G.pos(), G.pos() + d, false});
        } else if (park && !w->isFloating() && target) {
            // just tiled by this toggle: its move animation began at its floating spot
            parked.push_back({w, pa->begun(), Vector2D{NAN, NAN}, true});
        }
        if (unpark && w->isFloating() && target && parkedOld != g_parked.end()) {
            for (auto const& pk : parkedOld->second) {
                if (pk.w.lock() != w)
                    continue;
                const Vector2D NOW = target->position().pos();
                // parked floater nobody moved, or a window floated back out of the tiling
                if (pk.wentTiled || std::isnan(pk.placed.x) || (std::abs(NOW.x - pk.placed.x) < 1 && std::abs(NOW.y - pk.placed.y) < 1))
                    g_layoutManager->moveTarget(pk.stored - NOW, target);
            }
        }

        // same look on screen in the new frame (t = 0): world = mon + (screen - mon) / z
        const Vector2D NP = m->m_position + (SCREEN.pos() - m->m_position) / newZ;
        const Vector2D NS = SCREEN.size() / newZ;
        if (NP != pa->goal())
            pa->setValue(NP);
        else
            pa->warp();
        if (NS != sa->goal())
            sa->setValue(NS);
        else
            sa->warp();
    }
    if (park)
        g_parked[WSN] = parked;
    if (unpark && parkedOld != g_parked.end())
        g_parked.erase(parkedOld);

    s.z = s.target = newZ;
    s.t            = {};
    s.animating    = false;
    s.tToZero      = false;
    s.bakePending  = false;
    s.ws           = WSN;
    g_pHyprRenderer->damageMonitor(m);
}

// Called from the render hook for the monitor's active workspace.
static void maybeTiledReset(const PHLMONITOR& mon) {
    const auto ws = mon->m_activeWorkspace;
    if (!ws || ws->type() == Workspace::eWorkspaceType::SPECIAL)
        return;
    auto&      s      = g_zoom[mon->m_id];
    const bool tiled  = workspaceTiled(ws);
    // same workspace as last frame = a layout toggle, not a workspace switch
    const bool sameWs = g_lastWs[mon->m_id] == ws->addressableName();
    g_lastWs[mon->m_id] = ws->addressableName();
    {
        auto it = g_wasTiled.find(mon->m_id);
        if (sameWs && it != g_wasTiled.end() && it->second != (int)tiled) {
            // drop a pan still gliding after the layout toggle
            if (auto pp = g_pan.find(mon->m_id); pp != g_pan.end() && pp->second.active)
                pp->second = {};
            g_pEventLoopManager->doLater([tiled, n = ws->addressableName()] { traceStart(std::format("ws {} {}", n, tiled ? "floating -> tiled" : "tiled -> floating")); });
        }
        g_wasTiled[mon->m_id] = tiled;
    }

    // switched away mid-animation: finish and bake on the workspace the zoom was made on
    if (!sameWs && !s.ws.empty() && s.ws != ws->addressableName() && (s.animating || std::abs(s.t.x) > 1e-6 || std::abs(s.t.y) > 1e-6)) {
        if (s.animating) {
            s.z         = s.target;
            s.t         = s.tToZero ? Vector2D{} : s.anchorScreen - s.anchorWorld * s.z;
            s.animating = false;
        }
        if (!s.bakePending) {
            s.bakePending = true;
            const auto id = mon->m_id;
            g_pEventLoopManager->doLater([id] { bake(id); });
        }
    }

    if (!tiled) {
        g_zoomWs[mon->m_id] = ws->addressableName();
        auto sv             = g_savedZoom.find(ws->addressableName());
        if (sv == g_savedZoom.end() || s.tiledReset || !workspaceZoomable(mon))
            return;
        // only over the forced reset (or plain 1), never over a zoom the user is doing
        if (std::abs(s.target - 1.0) > 1e-6)
            return;
        s.tiledReset   = true;
        const auto id  = mon->m_id;
        const auto wid = ws->addressableName();
        g_pEventLoopManager->doLater([id, wid, sameWs] {
            auto m = monitorById(id);
            auto& st = g_zoom[id];
            st.tiledReset = false;
            auto sv2 = g_savedZoom.find(wid);
            if (!m || sv2 == g_savedZoom.end() || !m->m_activeWorkspace || m->m_activeWorkspace->addressableName() != wid || workspaceTiled(m->m_activeWorkspace))
                return;
            const double z = sv2->second;
            g_savedZoom.erase(sv2);
            if (sameWs && g_toggleHandoff) {
                // restore only if every floating window was parked, else stay at 1
                auto pk  = g_parked.find(wid);
                bool all = pk != g_parked.end() && !pk->second.empty();
                for (auto const& w : Desktop::windowState()->windows()) {
                    if (!all)
                        break;
                    if (!w->mapped() || w->m_workspace != m->m_activeWorkspace || !w->isFloating() || (w->m_state & Desktop::View::WINDOW_STATE_PINNED))
                        continue;
                    bool found = false;
                    for (auto const& e : pk->second)
                        found = found || e.w.lock() == w;
                    all = found;
                }
                if (all)
                    handoffZoom(m, z, false, true);
                else if (pk != g_parked.end())
                    g_parked.erase(pk);
            } else
                // switched to it: anchored at the monitor origin, with t = 0 the canvas comes back exactly as it was
                zoomTo(m, z, Vector2D{}, g_tiledSpeed);
        });
        return;
    }

    if (auto pk = g_parked.find(ws->addressableName()); pk != g_parked.end())
        for (auto& e : pk->second)
            if (const auto W = e.w.lock(); W && !W->isFloating())
                e.wentTiled = true;

    if (isIdentity(s) || s.tiledReset)
        return;
    if (std::abs(s.target - 1.0) < 1e-6 && s.animating)
        return;
    s.tiledReset  = true;
    const auto id = mon->m_id;
    g_pEventLoopManager->doLater([id, sameWs] {
        auto m = monitorById(id);
        auto& st = g_zoom[id];
        st.tiledReset = false;
        if (!m || isIdentity(st) || !workspaceTiled(m->m_activeWorkspace))
            return;
        // remember the zoom of the floating workspace we are leaving (or tiling)
        if (auto zw = g_zoomWs.find(id); zw != g_zoomWs.end() && std::abs(st.target - 1.0) > 1e-6)
            g_savedZoom[zw->second] = st.target;
        if (sameWs && g_toggleHandoff) {
            handoffZoom(m, 1.0, true, false);
            return;
        }
        zoomTo(m, 1.0, Vector2D{}, g_tiledSpeed);
        st.tToZero = true;
        st.t0      = st.t;
        st.z0      = st.z;
    });
}

static PHLMONITOR g_rwMon; // set while our windows pass is being recorded
static double     g_rwZ = 1.0;
static Vector2D   g_rwT;
static CFunctionHook* g_hRenderWindow = nullptr;
using origRenderWindow = void (*)(void*, Render::CRenderContext&, PHLWINDOW, PHLMONITOR, const Render::SWindowRenderPresentation&, const Time::steady_tp&, bool, Render::eRenderPassMode,
                                  bool, bool);
static void pushModif(Render::CRenderContext& ctx, double z, const Vector2D& tPhys) {
    Render::SRenderModifData modif;
    modif.modifs.emplace_back(Render::SRenderModifData::RMOD_TYPE_SCALE, (float)z);
    modif.modifs.emplace_back(Render::SRenderModifData::RMOD_TYPE_TRANSLATE, tPhys);
    Render::IHyprRenderer::addPassElement(ctx, makeUnique<CRendererHintsPassElement>(CRendererHintsPassElement::SData{.renderModif = modif}));
}

// socket2 "canvaszoom>>{json}" when a monitor's camera changes
static std::unordered_map<MONITORID, std::string> g_lastEvt;
static void postCameraEvent(const PHLMONITOR& mon) {
    if (!mon)
        return;
    const auto  it  = g_zoom.find(mon->m_id);
    const bool  act = activeFor(mon) != nullptr;
    const double z  = it != g_zoom.end() ? it->second.z : 1.0;
    const Vector2D t = it != g_zoom.end() ? it->second.t : Vector2D{};
    auto key = std::format("{{\"zoom\":{:.6f},\"tx\":{:.3f},\"ty\":{:.3f},\"active\":{},\"bx\":{:.0f},\"by\":{:.0f},\"monitor\":\"{}\"", z, t.x, t.y,
                           act ? "true" : "false", g_bakedTotal.x, g_bakedTotal.y, mon->m_name);
    auto& last = g_lastEvt[mon->m_id];
    if (key == last)
        return;
    last = key;
    IPC::Socket2::sock()->postEvent({.event = "canvaszoom", .data = key + std::format(",\"renders\":{}}}", g_cntRender)});
}

static void hkRenderWsWindows(void* thisptr, Render::CRenderContext& ctx, PHLMONITOR mon, PHLWORKSPACE ws, const Time::steady_tp& now, Render::eSceneMode mode) {
    auto orig = rc<origRenderWsWindows>(g_hRenderWsWindows->m_original);
    g_cntRender++;
    if (mode == Render::eSceneMode::MONITOR && mon && ws == mon->m_activeWorkspace)
        maybeTiledReset(mon);
    SZoom* s  = (mode == Render::eSceneMode::MONITOR && mon && ws == mon->m_activeWorkspace) ? activeFor(mon) : nullptr;
    if (!s) {
        orig(thisptr, ctx, mon, ws, now, mode);
        if (mode == Render::eSceneMode::MONITOR && mon && ws == mon->m_activeWorkspace)
            postCameraEvent(mon);
        return;
    }

    g_cntRenderZoomed++;
    advance(mon, *s);

    // occlusion culling uses unzoomed boxes (black holes): disable it while zoomed
    ctx.m_data.noSimplify = true;

    pushModif(ctx, s->z, s->t * mon->m_scale);
    g_rwMon = mon;
    g_rwZ   = s->z;
    g_rwT   = s->t;
    orig(thisptr, ctx, mon, ws, now, mode);
    g_rwMon.reset();
    Render::IHyprRenderer::addPassElement(ctx, makeUnique<CRendererHintsPassElement>(CRendererHintsPassElement::SData{.renderModif = Render::SRenderModifData{}}));
    postCameraEvent(mon);
}

// Workspace slide: per-window modifier so the slide offsets aren't scaled by z
static void hkRenderWindow(void* thisptr, Render::CRenderContext& ctx, PHLWINDOW w, PHLMONITOR mon, const Render::SWindowRenderPresentation& pres, const Time::steady_tp& now,
                           bool decorate, Render::eRenderPassMode passMode, bool ignorePos, bool standalone) {
    auto orig = rc<origRenderWindow>(g_hRenderWindow->m_original);
    if (auto* bar=CanvasWindowBar::foldedBar(w,true); bar && mon && !standalone && !ignorePos) {
        if (passMode != Render::RENDER_PASS_POPUP)
            bar->draw(ctx,mon,pres.alpha*pres.workspaceAlpha,pres);
        return;
    }
    if (!g_rwMon || mon != g_rwMon || !w) {
        orig(thisptr, ctx, w, mon, pres, now, decorate, passMode, ignorePos, standalone);
        return;
    }
    const bool fullscreen = Fullscreen::controller()->isFullscreen(w) || (w->m_state & Desktop::View::WINDOW_STATE_PINNED);
    const bool wsFloatOff = w->presentation().floatingOffsetSource() == Desktop::View::eFloatingOffsetSource::WORKSPACE;
    const Vector2D off    = pres.workspaceOffset;
    const Vector2D fo     = wsFloatOff ? pres.floatingOffset : Vector2D{};
    if (!fullscreen && off == Vector2D{} && fo == Vector2D{}) {
        orig(thisptr, ctx, w, mon, pres, now, decorate, passMode, ignorePos, standalone);
        return;
    }
    if (fullscreen)
        Render::IHyprRenderer::addPassElement(ctx, makeUnique<CRendererHintsPassElement>(CRendererHintsPassElement::SData{.renderModif = Render::SRenderModifData{}}));
    else {
        const double z = g_rwZ;
        Vector2D     E;
        if (off != Vector2D{}) {
            CBox sb = w->getFullWindowBoundingBox();
            sb.x    = (sb.x - mon->m_position.x) * z + g_rwT.x;
            sb.y    = (sb.y - mon->m_position.y) * z + g_rwT.y;
            sb.w *= z;
            sb.h *= z;
            if (off.x != 0) {
                const double P = off.x / mon->m_size.x;
                if (sb.x < 0)
                    E.x += -sb.x * P;
                if (sb.x + sb.w > mon->m_size.x)
                    E.x += (sb.x + sb.w - mon->m_size.x) * P;
            } else {
                const double P = off.y / mon->m_size.y;
                if (sb.y < 0)
                    E.y += -sb.y * P;
                if (sb.y + sb.h > mon->m_size.y)
                    E.y += (sb.y + sb.h - mon->m_size.y) * P;
            }
        }
        const Vector2D T = g_rwT + off * (1.0 - z) - fo * z + E;
        pushModif(ctx, z, T * mon->m_scale);
    }
    orig(thisptr, ctx, w, mon, pres, now, decorate, passMode, ignorePos, standalone);
    pushModif(ctx, g_rwZ, g_rwT * mon->m_scale);
}

// Our zoom is the only renderer modifier with a scale (workspace animations only translate).
static bool zoomModifActive(Render::CRenderContext& ctx) {
    auto& rm = ctx.m_data.renderModif;
    if (!rm.enabled || rm.modifs.empty())
        return false;
    for (auto const& [type, val] : rm.modifs)
        if (type == Render::SRenderModifData::RMOD_TYPE_SCALE)
            return true;
    return false;
}

// Hyprland transforms clipRegion but not clipBox: transform it too
static void hkDrawTex(void* thisptr, Render::CRenderContext& ctx, WP<CTexPassElement> el, const CRegion& damage) {
    auto orig = rc<origDrawTex>(g_hDrawTex->m_original);
    if (!el || !zoomModifActive(ctx)) {
        orig(thisptr, ctx, el, damage);
        return;
    }
    const CBox    prevEl     = el->m_data.clipBox;
    const CBox    prevCtx    = ctx.m_data.clipBox;
    const int     prevRound  = el->m_data.round;
    if (prevRound > 0)
        el->m_data.round = std::max(0, (int)std::round(prevRound * zoomScale(ctx)));
    const CRegion prevDamage = el->m_data.damage.copy();
    if (!el->m_data.clipBox.empty())
        ctx.m_data.renderModif.applyToBox(el->m_data.clipBox);
    if (!ctx.m_data.clipBox.empty())
        ctx.m_data.renderModif.applyToBox(ctx.m_data.clipBox);

    // damage was cut to the unzoomed box: use frame damage ∩ zoomed box
    CRegion fullDamage = damage.copy();
    {
        const auto E = ctx.m_data.damage.getExtents();
        g_dmgArea += (double)E.w * E.h;
        g_dmgN++;
    }
    if (el->m_data.surface && ctx.m_data.currentWindow && ctx.m_data.pMonitor) {
        CBox tb = el->m_data.box;
        ctx.m_data.renderModif.applyToBox(tb);
        tb.round();
        fullDamage = CRegion{tb}.intersect(CBox{{}, ctx.m_data.pMonitor->m_transformedSize}).intersect(ctx.m_data.damage);
        if (!el->m_data.damage.empty())
            el->m_data.damage = fullDamage.copy();
    }
    // blur draws at the unzoomed box: pass the zoomed box in screen space
    const CBox prevBox  = el->m_data.box;
    const bool blurSwap = el->m_data.blur && g_blurFix;
    // Hyprland can force nearest-neighbor for a nearly pixel-aligned surface.
    // The canvas transform invalidates that alignment when shrinking the window.
    const bool prevNearest = ctx.m_data.useNearestNeighbor;
    if (el->m_data.surface && zoomScale(ctx) < 1.f)
        ctx.m_data.useNearestNeighbor = false;
    if (blurSwap) {
        ctx.m_data.renderModif.applyToBox(el->m_data.box);
        ctx.m_data.renderModif.enabled = false;
    }
    orig(thisptr, ctx, el, fullDamage);
    ctx.m_data.useNearestNeighbor = prevNearest;
    if (blurSwap) {
        ctx.m_data.renderModif.enabled = true;
        el->m_data.box                 = prevBox;
    }
    el->m_data.clipBox = prevEl;
    el->m_data.round   = prevRound;
    el->m_data.damage  = prevDamage;
    ctx.m_data.clipBox = prevCtx;
}

// Shadow range and corner radius are not scaled by the modifier: scale them
using origShadow1 = void (*)(void*, Render::CRenderContext&, const CBox&, int, float, int, const Config::CGradientValueData&, float, const Render::SWindowRenderPresentation&);
using origShadow2 = void (*)(void*, Render::CRenderContext&, const CBox&, int, float, int, const Config::CGradientValueData&, const Config::CGradientValueData&, float, float,
                             const Render::SWindowRenderPresentation&);
static float zoomScale(Render::CRenderContext& ctx) {
    return zoomModifActive(ctx) ? ctx.m_data.renderModif.combinedScale() : 1.f;
}
static void hkShadow1(void* thisptr, Render::CRenderContext& ctx, const CBox& box, int round, float rp, int range, const Config::CGradientValueData& g, float a,
                      const Render::SWindowRenderPresentation& pres) {
    const float k = zoomScale(ctx);
    rc<origShadow1>(g_hShadow1->m_original)(thisptr, ctx, box, (int)std::round(round * k), rp, std::max(1, (int)std::round(range * k)), g, a, pres);
}
static void hkShadow2(void* thisptr, Render::CRenderContext& ctx, const CBox& box, int round, float rp, int range, const Config::CGradientValueData& g1,
                      const Config::CGradientValueData& g2, float lerp, float a, const Render::SWindowRenderPresentation& pres) {
    const float k = zoomScale(ctx);
    rc<origShadow2>(g_hShadow2->m_original)(thisptr, ctx, box, (int)std::round(round * k), rp, std::max(1, (int)std::round(range * k)), g1, g2, lerp, a, pres);
}

// drawTex blur path skips windows whose unzoomed box is off the monitor: hand it the zoomed box
using origPreDrawTex = void (*)(void*, Render::CRenderContext&, WP<CTexPassElement>, const CRegion&);
static void hkDrawBorder(void* thisptr, Render::CRenderContext& ctx, WP<CBorderPassElement> el, const CRegion& damage) {
    auto orig = rc<origDrawBorder>(g_hDrawBorder->m_original);
    if (!el || !zoomModifActive(ctx)) {
        orig(thisptr, ctx, el, damage);
        return;
    }
    const float k  = zoomScale(ctx);
    const int   r0 = el->m_data.round, o0 = el->m_data.outerRound;
    el->m_data.round = std::max(0, (int)std::round(r0 * k));
    if (o0 > 0)
        el->m_data.outerRound = std::max(0, (int)std::round(o0 * k));
    orig(thisptr, ctx, el, damage);
    el->m_data.round      = r0;
    el->m_data.outerRound = o0;
}
static void hkPreDrawTex(void* thisptr, Render::CRenderContext& ctx, WP<CTexPassElement> el, const CRegion& damage) {
    auto orig = rc<origPreDrawTex>(g_hPreDrawTex->m_original);
    if (!el || !el->m_data.blur || el->m_data.useProvidedDamage || !el->m_data.clipRegion.empty() || !zoomModifActive(ctx) || !ctx.m_data.pMonitor) {
        orig(thisptr, ctx, el, damage);
        return;
    }
    CBox tb = el->m_data.box;
    ctx.m_data.renderModif.applyToBox(tb);
    tb.round();
    el->m_data.damage            = CRegion{tb}.intersect(CBox{{}, ctx.m_data.pMonitor->m_transformedSize}).intersect(ctx.m_data.damage);
    el->m_data.useProvidedDamage = true;
    orig(thisptr, ctx, el, damage);
}

static bool hkShouldRender(void* thisptr, PHLWINDOW w, PHLMONITOR m) {
    g_cntShould++;
    auto s = activeFor(m);
    if (s && windowZoomable(w, m) && w->mapped() && !w->isHidden() && !w->m_workspace->m_renderOffset->isBeingAnimated()) {
        const CBox screen = toScreen(m, *s, w->getFullWindowBoundingBox());
        return !screen.intersection(m->logicalBox()).empty();
    }
    // sliding workspace: render it, the unzoomed box test would drop zoomed-in windows
    if (s && workspaceZoomable(m) && w->mapped() && !w->isHidden() && w->m_workspace && w->m_workspace->m_monitor == m &&
        w->m_workspace->type() != Workspace::eWorkspaceType::SPECIAL && w->m_workspace->m_renderOffset->isBeingAnimated() && !(w->m_state & Desktop::View::WINDOW_STATE_PINNED))
        return true;
    return rc<origShouldRender>(g_hShouldRender->m_original)(thisptr, w, m);
}

// Damage is in world coords: also add it where it is drawn on zoomed monitors
static bool g_fullDamage = false; // canvaszoom config fulldamage 1 -> old behaviour
static bool g_eatWheel   = true;  // canvaszoom config eatwheel 0/1: swallow the zoom wheel
static Input::ModifierMask g_wheelMods{Input::HL_MODIFIER_META}; // plugin:canvaszoom:wheel_mods

template <typename F>
static void forZoomed(F&& f) {
    for (auto& [id, s] : g_zoom) {
        if (isIdentity(s))
            continue;
        for (auto const& m : State::monitorState()->monitors())
            if (m->m_id == id && m->m_output && workspaceZoomable(m))
                f(m, s);
    }
}

// global logical world box -> damage on monitor m where it is drawn
static void addScreenDamage(const PHLMONITOR& m, const SZoom& s, const CBox& world) {
    if (world.empty())
        return;
    CBox b = toScreen(m, s, world);
    b.translate(-m->m_position).scale(m->m_scale).expand(2).round();
    if (b.intersection(CBox{{}, m->m_transformedSize}).empty())
        return;
    m->addDamage(b);
}

static void hkDamageSurface(void* thisptr, SP<CWLSurfaceResource> surf, double x, double y, double scale) {
    g_cntDamage++;
    // damageSurface consumes dmabuf damage: snapshot it for computeDamage below
    std::optional<std::pair<CRegion, CRegion>> saved;
    if (surf && !g_zoom.empty())
        saved = std::pair{surf->m_current.damage.copy(), surf->m_current.bufferDamage.copy()};
    rc<origDamageSurface>(g_hDamageSurface->m_original)(thisptr, surf, x, y, scale);
    if (g_zoom.empty() || !surf)
        return;
    if (saved) {
        surf->m_current.damage       = saved->first;
        surf->m_current.bufferDamage = saved->second;
    }
    if (g_fullDamage) {
        damageZoomed();
        return;
    }
    const auto WLSURF = Desktop::View::CWLSurface::fromResource(surf);
    if (!WLSURF)
        return;
    // layers are drawn unzoomed: their own damage is already right
    if (const auto V = WLSURF->view(); V && (V->type() == Desktop::View::VIEW_TYPE_LAYER_SURFACE || V->type() == Desktop::View::VIEW_TYPE_LOCK_SCREEN))
        return;
    bool any = false;
    forZoomed([&](const PHLMONITOR&, SZoom&) { any = true; });
    if (!any)
        return;
    CRegion rg = WLSURF->computeDamage(WLSURF->getSurfaceBoxGlobal());
    if (rg.empty())
        return;
    if (scale != 1.0)
        rg.scale(scale);
    rg.translate({x, y});
    forZoomed([&](const PHLMONITOR& m, SZoom& s) {
        rg.forEachRect([&](const auto& R) { addScreenDamage(m, s, CBox(R.x1, R.y1, R.x2 - R.x1, R.y2 - R.y1)); });
    });
}
static void hkDamageWindow(void* thisptr, PHLWINDOW w, bool forceFull) {
    rc<origDamageWindow>(g_hDamageWindow->m_original)(thisptr, w, forceFull);
    if (g_zoom.empty() || !w)
        return;
    if (g_fullDamage) {
        damageZoomed();
        return;
    }
    forZoomed([&](const PHLMONITOR& m, SZoom& s) {
        if (!windowZoomable(w, m))
            return;
        CBox box = w->getFullWindowBoundingBox();
        box.translate(w->presentation().floatingOffset());
        addScreenDamage(m, s, box.expand(4));
    });
}
static void hkDamageBox(void* thisptr, const CBox& box, bool skip) {
    rc<origDamageBox>(g_hDamageBox->m_original)(thisptr, box, skip);
    if (skip || g_zoom.empty())
        return;
    if (g_fullDamage) {
        damageZoomed();
        return;
    }
    // can't tell a window's box from a layer's: over-damage both places
    forZoomed([&](const PHLMONITOR& m, SZoom& s) { addScreenDamage(m, s, box); });
}

static bool isCursorPoint(const Vector2D& p) {
    const auto c = rawCursor();
    return std::abs(p.x - c.x) < 1.01 && std::abs(p.y - c.y) < 1.01;
}

static PHLWINDOW hkWindowAtInternal(const void* thisptr, const Vector2D& pos, uint16_t props, PHLWINDOW ignore, PHLWORKSPACE ws) {
    auto query = rc<origWindowAtInternal>(g_hWindowAtInternal->m_original);
    auto orig = [query](const void* self,const Vector2D& p,uint16_t flags,PHLWINDOW skip,PHLWORKSPACE space) -> PHLWINDOW {
        auto hit=query(self,p,flags,skip,space);
        auto* bar=CanvasWindowBar::foldedBar(hit);
        if (!bar || bar->hit(hit,p)) return hit;
        auto next=query(self,p,flags,hit,space);
        auto* second=CanvasWindowBar::foldedBar(next);
        if (next!=skip && (!second || second->hit(next,p))) return next;
        // The compositor can exclude only one window per query.
        for (const auto& w:std::views::reverse(Desktop::windowState()->windows())) {
            if (!validMapped(w) || w==skip || w->isHidden() || w->m_workspace!=hit->m_workspace || !w->isFloating()) continue;
            if (auto* other=CanvasWindowBar::foldedBar(w)) {
                if (other->hit(w,p)) return w;
            } else if (w->getWindowMainSurfaceBox().containsPoint(p)) return w;
        }
        if (flags & Desktop::View::FLOATING_ONLY) return nullptr;
        return query(self,p,flags & ~Desktop::View::ALLOW_FLOATING,skip,space);
    };
    g_cntHit++;
    if (g_clickWorldOn && std::abs(pos.x - g_clickWorld.x) < 0.01 && std::abs(pos.y - g_clickWorld.y) < 0.01) {
        const auto CM = g_clickMon.lock();
        return orig(thisptr, pos, props, ignore, ws ? ws : (CM ? CM->m_activeWorkspace : nullptr));
    }
    if (!isCursorPoint(pos))
        return orig(thisptr, pos, props, ignore, ws);
    const auto mon = monitorAt(pos);
    auto       s   = activeFor(mon);
    if (!s)
        return orig(thisptr, pos, props, ignore, ws);
    // pinned windows are drawn unzoomed: they win at the raw point
    const auto RAW = orig(thisptr, pos, props, ignore, ws);
    if (RAW && (RAW->m_state & Desktop::View::WINDOW_STATE_PINNED))
        return RAW;
    // world point may fall outside the monitor: query its own workspace
    return orig(thisptr, toWorld(mon, *s, pos), props, ignore, ws ? ws : mon->m_activeWorkspace);
}

static SP<CWLSurfaceResource> hkWindowSurfaceAt(const void* thisptr, const Vector2D& pos, PHLWINDOW w, Vector2D& local) {
    auto orig = rc<origWindowSurfaceAt>(g_hWindowSurfaceAt->m_original);
    if (w && isCursorPoint(pos)) {
        const auto mon = monitorAt(pos);
        auto       s   = activeFor(mon);
        if (s && windowZoomable(w, mon))
            return orig(thisptr, toWorld(mon, *s, pos), w, local);
    }
    return orig(thisptr, pos, w, local);
}

// Surface-local pointer coords for surfaces of zoomed windows, from the world cursor.
static std::optional<Vector2D> zoomedLocal(const SP<CWLSurfaceResource>& surf) {
    if (!surf)
        return std::nullopt;
    const auto c   = rawCursor();
    const auto mon = monitorAt(c);
    auto       s   = activeFor(mon);
    if (!s)
        return std::nullopt;
    const auto HL = Desktop::View::CWLSurface::fromResource(surf);
    if (!HL)
        return std::nullopt;
    const auto W = Desktop::View::CWindow::fromView(HL->view());
    if (!W || !windowZoomable(W, mon))
        return std::nullopt;
    const auto BOX = HL->getSurfaceBoxGlobal();
    if (!BOX)
        return std::nullopt;
    return toWorld(mon, *s, c) - BOX->pos();
}

static void hkSendPointerMotion(void* thisptr, uint32_t time, const Vector2D& local) {
    const auto fixed = zoomedLocal(g_pSeatManager->m_state.pointerFocus.lock());
    rc<origSendPointerMotion>(g_hSendPointerMotion->m_original)(thisptr, time, fixed.value_or(local));
}

static void hkSetPointerFocus(void* thisptr, SP<CWLSurfaceResource> surf, const Vector2D& local) {
    const auto fixed = zoomedLocal(surf);
    rc<origSetPointerFocus>(g_hSetPointerFocus->m_original)(thisptr, surf, fixed.value_or(local));
}

// Hyprland's move/resize drags work in cursor coords: give them world coords.
static void hkDragMouseMove(void* thisptr, const Vector2D& pos) {
    const auto mon = monitorAt(pos);
    auto       s   = activeFor(mon);
    rc<origDragMouseMove>(g_hDragMouseMove->m_original)(thisptr, s ? toWorld(mon, *s, pos) : pos);
    applyEdgeLock();
}
static void hkDragBegin(void* thisptr, SP<Layout::ITarget> target, eMouseBindMode mode, std::optional<Layout::eRectCorner> edge, bool excl) {
    g_lock = {};
    g_inDrag++;
    rc<origDragBegin>(g_hDragBegin->m_original)(thisptr, target, mode, edge, excl);
    g_inDrag--;
}
static bool hkDragUpdate(void* thisptr) {
    g_inDrag++;
    const bool r = rc<origDragVoid>(g_hDragUpdate->m_original)(thisptr);
    g_inDrag--;
    return r;
}
static void bake(MONITORID id);
static bool hkDragEnd(void* thisptr) {
    g_inDrag++;
    const bool wasActive = rc<origDragEnd>(g_hDragEnd->m_original)(thisptr);
    g_inDrag--;
    g_lock = {};
    for (auto& [id, st] : g_zoom) {
        if (st.bakeAfterDrag && !st.bakePending) {
            st.bakePending = true;
            const auto mid = id;
            g_pEventLoopManager->doLater([mid] { bake(mid); });
        }
    }
    return wasActive;
}
static Vector2D hkMouseCoords(void* thisptr) {
    g_cntCoords++;
    const auto p = rc<origMouseCoords>(g_hMouseCoords->m_original)(thisptr);
    if (g_inDrag <= 0)
        return p;
    const auto mon = monitorAt(p);
    auto       s   = activeFor(mon);
    return s ? toWorld(mon, *s, p) : p;
}

// processMouseDownNormal/setCursorIconOnBorder inline getMouseCoordsInternal: convert their first cursor read
static Vector2D hkPointerPos(void* thisptr) {
    const auto p = rc<origPointerPos>(g_hPointerPos->m_original)(thisptr);
    if (g_inBorderIcon > 0) {
        g_inBorderIcon = 0;
        const auto mon = monitorAt(p);
        auto       s   = activeFor(mon);
        return s ? toWorld(mon, *s, p) : p;
    }
    if (g_clickPhase == 2) {
        g_clickPhase = 0;
        const auto mon = monitorAt(p);
        auto       s   = activeFor(mon);
        if (!s)
            return p;
        // pinned windows are drawn unzoomed: keep the screen point
        const auto W = Desktop::viewState()->hitTest().windowAt(p, Desktop::View::ALLOW_FLOATING | Desktop::View::RESERVED_EXTENTS | Desktop::View::INPUT_EXTENTS);
        if (W && !windowZoomable(W, mon))
            return p;
        g_clickWorld   = toWorld(mon, *s, p);
        g_clickMon     = mon;
        g_clickWorldOn = true;
        return g_clickWorld;
    }
    return p;
}

// Click on a window border starts a resize: the check runs on the cursor read right after the keybind manager.
static void hkMouseDown(void* thisptr, const IPointer::SButtonEvent& e, SP<IPointer> mouse) {
    const auto MON0 = Desktop::focusState()->monitor();
    g_clickPhase    = 1;
    rc<origMouseDown>(g_hMouseDown->m_original)(thisptr, e, mouse);
    const bool usedWorld = g_clickWorldOn;
    g_clickPhase    = 0;
    g_clickWorldOn  = false;
    if (!usedWorld)
        return;
    // the monitor focus at the end used the world point: keep the one under the real cursor
    const auto RM = monitorAt(rawCursor());
    if (RM && Desktop::focusState()->monitor() != RM && Desktop::focusState()->monitor() != MON0)
        Desktop::focusState()->rawMonitorFocus(RM);
}
static bool hkBindMouse(void* thisptr, const IPointer::SButtonEvent& e, SP<IPointer> mouse, bool b) {
    const int ph = g_clickPhase;
    g_clickPhase = 0;
    const bool r = rc<origBindMouse>(g_hBindMouse->m_original)(thisptr, e, mouse, b);
    if (ph == 1)
        g_clickPhase = 2;
    return r;
}
static void hkBorderIcon(void* thisptr, PHLWINDOW w) {
    const auto mon = w ? w->m_monitor.lock() : nullptr;
    const bool conv = w && activeFor(mon) && windowZoomable(w, mon);
    g_inBorderIcon = conv;
    rc<origBorderIcon>(g_hBorderIcon->m_original)(thisptr, w);
    g_inBorderIcon = 0;
}

// ── Commands ──
static PHLMONITOR cursorMonitor() {
    auto m = monitorAt(rawCursor());
    if (!m && !State::monitorState()->monitors().empty())
        m = State::monitorState()->monitors().front();
    return m;
}

static void zoomTo(const PHLMONITOR& m, double target, std::optional<Vector2D> anchorLocal, double speed) {
    if (speed > 0)
        traceStart(std::format("zoomTo {:.3f} speed {:.1f} (tiled reset/restore path)", target, speed));
    auto& s   = g_zoom[m->m_id];
    s.speed   = speed;
    s.tToZero = false;
    target  = std::clamp(target, g_minZoom, g_maxZoom);
    if (std::abs(target - 1.0) < 0.015)
        target = 1.0;
    const Vector2D A = anchorLocal.value_or(rawCursor() - m->m_position);
    if (m->m_activeWorkspace)
        s.ws = m->m_activeWorkspace->addressableName();
    s.anchorScreen   = A;
    s.anchorWorld    = (A - s.t) / s.z;
    s.target         = target;
    if (!s.animating)
        s.last = std::chrono::steady_clock::now();
    s.animating = std::abs(std::log(s.z) - std::log(target)) > 2e-4;
    if (!s.animating && !s.bakePending) {
        s.bakePending = true;
        const auto id = m->m_id;
        g_pEventLoopManager->doLater([id] { bake(id); });
    }
    g_pHyprRenderer->damageMonitor(m);
}

static std::string cmdHandler(const std::string& full) {
    std::istringstream       in(full);
    std::vector<std::string> a;
    for (std::string w; in >> w;)
        a.push_back(w);
    // a[0] == "canvaszoom"
    if (a.size() < 2)
        return "usage: canvaszoom step <n> [x y] | set <z> [x y] | reset | get | config <key> <value>";

    const auto mon = cursorMonitor();
    if (!mon)
        return "error: no monitor";
    auto&      s   = g_zoom[mon->m_id];

    auto anchor = [&](size_t i) -> std::optional<Vector2D> {
        if (a.size() > i + 1)
            return Vector2D{std::stod(a[i]), std::stod(a[i + 1])};
        return std::nullopt;
    };

    try {
        if (a[1] == "hooks") {
            std::string r = std::format("all {} calls: render {} should {} damage {} coords {} hit {}\n", g_cntAll, g_cntRender, g_cntShould, g_cntDamage, g_cntCoords, g_cntHit);
            for (auto& l : g_hookInfo)
                r += l + "\n";
            return r;
        }
        if (a[1] == "damage") {
            const auto r = std::format("{{\"draws\":{},\"avgDamageExtentPx\":{:.0f}}}", g_dmgN, g_dmgN ? g_dmgArea / g_dmgN : 0.0);
            g_dmgArea = 0;
            g_dmgN    = 0;
            return r;
        }
        if (a[1] == "get") {
            // dragged window box in screen px + cursor monitor rect, for the daemon's edge push
            std::string drag = "\"drag\":\"\"";
            const auto& DC   = g_layoutManager->dragController();
            if (const auto T = DC->target(); T && T->window()) {
                CBox b = T->position();
                if (auto as = activeFor(mon); as && windowZoomable(T->window(), mon))
                    b = toScreen(mon, *as, b);
                const auto MD = DC->mode();
                drag = std::format("\"drag\":\"0x{:x}\",\"dragmode\":\"{}\",\"dragtiled\":{},\"dragbox\":[{:.1f},{:.1f},{:.1f},{:.1f}]",
                                   rc<uintptr_t>(T->window().get()), MD == MBIND_MOVE ? "move" : "resize", DC->draggingTiled() ? "true" : "false", b.x, b.y, b.w, b.h);
            }
            return std::format("{{\"zoom\":{:.6f},\"target\":{:.6f},\"tx\":{:.3f},\"ty\":{:.3f},\"animating\":{},\"active\":{},\"monitor\":\"{}\",\"renders\":{},\"zoomedRenders\":{},\"bx\":{:.0f},\"by\":{:.0f},\"panning\":{},\"mon\":[{:.0f},{:.0f},{:.0f},{:.0f}],{}}}",
                               s.z, s.target, s.t.x, s.t.y, s.animating ? "true" : "false", activeFor(mon) ? "true" : "false", mon->m_name, g_cntRender, g_cntRenderZoomed,
                               g_bakedTotal.x, g_bakedTotal.y, panAnimating() ? "true" : "false", mon->m_position.x, mon->m_position.y, mon->m_size.x, mon->m_size.y, drag);
        }
        // pan <dx> <dy> [screen]: move the active workspace's floating windows (screen = divided by zoom)
        if (a[1] == "pan" && a.size() >= 4) {
            Vector2D d = {std::stod(a[2]), std::stod(a[3])};
            if (a.size() >= 5 && a[4] == "screen")
                if (auto as = activeFor(mon))
                    d = d / as->z;
            panCanvas(mon, d);
            return "ok";
        }
        // handoff <z>: set the zoom of Super+D's saved positions in the same batch as the float toggles
        if (a[1] == "handoff" && a.size() >= 3) {
            const double z  = std::clamp(std::stod(a[2]), g_minZoom, g_maxZoom);
            const auto   ws = mon->m_activeWorkspace;
            if (!ws || !workspaceZoomable(mon))
                return "error: workspace not zoomable";
            if (workspaceTiled(ws))
                return "error: workspace still tiled";
            const std::string WSN = ws->addressableName();
            g_savedZoom.erase(WSN);
            const bool ONE = std::abs(z - 1.0) < 0.015;
            handoffZoom(mon, ONE ? 1.0 : z, false, !ONE);
            g_parked.erase(WSN);
            g_lastWs[mon->m_id] = WSN;
            return "ok";
        }
        if (a[1] == "wsofs" && a.size() >= 3) {
            const auto it = g_wsMoved.find(a[2]);
            const auto v  = it == g_wsMoved.end() ? Vector2D{} : it->second;
            return std::format("{:.0f} {:.0f}", v.x, v.y);
        }
        if (a[1] == "lock" && a.size() >= 3) {
            if (a[2] == "clear") {
                g_lock = {};
                return "ok";
            }
            if (a.size() < 7)
                return "error: lock <addr> <l> <t> <r> <b>";
            auto num = [](const std::string& v) { return v == "-" ? NAN : std::stod(v); };
            SEdgeLock L;
            L.addr = std::stoull(a[2], nullptr, 16);
            L.l = num(a[3]); L.t = num(a[4]); L.r = num(a[5]); L.b = num(a[6]);
            g_lock = L;
            applyEdgeLock();
            return "ok";
        }
        if ((a[1] == "step" || a[1] == "set") && workspaceTiled(mon->m_activeWorkspace))
            return "ok: tiled workspace, zoom stays at 1";
        if (a[1] == "step" || a[1] == "set" || a[1] == "reset")
            g_savedZoom.clear();
        if (a[1] == "saved") {
            std::string r = "{";
            for (auto& [w, z] : g_savedZoom)
                r += std::format("{}\"{}\":{:.4f}", r.size() > 1 ? "," : "", w, z);
            return r + "}";
        }
        if (a[1] == "step" && a.size() >= 3) {
            const double n = std::stod(a[2]);
            zoomTo(mon, s.target * std::pow(g_step, n), anchor(3));
            return "ok";
        }
        if (a[1] == "set" && a.size() >= 3) {
            zoomTo(mon, std::stod(a[2]), anchor(3));
            return "ok";
        }
        if (a[1] == "reset") {
            zoomTo(mon, 1.0, mon->m_size / 2.0);
            return "ok";
        }
        if (a[1] == "config" && a.size() >= 4) {
            const double v = std::stod(a[3]);
            if (a[2] == "step")
                g_step = std::clamp(v, 1.01, 2.0);
            else if (a[2] == "min")
                g_minZoom = std::clamp(v, 0.05, 1.0);
            else if (a[2] == "max")
                g_maxZoom = std::clamp(v, 1.0, 10.0);
            else if (a[2] == "speed")
                g_speed = std::clamp(v, 2.0, 60.0);
            else if (a[2] == "tiledspeed")
                g_tiledSpeed = std::clamp(v, 2.0, 60.0);
            else if (a[2] == "fulldamage")
                g_fullDamage = v != 0;
            else if (a[2] == "blurfix")
                g_blurFix = v != 0;
            else if (a[2] == "eatwheel")
                g_eatWheel = v != 0;
            else if (a[2] == "trace")
                g_trace = v != 0;
            else if (a[2] == "togglehandoff")
                g_toggleHandoff = v != 0;
            else if (a[2] == "pansmooth")
                g_panSmooth = v != 0;
            else if (a[2] == "panstiffness")
                g_panStiffness = std::clamp(v, 10.0, 2000.0);
            else if (a[2] == "pandamping")
                g_panDamping = std::clamp(v, 1.0, 200.0);
            else
                return "error: unknown key";
            return "ok";
        }
    } catch (std::exception& e) { return std::string{"error: "} + e.what(); }
    return "error: bad command";
}

// ── Init ──
static CFunctionHook* hookFn(const std::string& name, const std::string& mustContain, void* dst) {
    for (auto const& f : HyprlandAPI::findFunctionsByName(PHANDLE, name)) {
        // exact name: "renderWorkspaceWindows" must not match "renderWorkspaceWindowsFullscreen"
        if (f.demangled.find("::" + name + "(") == std::string::npos || f.demangled.find(mustContain) == std::string::npos)
            continue;
        g_hookInfo.push_back(std::format("{} @ {} -> {}", name, f.address, f.demangled.substr(0, 160)));
        auto h = HyprlandAPI::createFunctionHook(PHANDLE, f.address, dst);
        if (!h || !h->hook())
            throw std::runtime_error("canvaszoom: failed to hook " + name);
        return h;
    }
    throw std::runtime_error("canvaszoom: symbol not found: " + name + " / " + mustContain);
}

static Input::ModifierMask relevantMods(Input::ModifierMask m) {
    // caps lock and num lock never matter
    return Input::ModifierMask{sc<uint8_t>(sc<uint8_t>(m) & ~(sc<uint8_t>(Input::HL_MODIFIER_CAPS) | sc<uint8_t>(Input::HL_MODIFIER_MOD2)))};
}

static SP<IPC::Socket1::SCommand> g_cmd;
static Hyprutils::Signal::CHyprSignalListener g_openListener;
static Hyprutils::Signal::CHyprSignalListener g_axisListener;
static Hyprutils::Signal::CHyprSignalListener g_barFloatListener, g_barWorkspaceListener, g_barFullscreenListener;
static Hyprutils::Signal::CHyprSignalListener g_barButtonListener;

static void onAxis(IPointer::SAxisEvent e, Event::SCallbackInfo& info) {
    if (!g_eatWheel || e.source != WL_POINTER_AXIS_SOURCE_WHEEL || e.axis != WL_POINTER_AXIS_VERTICAL_SCROLL)
        return;
    if (relevantMods(g_pInputManager->getModsFromAllKBs()) != g_wheelMods)
        return;
    info.cancelled = true; // the daemon zooms; the window under the cursor must not scroll
}

// New floating windows centered on the monitor in world coords: move them to the screen center
static void recenterNewWindow(PHLWINDOW w) {
    if (!w || !w->isFloating() || !w->m_workspace)
        return;
    const auto mon = w->m_monitor.lock();
    auto       s   = activeFor(mon);
    if (!s || w->m_workspace != mon->m_activeWorkspace || !windowZoomable(w, mon))
        return;
    const auto target = w->layoutTarget();
    if (!target)
        return;
    const CBox     box  = target->position();
    const Vector2D c    = box.middle();
    const Vector2D monC = mon->m_position + mon->m_size / 2.0;
    // Hyprland centers on the floating work area (monitor minus bars), not the monitor
    const Vector2D waC = target->space() ? target->space()->workArea(true).middle() : monC;
    const bool atMon = std::abs(c.x - monC.x) <= 4 && std::abs(c.y - monC.y) <= 4;
    const bool atWa  = std::abs(c.x - waC.x) <= 4 && std::abs(c.y - waC.y) <= 4;
    if (!atMon && !atWa)
        return; // placed by a rule or the app: leave it
    const Vector2D scr  = atWa ? waC : monC; // keep the spot Hyprland meant, on screen
    const Vector2D want = mon->m_position + (scr - mon->m_position - s->t) / s->z;
    const Vector2D d    = {std::round(want.x - c.x), std::round(want.y - c.y)};
    if (d.x == 0 && d.y == 0)
        return;
    g_layoutManager->moveTarget(d, target);
    w->positionAnimation()->warp();
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

struct SCfgVars {
    SP<Config::Values::CFloatValue> step, minZoom, maxZoom, speed, tiledSpeed, panStiffness, panDamping;
    SP<Config::Values::CBoolValue>  eatWheel, panSmooth, toggleHandoff, blurFix, fullDamage;
    SP<Config::Values::CStringValue> wheelMods;
};
static SCfgVars                                g_cfg;
static Hyprutils::Signal::CHyprSignalListener g_reloadListener;

static void registerConfig() {
    using namespace Config::Values;
    // names must be string literals (stored as const char*)
    auto f = [](const char* n, const char* d, double def, double lo, double hi) { return makeShared<CFloatValue>(n, d, def, SFloatValueOptions{.min = lo, .max = hi}); };
    auto b = [](const char* n, const char* d, bool def) { return makeShared<CBoolValue>(n, d, def); };
    g_cfg.step          = f("plugin:canvaszoom:step", "Zoom factor per wheel click", 1.12, 1.01, 2.0);
    g_cfg.minZoom       = f("plugin:canvaszoom:min", "Smallest zoom", 0.2, 0.05, 1.0);
    g_cfg.maxZoom       = f("plugin:canvaszoom:max", "Largest zoom", 10.0, 1.0, 10.0);
    g_cfg.speed         = f("plugin:canvaszoom:speed", "Zoom animation speed (1/s)", 16.0, 2.0, 60.0);
    g_cfg.tiledSpeed    = f("plugin:canvaszoom:tiled_speed", "Zoom reset speed when the workspace becomes tiled (1/s)", 9.0, 2.0, 60.0);
    g_cfg.panStiffness  = f("plugin:canvaszoom:pan_stiffness", "Canvas pan spring stiffness", 140.0, 10.0, 2000.0);
    g_cfg.panDamping    = f("plugin:canvaszoom:pan_damping", "Canvas pan spring damping", 16.0, 1.0, 200.0);
    g_cfg.eatWheel      = b("plugin:canvaszoom:eat_wheel", "The zoom wheel does not scroll the window under the cursor", true);
    g_cfg.wheelMods     = makeShared<CStringValue>("plugin:canvaszoom:wheel_mods", "Modifiers of the zoom wheel (bind syntax)", "SUPER");
    g_cfg.panSmooth     = b("plugin:canvaszoom:pan_smooth", "Spring on canvas pans", true);
    g_cfg.toggleHandoff = b("plugin:canvaszoom:toggle_handoff", "Tiled/floating toggle keeps the windows' look", true);
    g_cfg.blurFix       = b("plugin:canvaszoom:blur_fix", "Draw blur at the zoomed window box", true);
    g_cfg.fullDamage    = b("plugin:canvaszoom:full_damage", "Repaint the whole monitor while zoomed", false);
    for (const SP<IValue>& v : std::initializer_list<SP<IValue>>{g_cfg.step, g_cfg.minZoom, g_cfg.maxZoom, g_cfg.speed, g_cfg.tiledSpeed, g_cfg.panStiffness, g_cfg.panDamping,
                                                                   g_cfg.eatWheel, g_cfg.panSmooth, g_cfg.toggleHandoff, g_cfg.blurFix, g_cfg.fullDamage, g_cfg.wheelMods})
        HyprlandAPI::addConfigValueV2(PHANDLE, v);
}

static void applyConfig() {
    g_step          = g_cfg.step->value();
    g_minZoom       = g_cfg.minZoom->value();
    g_maxZoom       = std::max<double>(g_minZoom, g_cfg.maxZoom->value());
    g_speed         = g_cfg.speed->value();
    g_tiledSpeed    = g_cfg.tiledSpeed->value();
    g_panStiffness  = g_cfg.panStiffness->value();
    g_panDamping    = g_cfg.panDamping->value();
    g_eatWheel      = g_cfg.eatWheel->value();
    g_wheelMods     = relevantMods(Keybinds::modMaskFromString(g_cfg.wheelMods->value()));
    g_panSmooth     = g_cfg.panSmooth->value();
    g_toggleHandoff = g_cfg.toggleHandoff->value();
    g_blurFix       = g_cfg.blurFix->value();
    g_fullDamage    = g_cfg.fullDamage->value();
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    PHANDLE = handle;

    if (std::string{__hyprland_api_get_hash()} != std::string{__hyprland_api_get_client_hash()}) {
        HyprlandAPI::addNotification(PHANDLE, "[canvaszoom] built for a different Hyprland: rebuild it", CHyprColor{1.0, 0.3, 0.3, 1.0}, 8000);
        throw std::runtime_error("canvaszoom: version mismatch");
    }

    g_hRenderWsWindows   = hookFn("renderWorkspaceWindows", "eSceneMode", (void*)hkRenderWsWindows);
    g_hShouldRender      = hookFn("shouldRenderWindow", "CMonitor", (void*)hkShouldRender);
    g_hDamageSurface     = hookFn("damageSurface", "IHyprRenderer::damageSurface", (void*)hkDamageSurface);
    g_hDamageWindow      = hookFn("damageWindow", "IHyprRenderer::damageWindow", (void*)hkDamageWindow);
    g_hDamageBox         = hookFn("damageBox", "CBox const&, bool", (void*)hkDamageBox);
    g_hWindowAtInternal  = hookFn("windowAtInternal", "CViewHitTester::windowAtInternal", (void*)hkWindowAtInternal);
    g_hWindowSurfaceAt   = hookFn("windowSurfaceAt", "CViewHitTester::windowSurfaceAt", (void*)hkWindowSurfaceAt);
    g_hSendPointerMotion = hookFn("sendPointerMotion", "CSeatManager::sendPointerMotion", (void*)hkSendPointerMotion);
    g_hSetPointerFocus   = hookFn("setPointerFocus", "CSeatManager::setPointerFocus", (void*)hkSetPointerFocus);
    g_hDragMouseMove     = hookFn("mouseMove", "CDragStateController::mouseMove", (void*)hkDragMouseMove);
    g_hDragBegin         = hookFn("dragBegin", "CDragStateController::dragBegin", (void*)hkDragBegin);
    g_hDragUpdate        = hookFn("updateDragWindow", "CDragStateController::updateDragWindow", (void*)hkDragUpdate);
    g_hDragEnd           = hookFn("dragEnd", "CDragStateController::dragEnd", (void*)hkDragEnd);
    g_hDrawTex           = hookFn("draw", "CGLElementRenderer::draw(Render::CRenderContext&, Hyprutils::Memory::CWeakPointer<CTexPassElement>", (void*)hkDrawTex);
    g_hDrawBorder        = hookFn("draw", "CGLElementRenderer::draw(Render::CRenderContext&, Hyprutils::Memory::CWeakPointer<CBorderPassElement>", (void*)hkDrawBorder);
    g_hPreDrawTex        = hookFn("drawTex", "IElementRenderer::drawTex", (void*)hkPreDrawTex);
    g_hAllClients        = hookFn("renderAllClientsForWorkspace", "eSceneMode", (void*)hkAllClients);
    g_hShadow1           = hookFn("drawShadowInternal", "CGradientValueData const&, float, Render::SWindowRenderPresentation", (void*)hkShadow1);
    g_hShadow2           = hookFn("drawShadowInternal", "CGradientValueData const&, Config::CGradientValueData const&, float, float", (void*)hkShadow2);
    g_hRenderWindow      = hookFn("renderWindow", "IHyprRenderer::renderWindow", (void*)hkRenderWindow);
    g_hMouseCoords       = hookFn("getMouseCoordsInternal", "CInputManager::getMouseCoordsInternal", (void*)hkMouseCoords);
    g_hMouseDown         = hookFn("processMouseDownNormal", "CInputManager::processMouseDownNormal", (void*)hkMouseDown);
    g_hBindMouse         = hookFn("onMouseEvent", "CKeybindManager::onMouseEvent", (void*)hkBindMouse);
    g_hBorderIcon        = hookFn("setCursorIconOnBorder", "CInputManager::setCursorIconOnBorder", (void*)hkBorderIcon);
    g_hPointerPos        = hookFn("position", "CPointerManager::position()", (void*)hkPointerPos);

    registerConfig();
    g_reloadListener = Event::bus()->m_events.config.reloaded.listen([] { applyConfig(); });
    HyprlandAPI::reloadConfig();
    applyConfig();

    g_openListener = Event::bus()->m_events.window.open.listen([](PHLWINDOW w) {
        recenterNewWindow(w);
        CanvasWindowBar::add(w);
        CanvasWindowBar::refresh();
    });
    g_barFloatListener = Event::bus()->m_events.window.floating.listen([](PHLWINDOW) { CanvasWindowBar::refresh(); });
    g_barWorkspaceListener = Event::bus()->m_events.window.moveToWorkspace.listen([](PHLWINDOW, PHLWORKSPACE) { CanvasWindowBar::refresh(); });
    g_barFullscreenListener = Event::bus()->m_events.window.fullscreen.listen([](PHLWINDOW) { CanvasWindowBar::refresh(); });
    g_barButtonListener = Event::bus()->m_events.input.mouse.button.listen([](IPointer::SButtonEvent event, Event::SCallbackInfo&) {
        CanvasWindowBar::release(event);
    });
    for (const auto& window : Desktop::windowState()->windows())
        CanvasWindowBar::add(window);
    CanvasWindowBar::rollTimer = wl_event_loop_add_timer(g_pCompositor->m_wlEventLoop, CanvasWindowBar::rollFrame, nullptr);
    g_panTimer = wl_event_loop_add_timer(g_pCompositor->m_wlEventLoop, panTick, nullptr);
    g_traceTimer = wl_event_loop_add_timer(g_pCompositor->m_wlEventLoop, traceTick, nullptr);
    g_axisListener = Event::bus()->m_events.input.mouse.axis.listen(onAxis);

    g_cmd = HyprlandAPI::registerHyprCtlCommand(PHANDLE,
                                                IPC::Socket1::SCommand{
                                                    .name    = "canvaszoom",
                                                    .match   = IPC::Socket1::COMMAND_MATCH_PREFIX,
                                                    .handler = [](const IPC::Socket1::SRequest& req) { return IPC::Socket1::SResponse{cmdHandler(req.command)}; },
                                                });

    return {"canvaszoom", "Render-side zoom for the infinite desktop (windows only)", "near", "0.1"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    if (CanvasWindowBar::rollTimer) {
        wl_event_source_remove(CanvasWindowBar::rollTimer);
        CanvasWindowBar::rollTimer=nullptr;
    }
    // leave the canvas as it looks: bake whatever is left at the current zoom
    for (auto& [id, s] : g_zoom) {
        s.animating = false;
        bake(id);
    }
    if (g_panTimer)
        wl_event_source_remove(g_panTimer);
    if (g_traceTimer)
        wl_event_source_remove(g_traceTimer);
    g_traceTimer = nullptr;
    g_panTimer = nullptr;
    g_openListener.reset();
    g_axisListener.reset();
    g_barFloatListener.reset();
    g_barWorkspaceListener.reset();
    g_barFullscreenListener.reset();
    g_barButtonListener.reset();
    if (g_cmd)
        HyprlandAPI::unregisterHyprCtlCommand(PHANDLE, g_cmd);
    g_cmd.reset();
}
