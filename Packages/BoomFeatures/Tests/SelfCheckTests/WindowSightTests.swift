#if os(macOS)
import BoomDesign
import Testing

/// When a watched window counts as seen (`WindowSight`).
struct WindowSightTests {
    @Test func openAndUncovered() {
        #expect(WindowSight.isSeen(isOpen: true, isUncovered: true, appIsHidden: false, hidesWithApp: true))
    }

    @Test func closedOrCovered() {
        #expect(!WindowSight.isSeen(isOpen: false, isUncovered: true, appIsHidden: false, hidesWithApp: true))
        #expect(!WindowSight.isSeen(isOpen: true, isUncovered: false, appIsHidden: false, hidesWithApp: false))
    }

    @Test func appHidden() {
        // The main window hides with the app; the notch's island stays up and stays seen.
        #expect(!WindowSight.isSeen(isOpen: true, isUncovered: true, appIsHidden: true, hidesWithApp: true))
        #expect(WindowSight.isSeen(isOpen: true, isUncovered: true, appIsHidden: true, hidesWithApp: false))
        #expect(!WindowSight.isSeen(isOpen: true, isUncovered: false, appIsHidden: true, hidesWithApp: false))
    }
}
#endif
