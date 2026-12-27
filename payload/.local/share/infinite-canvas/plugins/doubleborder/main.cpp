// doubleborder: second window border outside Hyprland's own, drawn with its border pass (gradients, fade, rounding)

#define WLR_USE_UNSTABLE

#include <algorithm>
#include <cmath>
#include <format>
#include <vector>

#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/config/values/types/BoolValue.hpp>
#include <hyprland/src/config/values/types/ColorValue.hpp>
#include <hyprland/src/config/values/types/GradientValue.hpp>
#include <hyprland/src/config/values/types/IntValue.hpp>
#include <hyprland/src/desktop/state/FocusState.hpp>
#include <hyprland/src/desktop/state/WindowState.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/event/EventBus.hpp>
#include <hyprland/src/managers/fullscreen/FullscreenController.hpp>
#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/render/WindowRenderPresentation.hpp>
#include <hyprland/src/render/decorations/AnimatedDecorationGradient.hpp>
#include <hyprland/src/render/decorations/DecorationPositioner.hpp>
#include <hyprland/src/render/decorations/IHyprWindowDecoration.hpp>
#include <hyprland/src/render/OpenGL.hpp>
#include <hyprland/src/render/pass/PassElement.hpp>
#include <hyprland/src/state/MonitorState.hpp>

static HANDLE PHANDLE = nullptr;
static const char* DECO_NAME = "DoubleBorder";

struct SVars {
    SP<Config::Values::CBoolValue>     enabled;
    SP<Config::Values::CIntValue>      size;
    SP<Config::Values::CIntValue>      gap;
    SP<Config::Values::CGradientValue> active;
    SP<Config::Values::CGradientValue> inactive;
    SP<Config::Values::CColorValue>    gapColor;
    SP<Config::Values::CBoolValue>     partOfWindow;
    SP<Config::Values::CBoolValue>     activeOnly;
};
static SVars g_vars;

class CDoubleBorder;
static std::vector<WP<CDoubleBorder>> g_decos;

// Drawn at render time, when the final render transform (zoom) and Hyprland's pixel rounding are known
class CDoubleBorderPass : public IPassElement {
  public:
    struct SData {
        CBox                                       winBox; // window box, monitor px, before render modifs
        int                                        size = 0, gap = 0, mainBs = 0;
        double                                     scale = 1, rounding = 0, power = 2;
        float                                      a = 1.F;
        CAnimatedDecorationGradient::SRenderState  grad;
        CHyprColor                                 gapColor;
        bool                                       drawGap = false;
    };

    CDoubleBorderPass(const SData& d) : m_d(d) {}

    virtual std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override {
        const double Z  = ctx.m_data.renderModif.combinedScale();
        // exactly how CHyprOpenGLImpl::renderBorder turns a border size into pixels
        auto         px = [&](int v) -> int { return v < 1 ? 0 : (int)std::round(std::round(v * m_d.scale) * Z); };
        const int    TM = px(m_d.mainBs), TG = px(m_d.gap), TO = px(m_d.size);
        if (TO < 1)
            return {};

        // Square windows → square rings. Rounded → concentric with the main border's outer curve.
        const bool   ROUNDED = m_d.rounding > 0;
        const double K       = (M_SQRT2 - 1) * std::max(2.0 - m_d.power, 0.0); // squircle correction per px
        // canvaszoom scales window/border radii with the render transform, so the ring follows
        const double MAINOUT = (m_d.mainBs > 0 ? (m_d.rounding + m_d.mainBs - m_d.mainBs * K) * m_d.scale : m_d.rounding * m_d.scale) * Z;
        const double GAPOUT  = MAINOUT + TG * (1 - K);
        const double RINGOUT = GAPOUT + TO * (1 - K);

// Where the main border really ends in output px (mirrors the rasterizer and CRegion truncation)
        auto&      RM    = ctx.m_data.renderModif;
        CBox       inner = m_d.winBox;
        RM.applyToBox(inner);
        const CBox MO = inner.copy().expand(TM);
        auto       lo = [](double x) { return std::max(std::ceil(x - 0.5), std::trunc(x)); };
        auto       hi = [](double x, double w) { return std::min(std::ceil(x + w - 0.5), std::trunc(x) + std::trunc(w)); };
        const double PL = lo(MO.x), PT = lo(MO.y), PR = hi(MO.x, MO.w), PB = hi(MO.y, MO.h);
        if (PR - PL < 1 || PB - PT < 1)
            return {};

// renderBorder re-applies the render transform: invert it so the hole lands on whole px (epsilons keep the side)
        CBox unit{0, 0, 1, 1};
        RM.applyToBox(unit);
        const double A = unit.w > 0 ? unit.w : 1.0;

        auto ring = [&](int offsetPx, int sizeLogical, double inR, double outR, const Config::CGradientValueData& g1, const Config::CGradientValueData* g2, float lerp) {
            const CBox hole{PL - offsetPx, PT - offsetPx, PR - PL + 2.0 * offsetPx, PB - PT + 2.0 * offsetPx};
            const CBox b{(hole.x + 0.001 - unit.x) / A, (hole.y + 0.001 - unit.y) / A, (hole.w + 0.002) / A, (hole.h + 0.002) / A};
            if (b.width <= 0 || b.height <= 0)
                return;
            Render::GL::CHyprOpenGLImpl::SBorderRenderData rd{.round         = ROUNDED ? (int)std::round(inR) : 0,
                                                              .roundingPower = (float)m_d.power,
                                                              .borderSize    = sizeLogical,
                                                              .a             = m_d.a,
                                                              .outerRound    = ROUNDED ? (int)std::round(outR) : 0};
            if (g2)
                Render::GL::g_pHyprOpenGL->renderBorder(ctx, b, g1, *g2, lerp, rd);
            else
                Render::GL::g_pHyprOpenGL->renderBorder(ctx, b, g1, rd);
        };

        if (m_d.drawGap && TG > 0)
            ring(0, m_d.gap, MAINOUT, GAPOUT, Config::CGradientValueData{m_d.gapColor}, nullptr, 0.F);

        if (m_d.grad.transitioning)
            ring(TG, m_d.size, GAPOUT, RINGOUT, m_d.grad.previous, &m_d.grad.current, m_d.grad.progress);
        else
            ring(TG, m_d.size, GAPOUT, RINGOUT, m_d.grad.current, nullptr, 0.F);
        return {};
    }

