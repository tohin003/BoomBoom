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

extension View {
    /// On the Mac, a page's content takes no pointer while it scrolls and for 50 ms after: each row's
    /// and card's hover tracking otherwise ran again on every frame of a scroll, for every one on screen. Put it on
    /// the content inside the scroll view. Nothing on the iPhone.
    public func restsPointerWhileScrolling() -> some View {
        #if os(macOS)
        modifier(PointerRest())
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct PointerRest: ViewModifier {
    /// When the content last moved, kept outside SwiftUI's state: it changes on every frame of a scroll.
    private final class LastMove {
        var at: TimeInterval = 0
    }

    /// How long the content must stay still before it takes the pointer again: three frames at 60 Hz, so a frame late
    /// in a scroll does not count as a stop, and well under the 80 ms or more between a tap that stops a glide and its
    /// click (a rest of 0.12 s lost those clicks).
    private static let rest: TimeInterval = 0.05

    @State private var isMoving = false
    @State private var lastMove = LastMove()

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!isMoving)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { _ in
                lastMove.at = ProcessInfo.processInfo.systemUptime
                if !isMoving { isMoving = true }
            }
            .task(id: isMoving) {
                guard isMoving else { return }
                while !Task.isCancelled {
                    let still = ProcessInfo.processInfo.systemUptime - lastMove.at
                    if still >= Self.rest { break }
                    try? await Task.sleep(for: .seconds(Self.rest - still))
                }
                if !Task.isCancelled { isMoving = false }
            }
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
            .onHover { isHovered = $0 }
    }
}
#endif
