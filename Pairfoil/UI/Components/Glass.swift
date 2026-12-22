//
//  Glass.swift
//  Pairfoil
//
//  Pairfoil's surface language: Liquid Glass on macOS 26, the system's
//  translucent materials on macOS 15, same shapes and spacing on both.
//  Glass is for things that float over content: the popover's panels, the
//  call card, buttons. Content in the main window sits on plain cards.
//

import SwiftUI
import AppKit

extension View {
    /// A floating panel: Liquid Glass, or a thick material with a hairline edge.
    @ViewBuilder
    func glassPanel(radius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: radius, style: .continuous))
        } else {
            self
                .background(.regularMaterial, in: .rect(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        }
    }

    /// A card in the content layer. Liquid Glass belongs to controls and
    /// navigation, so content gets a quiet fill instead, like a grouped form.
    func contentCard(radius: CGFloat = Metrics.Radius.card) -> some View {
        background(Color(nsColor: .quaternarySystemFill), in: .rect(cornerRadius: radius, style: .continuous))
    }

    /// Put on the scroll view itself: no edge effect at the top, for a list
    /// whose rows should simply pass under a floating control.
    @ViewBuilder
    func noTopScrollEdge() -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }

    /// A text field's capsule: glass on macOS 26, a soft fill before.
    /// `interactive` makes the glass respond to the pointer, for a capsule
    /// that is a button.
    @ViewBuilder
    func glassCapsule(interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
        } else {
            self
                .background(.quaternary.opacity(0.7), in: .capsule)
        }
    }

    /// A round control's glass, at exactly the view's size.
    @ViewBuilder
    func glassCircle() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: .circle)
        } else {
            self.background(.regularMaterial, in: .circle)
        }
    }

    /// A small text button: glass on macOS 26, bordered before.
    @ViewBuilder
    func glassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

/// A round glass button with a symbol, and optionally a caption under it.
struct GlassCircleButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var size: CGFloat = 44
    var isProminent = false
    /// A solid colour, as a call's red and yellow buttons; the glyph goes
    /// white on it.
    var color: Color?
    /// The glyph on `color`: white, or dark on a light colour like yellow.
    var glyphColor: Color = .white
    let action: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            if let color {
                Button(action: action) {
                    Image(systemName: systemImage)
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .accessibilityLabel(title)
                }
                .buttonStyle(ColorCircleStyle(color: color, glyph: glyphColor, size: size))
            } else {
                button
            }
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .fixedSize()
                // The button already says it: VoiceOver read the name twice.
                .accessibilityHidden(true)
        }
        .help(title)
    }

    @ViewBuilder
    private var button: some View {
        // Full contrast: a dimmed glyph and caption read as a disabled control.
        let label = Image(systemName: systemImage)
            .font(.system(size: size * 0.38, weight: .medium))
            .frame(width: size, height: size)
            .contentShape(.circle)
            .accessibilityLabel(title)

        if #available(macOS 26.0, *) {
            if isProminent {
                Button(action: action) { label }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            }
        } else {
            // System bordered styles in a circle, not a plain button over a
            // drawn circle: those showed no pressed or disabled look.
            if isProminent {
                Button(action: action) { label }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
            }
        }
    }
}

/// A filled circle with its glyph on it: darker while pressed, faded when
/// disabled.
private struct ColorCircleStyle: ButtonStyle {
    let color: Color
    let glyph: Color
    let size: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(glyph)
            .frame(width: size, height: size)
            .background(Circle().fill(color.gradient))
            .overlay(Circle().fill(.black.opacity(configuration.isPressed ? 0.18 : 0)))
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(.circle)
    }
}

/// The fill behind one row of a group in a list, so a run of rows reads as
/// one card: rounded at the top of the first and the bottom of the last. A
/// list is used where rows swipe; this keeps the grouping a card would give.
struct GroupCardBackground: View {
    let isFirst: Bool
    let isLast: Bool
    /// The column the card keeps to, and its margin in a narrow window.
    var maxWidth: CGFloat = 680
    var margin: CGFloat = 16

    var body: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? Metrics.Radius.card : 0, bottomLeadingRadius: isLast ? Metrics.Radius.card : 0,
            bottomTrailingRadius: isLast ? Metrics.Radius.card : 0, topTrailingRadius: isFirst ? Metrics.Radius.card : 0,
            style: .continuous
        )
        .fill(Color(nsColor: .quaternarySystemFill))
        .frame(maxWidth: maxWidth)
        .padding(.horizontal, margin)
        .frame(maxWidth: .infinity)
    }
}

