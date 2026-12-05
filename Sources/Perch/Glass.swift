import SwiftUI

// Liquid Glass on macOS 26 and later, the earlier look on macOS 15.
//
// Perch still supports macOS 15, where none of the glass APIs exist, so every use goes
// through these helpers rather than an `if #available` at each call site. Glass is for
// the control layer only — bars, buttons, fields, rails. Content (the stream, payloads, the
// topic tree's rows, the chart) stays on a plain background so dense data stays legible.

extension View {
    /// A bar pinned to the top or bottom edge of a scrolling pane.
    ///
    /// On macOS 26 and later it is a `safeAreaBar`: the pane's content scrolls underneath
    /// it behind the system's scroll edge effect, with no band of its own. Earlier it keeps
    /// whatever layout the bar had before glass, which `fallback` names.
    @ViewBuilder
    func glassBar<Bar: View>(
        edge: VerticalEdge,
        fallback: BarFallback = .inset,
        @ViewBuilder content: () -> Bar
    ) -> some View {
        if #available(macOS 26, *) {
            safeAreaBar(edge: edge, spacing: 0) { content() }
        } else {
            switch fallback {
            case .inset:
                safeAreaInset(edge: edge, spacing: 0) { content().background(.bar) }
            case let .stacked(divider, material):
                VStack(spacing: 0) {
                    if edge == .bottom { self }
                    if edge == .bottom && divider { Divider() }
                    content().background(material ? AnyShapeStyle(.bar) : AnyShapeStyle(.clear))
                    if edge == .top && divider { Divider() }
                    if edge == .top { self }
                }
            }
        }
    }

    /// The one primary action in a pane: prominent glass on macOS 26 and later,
    /// `.borderedProminent` before.
    @ViewBuilder
    func glassProminentControl() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    /// A text field's chrome: a glass capsule on macOS 26 and later, the quiet rounded
    /// fill Perch used before.
    @ViewBuilder
    func glassField() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: Capsule())
        } else {
            background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    /// A collapsed pane's rail, built around its glyph: a full-height strip of the given
    /// width, all of it hit target. On macOS 26 and later the strip is clear and the glyph
    /// sits on a small glass disc, a control floating at the pane's edge. Earlier the strip
    /// is bare here; `glassRailFill()` on the button gives it its grey fill.
    @ViewBuilder
    func glassRail(width: CGFloat) -> some View {
        if #available(macOS 26, *) {
            frame(width: 22, height: 22)
                .glassEffect(.regular.interactive(), in: Circle())
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        } else {
            frame(width: width)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
    }

    /// The quiet grey fill a collapsed rail had before macOS 26, applied to the button
    /// rather than its label so pressing it dims only the glyph. Nothing on macOS 26 and
    /// later, where the glyph's glass disc is the rail's only chrome.
    @ViewBuilder
    func glassRailFill() -> some View {
        if #available(macOS 26, *) {
            self
        } else {
            background(.quaternary.opacity(0.4))
        }
    }
}

/// How a `glassBar` sits before macOS 26, where there is no scroll edge effect.
enum BarFallback {
    /// Inset over the pane on the `.bar` material; a scrolling pane runs under it.
    case inset
    /// Stacked beside the pane, which stops at the bar, with an optional hairline between
    /// them and the `.bar` material behind the bar unless `material` is false.
    case stacked(divider: Bool = false, material: Bool = true)
}
