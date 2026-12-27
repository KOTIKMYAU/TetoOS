#pragma once


// Included by canvaszoom after the shared coordinate and workspace helpers.
namespace CanvasWindowBar {
constexpr int HEIGHT = 34;
// Offsets from the right edge, shared between drawing and hit testing.
constexpr std::array<int, 3> CENTERS{22, 60, 98};
constexpr std::array<uint32_t, 3> COLORS{0xff873c50, 0xff514058, 0xff514058};

static WP<Layout::ITarget> barDrag;
static wl_event_source* rollTimer = nullptr;

static bool hasBar(const PHLWINDOW& window) {
    return validMapped(window) && !window->isHidden() && window->isFloating() && window->m_workspace
        && window->m_workspace->type() != Workspace::eWorkspaceType::SPECIAL
        && !(window->m_state & Desktop::View::WINDOW_STATE_PINNED)
        && !window->backend().traits().suggestsNoBorder
        && window->m_ruleApplicator->decorate().valueOrDefault()
        && !Fullscreen::controller()->isFullscreen(window)
        && !workspaceTiled(window->m_workspace);
}

static void release(const IPointer::SButtonEvent& event) {
    if (event.button != BTN_LEFT || event.state != WL_POINTER_BUTTON_STATE_RELEASED)
        return;
    if (const auto target = barDrag.lock(); target && g_layoutManager->dragController()->target() == target)
        g_layoutManager->endDragTarget();
    barDrag.reset();
}

class Decoration final : public IHyprWindowDecoration {
  public:
    explicit Decoration(const PHLWINDOW& window) : IHyprWindowDecoration(window) {}

    SDecorationPositioningInfo getPositioningInfo() override {
        m_visible = hasBar(owningWindow());
        return {
            .policy = DECORATION_POSITION_STICKY,
            .edges = DECORATION_EDGE_TOP,
            .priority = 9980,
            .desiredExtents = {{0, m_visible ? HEIGHT : 0}, {}},
            .reserved = true,
        };
    }

    void onPositioningReply(const SDecorationPositioningReply& reply) override {
        m_geometry = reply.assignedGeometry;
    }

    void updateWindow(PHLWINDOW) override {
        if (auto window = owningWindow(); window && !window->isFloating())
            m_beforeExpand.reset();
        if (!hasBar(owningWindow())) { m_folded = false; m_rolling = false; }
        if (m_visible != hasBar(owningWindow())) {
            damageEntire();
            g_pDecorationPositioner->repositionDeco(this);
            damageEntire();
        }
    }

    void damageEntire() override {
        if (const auto window = owningWindow(); validMapped(window) && !m_geometry.empty())
            g_pHyprRenderer->damageBox(barBox(window, window->presentation().renderPresentation()));
    }

    eDecorationType getDecorationType() override { return DECORATION_CUSTOM; }
    eDecorationLayer getDecorationLayer() override { return DECORATION_LAYER_OVER; }
    uint64_t getDecorationFlags() override { return DECORATION_ALLOWS_MOUSE_INPUT | DECORATION_PART_OF_MAIN_WINDOW; }
    std::string getDisplayName() override { return "canvas-window-controls"; }

