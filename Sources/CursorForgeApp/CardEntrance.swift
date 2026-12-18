import SwiftUI

/// Whether the current page's cards are on screen. The main window turns this off to
/// send a page's cards away, swaps the page, then turns it on so the new cards arrive.
private struct CardsVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var cardsVisible: Bool {
        get { self[CardsVisibleKey.self] }
        set { self[CardsVisibleKey.self] = newValue }
    }
}

enum CardMotion {
    /// How long the leaving cards take to slide away, before the page is swapped.
    static let leaveDuration: Double = 0.24
    /// Gap between one card and the next.
    static let stagger: Double = 0.055
}

/// Slides a card in from `edge` with a little overshoot ("settling" bounce) while it
/// fades in, and slides it back out towards `edge` while it fades away.
/// `order` staggers cards so they arrive one after another.
struct CardEntrance: ViewModifier {
    let order: Int
    let edge: Edge
    var distance: CGFloat = 70
    @Environment(\.cardsVisible) private var visible

    func body(content: Content) -> some View {
        let step = Double(min(order, 10))
        content
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible ? 1 : 0.9)
            .offset(x: visible ? 0 : dx, y: visible ? 0 : dy)
            .animation(visible
                       ? .spring(response: 0.5, dampingFraction: 0.66).delay(step * CardMotion.stagger)
                       : .easeIn(duration: 0.22).delay(step * CardMotion.stagger * 0.5),
                       value: visible)
    }

    private var dx: CGFloat {
        switch edge { case .leading: -distance; case .trailing: distance; default: 0 }
    }
    private var dy: CGFloat {
        switch edge { case .top: -distance; case .bottom: distance; default: 0 }
    }
}

extension View {
    /// See `CardEntrance`.
    func cardEntrance(_ order: Int, from edge: Edge = .bottom, distance: CGFloat = 70) -> some View {
        modifier(CardEntrance(order: order, edge: edge, distance: distance))
    }
}
