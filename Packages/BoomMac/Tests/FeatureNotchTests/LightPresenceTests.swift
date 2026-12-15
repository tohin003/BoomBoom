import Foundation
import Testing
@testable import FeatureNotch

struct LightPresenceTests {
    private func after(_ moves: [LightPresence.Move], from start: LightPresence = .hidden) -> LightPresence {
        moves.reduce(start) { $0.after($1) ?? $0 }
    }

    @Test func showsThenFadesOutThenHides() {
        let fade = UUID()
        #expect(after([.show]) == .shown)
        #expect(after([.show, .hide(fade)]) == .fadingOut(fade))
        #expect(after([.show, .hide(fade), .faded(fade)]) == .hidden)
    }

    /// A hide overtaken by a show: the end of that fade must not order the window out.
    @Test func theEndOfAnOvertakenFadeChangesNothing() {
        let first = UUID(), second = UUID()
        #expect(LightPresence.shown.after(.faded(first)) == nil)
        #expect(after([.show, .hide(first), .show, .faded(first)]) == .shown)
        #expect(after([.show, .hide(first), .show, .hide(second), .faded(first)]) == .fadingOut(second))
        #expect(after([.show, .hide(first), .show, .hide(second), .faded(first), .faded(second)]) == .hidden)
    }

    @Test func movesThatChangeNothingSayNil() {
        #expect(LightPresence.shown.after(.show) == nil)
        #expect(LightPresence.hidden.after(.hide(UUID())) == nil)
        #expect(LightPresence.fadingOut(UUID()).after(.hide(UUID())) == nil)
    }

    @Test func closedStaysClosed() {
        let fade = UUID()
        #expect(after([.show, .hide(fade), .close]) == .closed)
        #expect(LightPresence.closed.after(.show) == nil)
        #expect(LightPresence.closed.after(.faded(fade)) == nil)
        #expect(LightPresence.closed.after(.close) == nil)
    }

    @Test func onScreenWhileShownOrFading() {
        #expect(LightPresence.shown.isOnScreen && LightPresence.fadingOut(UUID()).isOnScreen)
        #expect(!LightPresence.hidden.isOnScreen && !LightPresence.closed.isOnScreen)
    }
}
