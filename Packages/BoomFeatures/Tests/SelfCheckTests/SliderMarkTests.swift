@testable import FeaturePlayer
import Testing

/// When a slider taps the trackpad (`SliderMark`): once for each mark it meets, however fast the hand goes.
struct SliderMarkTests {
    private func marks(_ path: [Double], detents: [Double] = [0], in range: ClosedRange<Double> = -12...12) -> [SliderMark] {
        zip(path, path.dropFirst()).compactMap { SliderMark.crossed(from: $0, to: $1, detents: detents, in: range) }
    }

    @Test func zeroIsFeltOnceWhetherLandedOnOrPassed() {
        #expect(marks([3, 1, 0, -1, -3]) == [.detent])
        #expect(marks([3, 1, -1, -3]) == [.detent])
        #expect(marks([-3, -1, 0, 0, 1]) == [.detent])
        #expect(marks([-3, 3, -3]) == [.detent, .detent])
    }

    @Test func startingOnZeroIsQuiet() {
        #expect(marks([0, 1, 2]).isEmpty)
        #expect(marks([1, 2, 3]).isEmpty)
    }

    @Test func endsAreFeltOnceWhileHeldThere() {
        #expect(marks([10, 12, 12, 11]) == [.limit])
        #expect(marks([-10, -12, -11, -12]) == [.limit, .limit])
        #expect(marks([-12, 12]) == [.limit])
        // The volume has no zero but its lower end.
        #expect(marks([0.2, 0, 0.5, 1], detents: [], in: 0...1) == [.limit, .limit])
    }
}