/// A bar floating over a scroll view, with the soft edge Liquid Glass
/// draws where content scrolls under: the bar material, fading out away
/// from the window's edge. No hairline, and always there, so what scrolls
/// under it never meets its text.
struct EdgeBlurBar<Content: View>: View {
    let edge: VerticalEdge
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .background {
                Rectangle()
                    .fill(.bar)
                    .mask {
                        // Solid under nearly all of the bar, fading only at
                        // its inner edge: a longer fade let text show through.
                        LinearGradient(stops: [.init(color: .black, location: 0),
                                               .init(color: .black, location: 0.85),
                                               .init(color: .clear, location: 1)],
                                       startPoint: edge == .top ? .top : .bottom,
                                       endPoint: edge == .top ? .bottom : .top)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
    }
}

/// A conversation's header, as Messages has it: nothing behind it at rest,
/// scrolled or not, so messages pass under it untouched. While the pointer
/// is over it, the backing the other pages' toolbars take: the bar material
/// to a hard edge, with a hairline.
struct HoverBlurBar<Content: View>: View {
    /// Keeps the backing on with the pointer elsewhere, such as over a
    /// scrolled list whose rows would show through the controls.
    var isPinned = false
    @ViewBuilder var content: Content
    @State private var isHovering = false

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .background {
                Rectangle()
                    .fill(.bar)
                    .overlay(alignment: .bottom) { Divider() }
                    .ignoresSafeArea()
                    .opacity(isHovering || isPinned ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .onHoverUnderToolbar { isHovering = $0 }
            .animation(.easeOut(duration: 0.15), value: isHovering || isPinned)
    }
}

extension View {
    /// A list of cards kept to a readable width in a wide window. A list
    /// draws a row's swipe buttons at the row's edge, so the list itself is
    /// narrowed, which keeps Dismiss right behind a card. A swiped card can
    /// still slide past the list's edge, and the list's own scroll bar,
    /// which would sit mid-window, is hidden.
    func readableCardList(maxWidth: CGFloat = 760) -> some View {
        modifier(ReadableCardList(maxWidth: maxWidth))
    }
}

/// How a device is doing: its connection, battery or network. It's
/// information, not a control, so it's plain text with no capsule behind it.
struct StatusPill: View {
    let text: String
    let systemImage: String
    var tint: Color = .green

    var body: some View {
        Label {
            Text(text)
                .foregroundStyle(.secondary)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
        }
        .font(.callout)
    }
}

/// A section heading over a card.
struct PanelHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: Trailing

    init(_ title: LocalizedStringKey, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Pages

/// A device section laid out like the Overview: a scrolling column of
/// sections. The page's name is the toolbar's title and its actions are
/// toolbar buttons, so the column starts with content.
struct GlassPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                content
            }
            .frame(maxWidth: 600, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .pageScrollEdge()
    }
}

/// A titled card, with an optional note under it.
struct GlassSection<Content: View>: View {
    let title: LocalizedStringKey
    var footer: LocalizedStringKey?
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey, footer: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title)
            VStack(spacing: 0) { content }
                .contentCard()
            if let footer {
                Text(footer)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

extension View {
    /// Padding for a row inside a glass panel.
    func glassRow() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a glass section says while it has nothing to list, in the place
/// its first row would be.
struct EmptyStateRow: View {
    let text: LocalizedStringKey
    let systemImage: String

    init(_ text: LocalizedStringKey, systemImage: String) {
        self.text = text
        self.systemImage = systemImage
    }

    var body: some View {
        Label(text, systemImage: systemImage)
            .foregroundStyle(.secondary)
            .glassRow()
    }
}

// MARK: - Entrance

private struct StaggeredEntrance: ViewModifier {
    let index: Int
    @Environment(\.reducesMotion) private var reduceMotion
    @State private var isShown = false


    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : -8)
            .onAppear {
                guard !isShown else { return }
                if reduceMotion {
                    isShown = true
                } else {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.82).delay(Double(index) * 0.045)) {
                        isShown = true
                    }
                }
            }
    }
}

extension View {
    /// Fades and settles in after the ones before it, e.g. the popover's panels.
    func staggeredEntrance(_ index: Int) -> some View {
        modifier(StaggeredEntrance(index: index))
    }
}

/// A list kept to `maxWidth` in the middle of the page. The page's sides
/// pass the scroll wheel on to it: they're outside the list, and scrolling
/// there did nothing.
private struct ReadableCardList: ViewModifier {
    let maxWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
            .background(ScrollWheelForwarding())
    }
}

/// Sends the scroll wheel to the nearest list in the window: put behind a
/// narrow list, it makes the page around it scroll the list.
private struct ScrollWheelForwarding: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ForwardingView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ForwardingView: NSView {
        override func scrollWheel(with event: NSEvent) {
            guard let target = nearestList() else { return super.scrollWheel(with: event) }
            target.scrollWheel(with: event)
        }

        /// The scroll view of a table (a SwiftUI list) closest to here; the
        /// sidebar's is an outline view, so it isn't picked.
        private func nearestList() -> NSScrollView? {
            guard let root = window?.contentView else { return nil }
            let here = convert(bounds, to: nil)
            var best: (NSScrollView, CGFloat)?
            func visit(_ view: NSView) {
                if let scroll = view as? NSScrollView, let table = scroll.documentView as? NSTableView,
                   !(table is NSOutlineView) {
                    let frame = scroll.convert(scroll.bounds, to: nil)
                    let distance = abs(frame.midX - here.midX) + abs(frame.midY - here.midY)
                    if best == nil || distance < best!.1 { best = (scroll, distance) }
                }
                view.subviews.forEach(visit)
            }
            visit(root)
            return best?.0
        }
    }
}
