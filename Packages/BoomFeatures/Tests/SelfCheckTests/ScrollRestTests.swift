#if os(macOS)
import AppKit
@testable import BoomDesign
import Testing

/// Hover marks wait for a scroll to end (`ScrollRest`).
@MainActor
struct ScrollRestTests {
    private let center = NotificationCenter()
    private let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)
    private let scroll = NSScrollView()

    init() {
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(scroll)
    }

    @Test func toldAtOnceWhileNothingScrolls() {
        let rest = ScrollRest(center: center, pause: .milliseconds(40))
        var told = 0
        rest.atRest(.init()) { told += 1 }
        #expect(told == 1)
    }

    @Test func onlyWhatIsStillUnderThePointerIsToldAtTheEnd() async throws {
        let rest = ScrollRest(center: center, pause: .milliseconds(40))
        let passed = ScrollRest.Ticket(), last = ScrollRest.Ticket()
        var told: [String] = []
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        rest.atRest(passed) { told.append("passed") }
        rest.forget(passed)
        rest.atRest(last) { told.append("last") }
        #expect(told.isEmpty)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        // Another flick may catch the glide: not yet.
        #expect(told.isEmpty)
        for _ in 0..<500 where told.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(told == ["last"])
    }

    @Test func aFlickThatCatchesTheGlideKeepsThemWaiting() async throws {
        let rest = ScrollRest(center: center, pause: .milliseconds(40))
        var told = 0
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        rest.atRest(.init()) { told += 1 }
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(200))
        #expect(told == 0)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(200))
        #expect(told == 1)
    }

    @Test func aPageClosedInTheMiddleOfItsScrollHoldsNothingUp() {
        let rest = ScrollRest(center: center, pause: .milliseconds(40))
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.removeFromSuperview()
        var told = 0
        rest.atRest(.init()) { told += 1 }
        #expect(told == 1)
    }
}
#endif
