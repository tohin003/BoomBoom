@testable import FeatureBrowse
import Testing

/// What an iPhone page makes at once and what it leaves for later, so that a slide or a scroll is not held up.
struct PagesInStepsTests {
    @Test func aPageThatSlidesInHasNoSongsEvenWhenTheyAreThere() {
        #expect(CollectionArrival.arriving.part(of: LoadState.loaded(1), hasCard: true) == .front)
        #expect(CollectionArrival.arriving.part(of: LoadState.loaded(1), hasCard: false) == .none)
        #expect(CollectionArrival.arriving.part(of: LoadState<Int>.failed("no"), hasCard: true) == .front)
    }

    @Test func aPageAtRestShowsWhatItHas() {
        #expect(CollectionArrival.settled.part(of: LoadState.loaded(1), hasCard: true) == .whole)
        #expect(CollectionArrival.settled.part(of: LoadState.loaded(1), hasCard: false) == .whole)
        #expect(CollectionArrival.settled.part(of: LoadState<Int>.loading, hasCard: true) == .frontAndRows)
        #expect(CollectionArrival.settled.part(of: LoadState<Int>.loading, hasCard: false) == .none)
        #expect(CollectionArrival.settled.part(of: LoadState<Int>.failed("no"), hasCard: true) == .none)
    }

    @Test func homesShelvesAreMadeOneAtATimeUntilAllAreThere() {
        var made = ShelvesAhead.first
        var steps: [Int] = []
        while let next = ShelvesAhead.next(after: made, of: 5) { made = next; steps.append(next) }
        #expect(steps == [3, 4, 5])
        #expect(ShelvesAhead.next(after: ShelvesAhead.first, of: 1) == nil)
        #expect(ShelvesAhead.next(after: ShelvesAhead.first, of: 0) == nil)
    }
}