    virtual bool needsLiveBlur(Render::CRenderContext&) override {
        return false;
    }
    virtual bool needsPrecomputeBlur(Render::CRenderContext&) override {
        return false;
    }
    virtual const char* passName() override {
        return "CDoubleBorderPass";
    }
    virtual ePassElementType type() override {
        return EK_CUSTOM;
    }

  private:
    SData m_d;
};

class CDoubleBorder : public IHyprWindowDecoration {
  public:
    CDoubleBorder(PHLWINDOW w) : IHyprWindowDecoration(w), m_window(w), m_gradient(Config::CGradientValueData{CHyprColor(sc<uint64_t>(0))}) {}

    virtual ~CDoubleBorder() {
        damageEntire();
    }

    // Total thickness this deco reserves (border + gap), 0 = hidden
    int thickness() {
        const auto W = m_window.lock();
        if (!W || !g_vars.enabled->value())
            return 0;
        if (W->backend().traits().suggestsNoBorder || !W->m_ruleApplicator->decorate().valueOrDefault())
            return 0;
        if (W->m_workspace && Fullscreen::controller()->getFullscreenModes(W).internal == Fullscreen::FSMODE_FULLSCREEN)
            return 0;
        const int S = std::max<Config::INTEGER>(0, g_vars.size->value());
        if (S == 0)
            return 0;
        return S + std::max<Config::INTEGER>(0, g_vars.gap->value());
    }

    virtual SDecorationPositioningInfo getPositioningInfo() override {
        const double T = thickness();
        m_extents      = {{T, T}, {T, T}};

        SDecorationPositioningInfo info;
        info.priority       = 9990; // just outside the main border (10000)
        info.policy         = DECORATION_POSITION_STICKY;
        info.desiredExtents = m_extents;
        info.reserved       = true;
        info.edges          = DECORATION_EDGE_BOTTOM | DECORATION_EDGE_LEFT | DECORATION_EDGE_RIGHT | DECORATION_EDGE_TOP;
        m_lastThickness     = T;
        return info;
    }

    virtual void onPositioningReply(const SDecorationPositioningReply& reply) override {
        m_assigned = reply.assignedGeometry;
    }

    CBox assignedBoxGlobal(const Render::SWindowRenderPresentation& pres) {
        CBox box = m_assigned;
        box.translate(g_pDecorationPositioner->getEdgeDefinedPoint(DECORATION_EDGE_BOTTOM | DECORATION_EDGE_LEFT | DECORATION_EDGE_RIGHT | DECORATION_EDGE_TOP, m_window));
        return box.translate(pres.workspaceOffset);
    }

