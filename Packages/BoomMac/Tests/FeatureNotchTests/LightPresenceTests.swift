import CoreGraphics
import Testing
@testable import FeatureNotch

/// What should be on screen against what the window server says is there.
struct LightPresenceTests {
    private let wanted = WindowFacts(frame: CGRect(x: 559, y: 846, width: 394, height: 136), level: 27)

    @Test func aWindowWhereItBelongsIsLeftAlone() {
        #expect(WindowFacts.fault(seen: wanted, wanted: wanted) == nil)
    }

    @Test func eachWrongFactIsNamed() throws {
        #expect(WindowFacts.fault(seen: nil, wanted: wanted) == "is gone")

        // Ordered in as far as the app knows, but not on the Space on screen.
        var seen = wanted
        seen.isOnScreen = false
        #expect(WindowFacts.fault(seen: seen, wanted: wanted) == "is not on screen")

        // The system moved it while the screens changed.
        seen = wanted
        seen.frame.origin.x += 1
        #expect(try #require(WindowFacts.fault(seen: seen, wanted: wanted)).contains("not at"))

        seen = wanted
        seen.level = 0
        #expect(try #require(WindowFacts.fault(seen: seen, wanted: wanted)).contains("level 0"))
    }
}
