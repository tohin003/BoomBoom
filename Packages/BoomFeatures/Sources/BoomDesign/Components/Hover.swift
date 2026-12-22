import SwiftUI

extension View {
    /// On the Mac, a soft rounded highlight behind a row while the pointer is over it, `inset` points in from each
    /// side. Nothing on the iPhone.
    public func hoverHighlight(inset: CGFloat = 0) -> some View {
        #if os(macOS)
        modifier(HoverHighlight(inset: inset))
        #else
        self
        #endif
    }
}

#if os(macOS)
import AppKit

extension View {
    /// `onHover` for everything on a page. While a page or a shelf scrolls, what passes under the resting pointer is
    /// not told: each card and row lit up and went out again as it passed, and those frames came late. What lies under
    /// the pointer when the scroll has stopped is told then; leaving is always told at once.
    public func onPointerOver(_ action: @escaping @MainActor (Bool) -> Void) -> some View {
        modifier(PointerOver(action: action))
    }
}

private struct PointerOver: ViewModifier {
    let action: @MainActor (Bool) -> Void
    @State private var ticket = ScrollRest.Ticket()

    func body(content: Content) -> some View {
        // It must watch from before the first scroll: made in the middle of one, it would take the page to be at rest.
        let rest = ScrollRest.shared
        content.onHover { isOver in
            if isOver {
                rest.atRest(ticket) { action(true) }
            } else {
                rest.forget(ticket)
                action(false)
            }
        }
    }
}

/// Returns once no page or shelf scrolls: at once while nothing moves.
@MainActor
public func scrollingToEnd() async {
    let ticket = ScrollRest.Ticket()
    await withCheckedContinuation { done in ScrollRest.shared.atRest(ticket) { done.resume() } }
}

/// Knows whether a hand (or its glide) is moving one of the app's scroll views, and keeps what waits for the end of it.
@MainActor
final class ScrollRest {
    /// Who waits: one for each view that asks.
    final class Ticket: Sendable {}

    static let shared = ScrollRest(center: .default, pause: .milliseconds(120))

    private struct Moving {
        weak var scroll: NSScrollView?
    }

    /// How long nothing must have moved. A hand that flicks again catches the glide first, which ends that scroll for
    /// an instant: marks drawn then made the next flick start late.
    private let pause: Duration
    private var moving: [ObjectIdentifier: Moving] = [:]
    private var lastEnd: ContinuousClock.Instant?
    private var waiting: [ObjectIdentifier: @MainActor () -> Void] = [:]
    /// Looks again until nobody waits any more.
    private var watch: Task<Void, Never>?

    init(center: NotificationCenter, pause: Duration) {
        self.pause = pause
        center.addObserver(self, selector: #selector(began), name: NSScrollView.willStartLiveScrollNotification, object: nil)
        center.addObserver(self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: nil)
    }

    /// Runs the action now, or once nothing has scrolled for a moment.
    func atRest(_ ticket: Ticket, do action: @escaping @MainActor () -> Void) {
        guard !isAtRest else { return action() }
        waiting[ObjectIdentifier(ticket)] = action
        guard watch == nil else { return }
        watch = Task {
            repeat { try? await Task.sleep(for: pause / 2) } while !waiting.isEmpty && !isAtRest
            watch = nil
            let actions = waiting.values
            waiting = [:]
            for action in actions { action() }
        }
    }

    func forget(_ ticket: Ticket) {
        waiting[ObjectIdentifier(ticket)] = nil
    }

    private var isAtRest: Bool {
        // A page closed in the middle of its scroll never says that it ended.
        moving = moving.filter { $0.value.scroll?.window != nil }
        return moving.isEmpty && lastEnd.map { .now - $0 >= pause } ?? true
    }

    @objc private func began(_ note: Notification) {
        guard let scroll = note.object as? NSScrollView else { return }
        moving[ObjectIdentifier(scroll)] = Moving(scroll: scroll)
    }

    @objc private func ended(_ note: Notification) {
        guard let scroll = note.object as? NSScrollView else { return }
        moving[ObjectIdentifier(scroll)] = nil
        lastEnd = .now
    }
}

private struct HoverHighlight: ViewModifier {
    let inset: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: BoomMetrics.cardRadius)
                        .fill(Color.white.opacity(0.07))
                        .padding(.horizontal, inset)
                        .allowsHitTesting(false)
                }
            }
            .onPointerOver { isHovered = $0 }
    }
}
#endif
