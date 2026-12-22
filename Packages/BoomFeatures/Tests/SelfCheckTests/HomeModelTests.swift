#if os(macOS)
import AppKit
@testable import BoomDesign
import BoomModels
@testable import FeatureBrowse
import Testing

/// The Mac's Home makes every shelf of a feed part at once, so a part must not land in the middle of a scroll.
@MainActor
struct HomeModelTests {
    @Test func aPartThatArrivesDuringAScrollWaitsForItsEnd() async throws {
        let api = PreviewMusicAPI(delays: false)
        let model = HomeModel()
        model.loadIfNeeded(api: api)
        try await until { model.state.isLoaded }
        let first = try #require(model.state.value?.content.count)

        // As the page's cards make it before anyone scrolls.
        _ = ScrollRest.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView()
        window.contentView?.addSubview(scroll)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        model.loadMore(api: api)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.state.value?.content.count == first)

        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await until { (model.state.value?.content.count ?? 0) > first }
    }

    private func until(_ isDone: () -> Bool) async throws {
        for _ in 0..<200 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(isDone())
    }
}
#endif
