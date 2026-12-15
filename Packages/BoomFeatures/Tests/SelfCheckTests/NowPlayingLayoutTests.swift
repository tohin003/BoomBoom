#if os(macOS)
import AppKit
@testable import FeaturePlayer
import SwiftUI
import Testing

/// The Mac's full Now Playing once hung the app: its column followed the width the page drew, and plain lyrics
/// beside it came out a fraction of a point wider than their room, which changed that width on every pass.
@MainActor
struct NowPlayingLayoutTests {
    @Test func columnFollowsTheWindowNotWhatTheSideDraws() async throws {
        let asked = Widths()
        // The window's default width, 1180, leaves the side 595.2 points; this side takes 595.5 whatever it is offered.
        let view = NowPlayingColumns(hasSide: true) { column in
            let _ = asked.values.append(column)
            Color.clear
        } side: {
            Color.clear.frame(width: 595.5)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 700), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        for _ in 0..<5 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!asked.values.isEmpty)
        #expect(Set(asked.values) == [1180 * 0.36], "column widths asked for: \(asked.values.prefix(12))")
        window.close()
    }
}

@MainActor
private final class Widths {
    var values: [CGFloat] = []
}
#endif
