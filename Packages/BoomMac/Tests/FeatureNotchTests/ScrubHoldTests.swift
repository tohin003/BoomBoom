import Foundation
import Testing
@testable import FeatureNotch

struct ScrubHoldTests {
    private let first = UUID(), second = UUID()

    @Test func letGoOnTheSameSongSeeksWhereItWasDragged() {
        var hold = ScrubHold(entry: first)
        hold.drag(to: 42, playing: first)
        #expect(hold.shown(playing: first) == 42)
        #expect(hold.target(playing: first) == 42)
    }

    /// The song ends (or a media key skips it) while the thumb is held: the new song is not sought to that place.
    @Test func aDragFromAnEarlierSongNeitherShowsNorSeeks() {
        var hold = ScrubHold(entry: first)
        hold.drag(to: 42, playing: first)
        #expect(hold.shown(playing: second) == nil)
        #expect(hold.target(playing: second) == nil)
        hold.drag(to: 50, playing: second)
        #expect(hold.target(playing: second) == nil)
    }

    @Test func aPressWithoutADragSeeksNothing() {
        let hold = ScrubHold(entry: first)
        #expect(hold.shown(playing: first) == nil)
        #expect(hold.target(playing: first) == nil)
    }
}