    virtual void draw(Render::CRenderContext& ctx, PHLMONITOR mon, float const& a, const Render::SWindowRenderPresentation& pres) override {
        const int T = thickness();
        if (T <= 0 || T != m_lastThickness)
            return; // waiting for the positioner to hand us the new geometry
        if (m_assigned.width < 2 * T + 1 || m_assigned.height < 2 * T + 1)
            return;

        const auto W = m_window.lock();
        const CBox OUTER = assignedBoxGlobal(pres).translate(-mon->m_position + pres.floatingOffset);
        // distance from the window edge to our outer edge; whatever sits inside us is the main border
        const int  OUTERDIST = std::lround(-m_assigned.x);

        CDoubleBorderPass::SData d;
        d.size     = std::max<Config::INTEGER>(0, g_vars.size->value());
        d.gap      = T - d.size;
        d.mainBs   = std::max(0, OUTERDIST - T);
        // same box Hyprland's border decoration hands its pass element (window box, monitor px)
        d.winBox   = OUTER.copy().expand(-OUTERDIST).scale(mon->m_scale).round();
        d.scale    = mon->m_scale;
        d.rounding = W->presentation().rounding();
        d.power    = W->presentation().roundingPower();
        d.a        = a;
        d.grad     = m_gradient.renderState();
        d.gapColor = CHyprColor(sc<uint64_t>(g_vars.gapColor->value()));
        d.drawGap  = d.gap > 0 && d.gapColor.a > 0 && !(g_vars.activeOnly->value() && W != Desktop::focusState()->window());
        if (d.winBox.width < 1 || d.winBox.height < 1)
            return;
        g_pHyprRenderer->addPassElement(ctx, makeUnique<CDoubleBorderPass>(d));
    }

    virtual eDecorationType getDecorationType() override {
        return DECORATION_CUSTOM;
    }

    virtual void updateWindow(PHLWINDOW) override {
        if (thickness() != m_lastThickness)
            g_pDecorationPositioner->repositionDeco(this);
    }

    // Damage only the ring (4 edge boxes), through damageBox so other plugins' damage hooks see it
    virtual void damageEntire() override {
        const auto W = m_window.lock();
        if (!validMapped(W) || m_lastThickness <= 0)
            return;
        const CBox B = assignedBoxGlobal(W->presentation().renderPresentation()).translate(W->presentation().floatingOffset()).expand(2);
        if (B.w <= 0 || B.h <= 0)
            return;
        const double R = W->presentation().rounding() + m_lastThickness + 4 - m_assigned.x;
        const double E = std::min({std::max(R, (double)m_lastThickness + 4), B.w / 2, B.h / 2});
        CBox         top{B.x, B.y, B.w, E}, bot{B.x, B.y + B.h - E, B.w, E}, lft{B.x, B.y, E, B.h}, rgt{B.x + B.w - E, B.y, E, B.h};
        for (auto& b : {top, bot, lft, rgt})
            g_pHyprRenderer->damageBox(b);
    }

    virtual eDecorationLayer getDecorationLayer() override {
        return DECORATION_LAYER_OVER;
    }

    virtual uint64_t getDecorationFlags() override {
        return g_vars.partOfWindow->value() && thickness() > 0 ? DECORATION_PART_OF_MAIN_WINDOW : 0;
    }

    virtual std::string getDisplayName() override {
        return DECO_NAME;
    }

    virtual void initializeAnimations() override {
        m_gradient.initializeAnimations(m_window.lock(), self(), "border", "borderangle");
    }

    virtual void updateState() override {
        const auto W = m_window.lock();
        if (!W)
            return;
        const bool FOCUSED = W == Desktop::focusState()->window();
        // active_only keeps the space reserved (no layout jump) and fades the ring out instead
        static const Config::CGradientValueData CLEAR{CHyprColor(sc<uint64_t>(0))};
        m_gradient.setTarget(FOCUSED ? g_vars.active->value() : (g_vars.activeOnly->value() ? CLEAR : g_vars.inactive->value()));
    }

    virtual void onWindowMap() override {
        m_gradient.onWindowMap();
    }

    virtual void onWindowFocus() override {
        m_gradient.onWindowFocus();
    }

    void refresh() { // config reload
        updateState();
        g_pDecorationPositioner->repositionDeco(this);
        damageEntire();
    }

  private:
    PHLWINDOWREF                m_window;
    CAnimatedDecorationGradient m_gradient;
    SBoxExtents                 m_extents;
    CBox                        m_assigned;
    int                         m_lastThickness = -1;
};

static void decorate(PHLWINDOW w) {
    if (!w || !validMapped(w))
        return;
    if (std::ranges::any_of(w->presentation().decorations(), [](const auto& d) { return d->getDisplayName() == DECO_NAME; }))
        return;
    auto deco = makeShared<CDoubleBorder>(w);
    g_decos.emplace_back(deco);
    HyprlandAPI::addWindowDecoration(PHANDLE, w, std::move(deco));
}

