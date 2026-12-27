// livedrag: a ghost keeps the dragged tiled window's slot and the others reflow live (master / dwindle)

#include <algorithm>
#include <cmath>
#include <format>
#include <functional>
#include <optional>
#include <vector>

#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/animation/AnimationManager.hpp>
#include <hyprland/src/config/shared/animation/AnimationTree.hpp>
#include <hyprland/src/config/ConfigValue.hpp>
#include <hyprland/src/config/shared/complex/ComplexDataTypes.hpp>
#include <hyprland/src/config/shared/workspace/WorkspaceRuleManager.hpp>
#include <hyprland/src/config/values/types/IntValue.hpp>
#include <hyprland/src/config/values/types/BoolValue.hpp>
#include <hyprland/src/config/values/types/StringValue.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/layout/LayoutManager.hpp>
#include <hyprland/src/layout/algorithm/Algorithm.hpp>
#include <hyprland/src/layout/algorithm/TiledAlgorithm.hpp>
#include <hyprland/src/layout/algorithm/tiled/dwindle/DwindleAlgorithm.hpp>
#include <hyprland/src/layout/algorithm/tiled/master/MasterAlgorithm.hpp>
#include <hyprland/src/layout/space/Space.hpp>
#include <hyprland/src/layout/supplementary/DragController.hpp>
#include <hyprland/src/layout/target/Target.hpp>
#include <hyprland/src/managers/fullscreen/FullscreenController.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/plugins/PluginAPI.hpp>

using namespace Layout;
using namespace Layout::Tiled;

inline HANDLE PHANDLE = nullptr;

// ── private member access (explicit instantiation may name private members) ──
template <typename Tag, typename Tag::type M>
struct SRob {
    friend typename Tag::type robbed(Tag) {
        return M;
    }
};
struct SMasterNodesTag {
    using type = std::vector<SP<SMasterNodeData>> CMasterAlgorithm::*;
    friend type robbed(SMasterNodesTag);
};
struct SDwindleNodesTag {
    using type = std::vector<SP<SDwindleNodeData>> CDwindleAlgorithm::*;
    friend type robbed(SDwindleNodesTag);
};
struct SDragHotspotTag {
    using type = Vector2D Supplementary::CDragStateController::*;
    friend type robbed(SDragHotspotTag);
};
template struct SRob<SMasterNodesTag, &CMasterAlgorithm::m_masterNodesData>;
template struct SRob<SDwindleNodesTag, &CDwindleAlgorithm::m_dwindleNodesData>;
template struct SRob<SDragHotspotTag, &Supplementary::CDragStateController::m_dragHotspot>;

static std::vector<SP<SMasterNodeData>>& masterNodes(CMasterAlgorithm* a) {
    return a->*robbed(SMasterNodesTag{});
}
static std::vector<SP<SDwindleNodeData>>& dwindleNodes(CDwindleAlgorithm* a) {
    return a->*robbed(SDwindleNodesTag{});
}

// ── ghost target: holds a slot, has no window ──
class CGhostTarget : public ITarget {
  public:
    static SP<CGhostTarget> create() {
        auto p   = SP<CGhostTarget>(new CGhostTarget());
        p->m_self = p;
        return p;
    }
    virtual ~CGhostTarget() = default;

    virtual eTargetType type() {
        return TARGET_TYPE_WINDOW;
    }
    virtual PHLWINDOW window() const {
        return nullptr;
    }
    virtual bool floating() {
        return false;
    }
    virtual void setFloating(bool) {}
    virtual std::expected<SGeometryRequested, eGeometryFailure> desiredGeometry() {
        return std::unexpected(GEOMETRY_NO_DESIRED);
    }
    virtual std::optional<Vector2D> minSize() {
        return std::nullopt;
    }
    virtual std::optional<Vector2D> maxSize() {
        return std::nullopt;
    }
    virtual void damageEntire() {}
    virtual void warpPositionSize() {}
    virtual void onUpdateSpace() {}

  private:
    CGhostTarget() = default;
};

// ── config ──
static struct {
    SP<Config::Values::CBoolValue>   enabled;
    SP<Config::Values::CStringValue> masterMode;
    SP<Config::Values::CStringValue> dwindleMode;
    SP<Config::Values::CBoolValue>   resize;
} g_cfg;

// ── session ──
static SP<CGhostTarget> g_ghost;
static PHLWINDOWREF     g_lastDropped;
static struct {
    bool           active = false;
    WP<ITarget>    target; // the dragged window's target
    WP<CAlgorithm> algo;   // where the ghost lives (null = nowhere)
    bool           inEnd   = false;
    int            reorders = 0;
    Vector2D       floatSize; // size right after Hyprland floated it (goal when there is no slot)
    Vector2D       goalSize;
    bool           sized = false;
} g_s;