    void draw(Render::CRenderContext& ctx, PHLMONITOR monitor, const float& alpha,
              const Render::SWindowRenderPresentation& presentation) override {
        const auto window = owningWindow();
        if (!m_visible || !hasBar(window) || m_geometry.empty())
            return;

        const auto bar = barBox(window, presentation);
        auto rect = [&](CBox box, uint32_t color, int radius = 0) {
            box.translate(-monitor->m_position).scale(monitor->m_scale).round();
            if (box.empty())
                return;
            CHyprColor fill{static_cast<uint64_t>(color)};
            fill.a *= alpha;
            g_pHyprRenderer->addPassElement(ctx, makeUnique<CRectPassElement>(CRectPassElement::SRectData{
                .box = box, .color = fill, .round = static_cast<int>(std::round(radius * monitor->m_scale)),
            }));
        };

        if (m_rolling) {
            const double t = progress();
            const double foldedAmount = t*t*(3-2*t);
            const double height = window->getWindowMainSurfaceBox().h;
            const double remaining = height*(1-foldedAmount);
            const double bottom = bar.y+bar.h+remaining;
            const double roll = std::min(remaining, 36*std::sin(3.14159265*foldedAmount));
            const auto wl = window->wlSurface();
            const auto surf = wl ? wl->resource() : nullptr;
            if (surf && surf->m_current.texture && remaining > 0.5) {
                CBox box{bar.x,bar.y+bar.h,bar.w,height};
                auto clip = box;
                clip.h = remaining;
                box.translate(-monitor->m_position).scale(monitor->m_scale).round();
                clip.translate(-monitor->m_position).scale(monitor->m_scale).round();
                // An empty clip means unrestricted drawing in Hyprland.
                if (!clip.empty() && !box.empty())
                    g_pHyprRenderer->addPassElement(ctx, makeUnique<CTexPassElement>(CTexPassElement::SRenderData{
                        .tex=surf->m_current.texture, .box=box, .a=alpha, .clipBox=clip
                    }));
            }
            if (roll > 1 && surf && surf->m_current.texture) {
                const double y = bottom-roll;
                const double shadow = std::min(remaining-roll, roll*.38);
                for (int i=0;i<6;++i)
                    rect({bar.x,y-shadow*(i+1)/6,bar.w,shadow/6}, ((65u-10u*i)<<24)|0x21142c);
                // Shade the live window texture so the curl follows the content beneath it.
                const int n = std::min(32, int(std::ceil(roll)));
                for (int i=0;i<n;++i) {
                    const double v=(i+.5)/n;
                    const double light=std::sqrt(4*v*(1-v))*(1.17-.52*v);
                    const double shade=std::clamp(light,0.0,1.0);
                    const unsigned opacity=std::lround(120*(1-shade)+56*shade);
                    const unsigned c=std::lround(255*56*shade/opacity);
                    const double lip=roll*.075*std::sqrt(4*v*(1-v));
                    rect({bar.x-lip,y+roll*i/n,bar.w+2*lip,roll/n},
                         (opacity<<24)|(c<<16)|(c<<8)|c);
                }
            }
        }

        rect(bar, window == Desktop::focusState()->window() ? 0xff34263b : 0xff241c2a, 3);
        rect({bar.x + 2, bar.y + bar.h - 2, std::max(0.0, bar.w - 4), 1}, 0xff624761);
        const double centerY = bar.y + bar.h / 2;
        if (m_folded) {
            for (int j=-1;j<=1;++j)
                rect({bar.x+bar.w/2-13,centerY+j*4-1,26,2},0xffd5bddc,1);
            return;
        }
        for (size_t i = 0; i < CENTERS.size(); ++i) {
            if (!fitsButton(bar, i))
                break;
            const double x = bar.x + bar.w - CENTERS[i], y = centerY;
            const uint32_t ink = 0xfff9efff;
            rect({x-17,y-13,34,26}, COLORS[i], 7);
            if (i == 0) {
                for (int j=-5; j<=5; ++j) {
                    rect({x+j-1,y+j-1,2,2}, ink);
                    if (j) rect({x-j-1,y+j-1,2,2}, ink);
                }
            } else if (i == 1) {
                if (m_beforeExpand) {
                    rect({x-4,y-7,12,11},ink,2);
                    rect({x-2,y-5,8,7},COLORS[i],1);
                }
                double dx = m_beforeExpand ? -2 : 0;
                rect({x-7+dx,y-5-dx,14,11},ink,2);
                rect({x-5+dx,y-3-dx,10,7},COLORS[i],1);
            } else {
                rect({x-7,y+3,14,2},ink,1);

            }
        }
    }

    bool onInputOnDeco(eInputType type, const Vector2D& point, std::any data) override {
        const auto window = owningWindow();
        const auto event = std::any_cast<IPointer::SButtonEvent>(&data);
        if (type != INPUT_TYPE_BUTTON || !event || event->button != BTN_LEFT || !hasBar(window))
            return false;

        const auto bar = barBox(window, window->presentation().renderPresentation());
        const auto monitor = monitorAt(rawCursor());
        if (!bar.containsPoint(point) || !monitor)
            return false;
        if (event->state != WL_POINTER_BUTTON_STATE_PRESSED)
            return true;

        if (m_folded) {
            // Restore first, even on the close area, to avoid losing work.
            fold(false);
            return true;
        }
        for (size_t i = 0; i < CENTERS.size() && fitsButton(bar, i); ++i) {
            if (std::abs(point.x - (bar.x + bar.w - CENTERS[i])) > 17 || std::abs(point.y-bar.y-bar.h/2) > 13)
                continue;
            if (i == 0) {
                if (window->m_closeableSince <= Time::steadyNow())
                    window->sendClose();
            } else if (i == 1) {
                expand(window, monitor);
            } else {
                fold(true);
            }
            return true;
        }

        Desktop::focusState()->fullWindowFocus(window, Desktop::FOCUS_REASON_CLICK_DOWN);
        Desktop::windowState()->raise(window);
        if (const auto target = window->layoutTarget(); target && !g_layoutManager->dragController()->target()) {
            g_layoutManager->beginDragTarget(target, MBIND_MOVE);
            barDrag = target;
        }
        return true;
    }