static void forEachDeco(const std::function<void(CDoubleBorder*)>& fn) {
    std::erase_if(g_decos, [](const auto& d) { return !d; });
    for (auto& d : g_decos)
        fn(d.get());
}

static Hyprutils::Signal::CHyprSignalListener g_openListener, g_reloadListener;
static SP<IPC::Socket1::SCommand> g_ctlCmd;

static std::string ctlStatus() {
    size_t n = 0;
    forEachDeco([&](CDoubleBorder*) { ++n; });
    return std::format("enabled {}\nborder_size {}\ngap {}\ncol.gap {:08x}\npart_of_window {}\nactive_only {}\nwindows {}\n", g_vars.enabled->value(), g_vars.size->value(),
                       g_vars.gap->value(), sc<uint64_t>(g_vars.gapColor->value()), g_vars.partOfWindow->value(), g_vars.activeOnly->value(), n);
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    PHANDLE = handle;

    if (std::string{__hyprland_api_get_hash()} != std::string{__hyprland_api_get_client_hash()}) {
        HyprlandAPI::addNotification(PHANDLE, "[doubleborder] built for a different Hyprland: rebuild it", CHyprColor{1.0, 0.3, 0.3, 1.0}, 8000);
        throw std::runtime_error("doubleborder: version mismatch");
    }

    using namespace Config::Values;
    g_vars.enabled      = makeShared<CBoolValue>("plugin:doubleborder:enabled", "Draw the second border", true);
    g_vars.size         = makeShared<CIntValue>("plugin:doubleborder:border_size", "Second border width (px)", 2, SIntValueOptions{.min = 0, .max = 100});
    g_vars.gap          = makeShared<CIntValue>("plugin:doubleborder:gap", "Space between the main border and the second one (px)", 0, SIntValueOptions{.min = 0, .max = 100});
    g_vars.active       = makeShared<CGradientValue>("plugin:doubleborder:col.active_border", "Second border, focused window", CHyprColor(sc<uint64_t>(0xffffffffULL)));
    g_vars.inactive     = makeShared<CGradientValue>("plugin:doubleborder:col.inactive_border", "Second border, other windows", CHyprColor(sc<uint64_t>(0x66000000ULL)));
    g_vars.gapColor     = makeShared<CColorValue>("plugin:doubleborder:col.gap", "Fill between the two borders (transparent = see-through)", 0x00000000);
    g_vars.partOfWindow = makeShared<CBoolValue>("plugin:doubleborder:part_of_window", "Shadow/blur wrap the second border too", true);
    g_vars.activeOnly   = makeShared<CBoolValue>("plugin:doubleborder:active_only", "Only the focused window shows the second border (space stays reserved, it fades)", false);

    for (const SP<IValue>& v : std::initializer_list<SP<IValue>>{g_vars.enabled, g_vars.size, g_vars.gap, g_vars.active, g_vars.inactive, g_vars.gapColor,
                                                                   g_vars.partOfWindow, g_vars.activeOnly})
        HyprlandAPI::addConfigValueV2(PHANDLE, v);

    g_openListener   = Event::bus()->m_events.window.open.listen([](PHLWINDOW w) { decorate(w); });
    g_reloadListener = Event::bus()->m_events.config.reloaded.listen([] { forEachDeco([](CDoubleBorder* d) { d->refresh(); }); });

    g_ctlCmd = HyprlandAPI::registerHyprCtlCommand(PHANDLE,
                                                   IPC::Socket1::SCommand{
                                                       .name    = "doubleborder",
                                                       .match   = IPC::Socket1::COMMAND_MATCH_PREFIX,
                                                       .handler = [](const IPC::Socket1::SRequest& req) {
// `hyprctl doubleborder refresh`: re-read the config now (hl.config via hyprctl eval skips config.reloaded)
                                                           if (req.command.find("refresh") != std::string::npos)
                                                               forEachDeco([](CDoubleBorder* d) { d->refresh(); });
                                                           return IPC::Socket1::SResponse{ctlStatus()};
                                                       },
                                                   });

    HyprlandAPI::reloadConfig();

    for (auto& w : Desktop::windowState()->windows())
        if (!w->isHidden() && validMapped(w))
            decorate(w);

    return {"doubleborder", "A second, configurable window border around the main one", "near", "1.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    g_openListener.reset();
    g_reloadListener.reset();
    if (g_ctlCmd)
        HyprlandAPI::unregisterHyprCtlCommand(PHANDLE, g_ctlCmd);
    g_ctlCmd.reset();
    g_pHyprRenderer->context().m_pass.removeAllOfType("CDoubleBorderPass");
    g_decos.clear(); // Hyprland removes the decorations it registered for us
}