static PHLANIMVAR<Vector2D> g_sizeAnim; // dragged window size, animated with the windowsMove config

static CFunctionHook* g_hChangeFloating = nullptr;
static CFunctionHook* g_hMasterMoved    = nullptr;
static CFunctionHook* g_hDwindleMoved   = nullptr;

static CMasterAlgorithm* asMaster(const SP<CAlgorithm>& a) {
    return a && a->tiledAlgo() ? dynamic_cast<CMasterAlgorithm*>(a->tiledAlgo().get()) : nullptr;
}
static CDwindleAlgorithm* asDwindle(const SP<CAlgorithm>& a) {
    return a && a->tiledAlgo() ? dynamic_cast<CDwindleAlgorithm*>(a->tiledAlgo().get()) : nullptr;
}
static bool supported(const SP<CAlgorithm>& a) {
    if (!a || !a->space() || !a->space()->workspace())
        return false;
    if (Fullscreen::controller()->hasFullscreen(a->space()->workspace(), true))
        return false;
    return asMaster(a) || asDwindle(a);
}

// A slot = one leaf of the layout, in visual order.
struct SSlot {
    WP<ITarget>* target;
    CBox         box;
};

static void dwindleInOrder(const SP<SDwindleNodeData>& n, std::vector<SSlot>& out, int depth = 0) {
    if (!n || depth > 256)
        return;
    if (n->isNode) {
        dwindleInOrder(n->children[0].lock(), out, depth + 1);
        dwindleInOrder(n->children[1].lock(), out, depth + 1);
    } else
        out.push_back({&n->pTarget, n->box});
}

static std::vector<SSlot> slotsOf(const SP<CAlgorithm>& a) {
    std::vector<SSlot> out;
    if (auto m = asMaster(a)) {
        auto& v = masterNodes(m);
        // calculateWorkspace lays out masters, then the stack, each in vector order
        for (auto& n : v)
            if (n->isMaster)
                out.push_back({&n->pTarget, CBox{n->position, n->size}});
        for (auto& n : v)
            if (!n->isMaster)
                out.push_back({&n->pTarget, CBox{n->position, n->size}});
    } else if (auto d = asDwindle(a)) {
        for (auto& n : dwindleNodes(d))
            if (!n->pParent) {
                dwindleInOrder(n, out);
                break;
            }
    }
    return out;
}

static int indexOf(const std::vector<SSlot>& s, const SP<ITarget>& t) {
    for (size_t i = 0; i < s.size(); ++i)
        if (s[i].target->lock() == t)
            return (int)i;
    return -1;
}

static bool replaceInSlots(const SP<CAlgorithm>& a, const SP<ITarget>& from, const SP<ITarget>& to) {
    auto s = slotsOf(a);
    int  i = indexOf(s, from);
    if (i < 0)
        return false;
    *s[i].target = to;
    return true;
}

static void removeGhost() {
    const auto A = g_s.algo.lock();
    g_s.algo.reset();
    if (!A || !A->tiledAlgo() || indexOf(slotsOf(A), g_ghost) < 0)
        return;
    A->tiledAlgo()->removeTarget(g_ghost); // native removal: siblings / stack fill the gap
}

static void insertGhost(const SP<CAlgorithm>& a) {
    // native insertion at the cursor (master: drop_at_cursor rules, dwindle: split under the cursor)
    a->tiledAlgo()->newTarget(g_ghost);
    if (indexOf(slotsOf(a), g_ghost) >= 0)
        g_s.algo = a;
}

static bool useSwap(const SP<CAlgorithm>& a) {
    const auto& v = asMaster(a) ? g_cfg.masterMode : g_cfg.dwindleMode;
    return v && v->value() == "swap";
}

// Move the ghost to the slot under `p`, shifting (or swapping) the windows in between.
static void reorderToward(const SP<CAlgorithm>& a, const Vector2D& p) {
    auto s = slotsOf(a);
    int  i = indexOf(s, g_ghost);
    if (i < 0)
        return;
    int j = -1;
    for (size_t k = 0; k < s.size(); ++k)
        if (s[k].box.containsPoint(p)) {
            j = (int)k;
            break;
        }
    if (j < 0 || j == i)
        return;

    std::vector<WP<ITarget>> t;
    t.reserve(s.size());
    for (auto& sl : s)
        t.push_back(*sl.target);

    if (useSwap(a))
        std::swap(t[i], t[j]);
    else {
        auto g = t[i];
        t.erase(t.begin() + i);
        t.insert(t.begin() + j, g);
    }
    for (size_t k = 0; k < s.size(); ++k)
        *s[k].target = t[k];

    for (auto& sl : s)
        if (auto T = sl.target->lock(); T && T->window())
            T->window()->presentation().setAnimationsToMove();

    g_s.reorders++;
    a->tiledAlgo()->recalculate();
}

