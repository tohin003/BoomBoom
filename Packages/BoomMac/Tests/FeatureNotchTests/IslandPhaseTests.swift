import Foundation
import Testing
@testable import FeatureNotch

struct IslandPhaseTests {
    private func after(_ moves: [IslandPhase.Move], from start: IslandPhase = .collapsed) -> IslandPhase {
        moves.reduce(start) { $0.after($1) ?? $0 }
    }

    @Test func opensClosesAndCollapses() {
        let closing = UUID()
        #expect(after([.open]) == .open)
        #expect(after([.open, .close(closing)]) == .closing(closing))
        #expect(after([.open, .close(closing), .closed(closing)]) == .collapsed)
    }

    /// The end of a closing that an opening overtook must not fold up the open island, nor end the next closing.
    @Test func theEndOfAnOvertakenClosingChangesNothing() {
        let first = UUID(), second = UUID()
        #expect(after([.open, .close(first), .open, .closed(first)]) == .open)
        #expect(after([.open, .close(first), .open, .close(second), .closed(first)]) == .closing(second))
        #expect(after([.open, .close(first), .open, .close(second), .closed(first), .closed(second)]) == .collapsed)
    }

    @Test func movesThatChangeNothingSayNil() {
        #expect(IslandPhase.collapsed.after(.close(UUID())) == nil)
        #expect(IslandPhase.open.after(.open) == nil)
        #expect(IslandPhase.closing(UUID()).after(.close(UUID())) == nil)
    }
}