    bool folded() const { return m_folded && m_visible && !m_geometry.empty(); }
    bool hit(const PHLWINDOW& w, const Vector2D& p) const {
        return barBox(w,w->presentation().renderPresentation()).containsPoint(p);
    }
    bool rolling() const { return m_rolling; }
    double progress() const {
        const double step = std::chrono::duration<double>(Time::steadyNow()-m_start).count()/.33;
        return std::clamp(m_from+(m_folded ? step : -step),0.,1.);
    }
    bool advance() {
        if (!m_rolling) return false;
        const double t=progress();
        if (m_folded ? t>=1 : t<=0) m_rolling=false;
        return m_rolling;
    }
    void fold(bool state) {
        const auto w=owningWindow();
        if (!validMapped(w)) return;
        g_pHyprRenderer->damageWindow(w,true);
        m_from=m_rolling ? progress() : (m_folded ? 1. : 0.);
        m_start=Time::steadyNow();
        m_folded=state;
        m_rolling=rollTimer && wl_event_source_timer_update(rollTimer, 1)==0;
        if (!state) {
            Desktop::focusState()->fullWindowFocus(w,Desktop::FOCUS_REASON_CLICK_DOWN);
            Desktop::windowState()->raise(w);
        } else if (Desktop::focusState()->window()==w) {
            Desktop::focusState()->fullWindowFocus(nullptr,Desktop::FOCUS_REASON_DESKTOP_STATE_CHANGE);
        }
        g_pHyprRenderer->damageWindow(w,true);
        damageEntire();
    }

  private:
    Time::steady_tp m_start{};
    double m_from=0;
    bool m_rolling=false;
    bool m_folded = false;
    bool m_visible = false;
    CBox m_geometry;
    std::optional<CBox> m_beforeExpand;

    static bool fitsButton(const CBox& box, size_t index) {
        return CENTERS[index] + 17 < box.w;
    }

    CBox barBox(const PHLWINDOW& window, const Render::SWindowRenderPresentation& presentation) const {
        return m_geometry.copy().translate(
            g_pDecorationPositioner->getEdgeDefinedPoint(DECORATION_EDGE_TOP, window)
            + presentation.workspaceOffset + presentation.floatingOffset);
    }

    void expand(const PHLWINDOW& window, const PHLMONITOR& monitor) {
        const auto target = window->layoutTarget();
        if (!target || !target->space())
            return;
        Desktop::focusState()->fullWindowFocus(window, Desktop::FOCUS_REASON_CLICK_DOWN);
        Desktop::windowState()->raise(window);
        if (m_beforeExpand) {
            g_layoutManager->setTargetGeom(*m_beforeExpand, target);
            m_beforeExpand.reset();
            return;
        }
        auto area = target->space()->workArea(true);
        area.expand(-10);
        if (const auto zoom = activeFor(monitor); zoom && windowZoomable(window, monitor)) {
            const auto corner = toWorld(monitor, *zoom, area.pos());
            area = {corner, area.size() / zoom->z};
        }
        area.y += HEIGHT;
        area.h -= HEIGHT;
        if (area.w < 1 || area.h < 1)
            return;
        m_beforeExpand = target->position();
        g_layoutManager->setTargetGeom(area, target);
    }
};

static Decoration* foldedBar(const PHLWINDOW& w, bool rendering=false) {
    if (!w || !w->isFloating() || !validMapped(w)) return nullptr;
    for (const auto& d : w->presentation().decorations()) {
        auto* bar = dynamic_cast<Decoration*>(d.get());
        if (bar && (bar->folded() || (rendering && bar->rolling())) && hasBar(w)) return bar;
    }
    return nullptr;
}

static int rollFrame(void*) {
    bool active=false;
    for (const auto& w : Desktop::windowState()->windows()) {
        auto* bar=foldedBar(w,true);
        if (!bar || !bar->rolling()) continue;
        active |= bar->advance();
        g_pHyprRenderer->damageWindow(w,true);
    }
    if (active && rollTimer) wl_event_source_timer_update(rollTimer, 8);
    return 0;
}

static void add(const PHLWINDOW& window) {
    if (!validMapped(window))
        return;
    if (std::ranges::any_of(window->presentation().decorations(), [](const auto& decoration) {
        return decoration->getDisplayName() == "canvas-window-controls";
    }))
        return;
    HyprlandAPI::addWindowDecoration(PHANDLE, window, makeShared<Decoration>(window));
}

static void refresh() {
    for (const auto& window : Desktop::windowState()->windows()) {
        if (validMapped(window))
            window->presentation().updateDecorations();
    }
}

}