// ── dragged window follows the ghost's size (slot size as CWindowTarget::updatePos, no pseudo/aspect) ──
static Vector2D tiledSizeFor(const SP<CAlgorithm>& a, const CBox& slot, const PHLWINDOW& w) {
    static auto PGAPSINDATA = CConfigValue<Config::IComplexConfigValue>("general:gaps_in");
    auto* const PGAPSIN     = sc<Config::CCssGapData*>(PGAPSINDATA.ptr());
    const auto  WS          = a->space()->workspace();
    const auto  RULE        = Config::workspaceRuleMgr()->getWorkspaceRuleFor(WS);
    const auto  gaps        = (RULE && RULE->m_gapsIn.has_value()) ? RULE->m_gapsIn.value() : *PGAPSIN;
    const auto& WA          = a->space()->workArea();
    const auto  sticks      = [](double x, double y) { return std::abs(x - y) < 2; };
    const bool  L           = sticks(slot.x, WA.x);
    const bool  R           = sticks(slot.x + slot.w, WA.x + WA.w);
    const bool  T           = sticks(slot.y, WA.y);
    const bool  B           = sticks(slot.y + slot.h, WA.y + WA.h);
    Vector2D    size        = slot.size() - Vector2D(double((L ? 0 : gaps.m_left) + (R ? 0 : gaps.m_right)), double((T ? 0 : gaps.m_top) + (B ? 0 : gaps.m_bottom)));
    const auto  RES         = w->getFullWindowReservedArea();
    return size - (RES.topLeft + RES.bottomRight);
}

static bool resizeOn() {
    return g_cfg.resize && g_cfg.resize->value();
}

// Put the window at `size`, the grab point keeping its relative spot under the cursor.
static void applySize(const SP<ITarget>& t, Vector2D size) {
    const auto& DC = g_layoutManager->dragController();
    if (!DC || DC->target() != t || !t->floating())
        return;
    const auto MINSZ = t->minSize().value_or(Vector2D{MIN_WINDOW_SIZE, MIN_WINDOW_SIZE});
    const auto MAXSZ = t->maxSize().value_or(Vector2D{1e6, 1e6});
    size             = size.clamp(MINSZ, MAXSZ).round();
    const CBox OLD   = t->position();
    if (OLD.size() == size || OLD.w < 1 || OLD.h < 1)
        return;
    auto&          hot   = DC.get()->*robbed(SDragHotspotTag{});
    const Vector2D REL   = (hot / OLD.size()).clamp(Vector2D{0, 0}, Vector2D{1, 1});
    const Vector2D MOUSE = g_pInputManager->getMouseCoordsInternal();
    hot                  = REL * size;
    t->damageEntire();
    t->setPositionGlobal(CBox{(MOUSE - hot).round(), size});
    t->warpPositionSize();
    t->damageEntire();
}

static void dropSizeAnim() {
    if (!g_sizeAnim)
        return;
    g_sizeAnim->resetAllCallbacks();
    g_sizeAnim.reset();
}

static void updateResizeGoal() {
    const auto T = g_s.target.lock();
    if (!resizeOn() || !T || !T->window() || !T->floating())
        return;
    if (!g_s.sized) {
        g_s.floatSize = T->position().size();
        g_s.goalSize  = g_s.floatSize;
        g_s.sized     = true;
        dropSizeAnim();
        // the config node is static in Hyprland, so edits to hyprland.lua apply on the next reload
        Animation::mgr()->createAnimation(g_s.floatSize, g_sizeAnim, Config::animationTree()->getAnimationPropertyConfig("windowsMove"), T->window(), AVARDAMAGE_NONE);
        g_sizeAnim->setUpdateCallback([](auto) {
            const auto t = g_s.target.lock();
            if (g_s.active && g_sizeAnim && t)
                applySize(t, g_sizeAnim->value());
        });
    }
    Vector2D goal = g_s.floatSize;
    if (const auto A = g_s.algo.lock()) {
        const auto s = slotsOf(A);
        if (const int i = indexOf(s, g_ghost); i >= 0 && s[i].box.w > 0 && s[i].box.h > 0)
            goal = tiledSizeFor(A, s[i].box, T->window());
    }
    goal = goal.round();
    if (goal == g_s.goalSize)
        return;
    g_s.goalSize = goal;
    if (g_sizeAnim)
        *g_sizeAnim = goal;
}

static void endSession() {
    removeGhost();
    dropSizeAnim();
    g_s.sized  = false;
    g_s.active = false;
    g_s.inEnd  = false;
    g_s.target.reset();
}

static void onMotion() {
    if (!g_s.active)
        return;
    const auto T = g_s.target.lock();
    if (!T || !T->window()) {
        endSession();
        return;
    }
    // the drop goes to the workspace under the window's middle: the ghost follows it
    SP<CAlgorithm> A = T->space() ? T->space()->algorithm() : nullptr;
    if (!supported(A))
        A = nullptr;

    if (A != g_s.algo.lock()) {
        removeGhost();
        if (A)
            insertGhost(A);
    }
    if (const auto G = g_s.algo.lock())
        reorderToward(G, g_pInputManager->getMouseCoordsInternal());
    updateResizeGoal();
}

// ── hooks ──
typedef void (*origChangeFloating)(CLayoutManager*, SP<ITarget>);
static void hkChangeFloating(CLayoutManager* self, SP<ITarget> target) {
    const auto& DC = g_layoutManager->dragController();

    // drag start of a tiled window: the ghost takes its node before it floats
    if (!g_s.active && g_cfg.enabled && g_cfg.enabled->value() && target && target->window() && !target->floating() && DC && DC->target() == target &&
        DC->mode() == MBIND_MOVE) {
        const auto A = target->space() ? target->space()->algorithm() : nullptr;
        if (supported(A)) {
            if (!g_ghost)
                g_ghost = CGhostTarget::create();
            if (replaceInSlots(A, target, g_ghost)) {
                g_s.active   = true;
                g_s.target   = target;
                g_s.algo     = A;
                g_s.reorders = 0;
            }
        }
        ((origChangeFloating)g_hChangeFloating->m_original)(self, target);
        if (g_s.active && !target->floating()) { // did not float after all: give the slot back
            if (const auto A2 = g_s.algo.lock())
                replaceInSlots(A2, g_ghost, target);
            g_s.algo.reset();
            endSession();
        }
        return;
    }

    // drop: re-tiling goes through movedTarget, which puts it into the ghost's slot
    if (g_s.active && target == g_s.target.lock() && target->floating()) {
        g_s.inEnd = true;
        ((origChangeFloating)g_hChangeFloating->m_original)(self, target);
        g_s.inEnd = false;
        return;
    }

    ((origChangeFloating)g_hChangeFloating->m_original)(self, target);
}

static bool takeGhostSlot(ITiledAlgorithm* self, const SP<ITarget>& target) {
    if (!g_s.active || !g_s.inEnd || target != g_s.target.lock())
        return false;
    const auto A = g_s.algo.lock();
    if (!A || A->tiledAlgo().get() != self)
        return false;
    if (!replaceInSlots(A, g_ghost, target))
        return false;
    g_s.algo.reset(); // ghost is out of the layout now
    g_lastDropped = target->window();
    if (target->window())
        target->window()->presentation().setAnimationsToMove();
    self->recalculate();
    return true;
}

typedef void (*origMoved)(void*, SP<ITarget>, std::optional<Vector2D>);
static void hkMasterMoved(CMasterAlgorithm* self, SP<ITarget> target, std::optional<Vector2D> focal) {
    if (takeGhostSlot(self, target))
        return;
    ((origMoved)g_hMasterMoved->m_original)(self, target, focal);
}
static void hkDwindleMoved(CDwindleAlgorithm* self, SP<ITarget> target, std::optional<Vector2D> focal) {
    if (takeGhostSlot(self, target))
        return;
    ((origMoved)g_hDwindleMoved->m_original)(self, target, focal);
}

static CFunctionHook* hookFn(const std::string& name, const std::string& mustContain, void* dst) {
    for (auto const& f : HyprlandAPI::findFunctionsByName(PHANDLE, name)) {
        if (f.demangled.find("::" + name + "(") == std::string::npos || f.demangled.find(mustContain) == std::string::npos)
            continue;
        auto h = HyprlandAPI::createFunctionHook(PHANDLE, f.address, dst);
        if (!h || !h->hook())
            throw std::runtime_error("livedrag: failed to hook " + name);
        return h;
    }
    throw std::runtime_error("livedrag: symbol not found: " + name + " / " + mustContain);
}

static Hyprutils::Signal::CHyprSignalListener g_motionListener;
static Hyprutils::Signal::CHyprSignalListener g_endedListener;
static SP<IPC::Socket1::SCommand>              g_cmd;

static std::string status() {
// tiled_drag: a tiled window is being dragged, so floating-window scripts (magnet) leave it alone
    const auto& DC        = g_layoutManager->dragController();
    const bool  tiledDrag = DC && DC->target() && (DC->draggingTiled() || g_s.active);
    std::string anim      = "none";
    if (const auto W = g_lastDropped.lock()) {
        const auto& P = W->positionAnimation();
        const auto& Z = W->sizeAnimation();
        anim = std::format("pos {:.0f},{:.0f} -> {:.0f},{:.0f} size {:.0f},{:.0f} -> {:.0f},{:.0f}", P->value().x, P->value().y, P->goal().x, P->goal().y, Z->value().x,
                           Z->value().y, Z->goal().x, Z->goal().y);
    }
    const Vector2D CUR = g_sizeAnim ? g_sizeAnim->value() : g_s.goalSize;
    const auto A = g_s.algo.lock();
    std::string where = !A ? "none" : asMaster(A) ? "master" : asDwindle(A) ? "dwindle" : "?";
    int         slot  = A ? indexOf(slotsOf(A), g_ghost) : -1;
    return std::format("enabled {}\nmaster_mode {}\ndwindle_mode {}\nresize {} size {:.0f},{:.0f} -> {:.0f},{:.0f}\nactive {}\nghost {} slot {}\nreorders {}\nlast {}\ntiled_drag {}\n",
                       g_cfg.enabled->value() ? 1 : 0, g_cfg.masterMode->value(), g_cfg.dwindleMode->value(), resizeOn() ? 1 : 0, CUR.x, CUR.y, g_s.goalSize.x, g_s.goalSize.y, g_s.active ? 1 : 0, where, slot, g_s.reorders, anim, tiledDrag ? 1 : 0);
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    PHANDLE = handle;

    if (std::string{__hyprland_api_get_hash()} != std::string{__hyprland_api_get_client_hash()}) {
        HyprlandAPI::addNotification(PHANDLE, "[livedrag] built for a different Hyprland: rebuild it", CHyprColor{1.0, 0.3, 0.3, 1.0}, 8000);
        throw std::runtime_error("livedrag: version mismatch");
    }

    using namespace Config::Values;
    g_cfg.enabled     = makeShared<CBoolValue>("plugin:livedrag:enabled", "Reflow master/dwindle live while dragging a tiled window", true);
    g_cfg.masterMode  = makeShared<CStringValue>("plugin:livedrag:master_mode", "shift | swap", "shift");
    g_cfg.dwindleMode = makeShared<CStringValue>("plugin:livedrag:dwindle_mode", "shift | swap", "shift");
    g_cfg.resize      = makeShared<CBoolValue>("plugin:livedrag:resize", "Dragged window takes the size of its target slot", true);
    for (const SP<IValue>& v : std::initializer_list<SP<IValue>>{g_cfg.enabled, g_cfg.masterMode, g_cfg.dwindleMode, g_cfg.resize})
        HyprlandAPI::addConfigValueV2(PHANDLE, v);

    g_hChangeFloating = hookFn("changeFloatingMode", "CLayoutManager::changeFloatingMode", (void*)hkChangeFloating);
    g_hMasterMoved    = hookFn("movedTarget", "CMasterAlgorithm::movedTarget", (void*)hkMasterMoved);
    g_hDwindleMoved   = hookFn("movedTarget", "CDwindleAlgorithm::movedTarget", (void*)hkDwindleMoved);

    g_motionListener = g_layoutManager->dragController()->m_events.motion.listen([] { onMotion(); });
    g_endedListener  = g_layoutManager->dragController()->m_events.ended.listen([] {
        if (g_s.active)
            endSession();
    });

    g_cmd = HyprlandAPI::registerHyprCtlCommand(PHANDLE, IPC::Socket1::SCommand{
                                                             .name    = "livedrag",
                                                             .match   = IPC::Socket1::COMMAND_MATCH_PREFIX,
                                                             .handler = [](const IPC::Socket1::SRequest&) { return IPC::Socket1::SResponse{status()}; },
                                                         });

    HyprlandAPI::reloadConfig();
    return {"livedrag", "Live master/dwindle reflow while dragging tiled windows", "near", "1.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    if (g_s.active)
        endSession();
    g_motionListener.reset();
    g_endedListener.reset();
    dropSizeAnim();
    if (g_cmd)
        HyprlandAPI::unregisterHyprCtlCommand(PHANDLE, g_cmd);
    g_cmd.reset();
    g_ghost.reset();
}
