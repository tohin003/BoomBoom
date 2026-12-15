import Testing
@testable import FeatureNotch

struct LightLookTests {
    private func look(pointer: Bool, covers: Bool = false, lighting: Bool = true, running: Bool = false) -> LightLook {
        LightLook(pointerOnNotch: pointer, islandCovers: covers, isLightingOn: lighting, isRunning: running)
    }

    @Test func pointerOnTheNotchLiftsAndSwellsTheLight() {
        for lighting in [true, false] {
            for running in [true, false] {
                #expect(look(pointer: true, lighting: lighting, running: running)
                    == LightLook(isVisible: true, hover: 1, isSwollen: true))
            }
        }
    }

    @Test func withoutThePointerTheLightShowsOnlyWhileLitAndPlaying() {
        #expect(look(pointer: false, lighting: true, running: true) == LightLook(isVisible: true, hover: 0, isSwollen: false))
        #expect(!look(pointer: false, lighting: true, running: false).isVisible)
        #expect(!look(pointer: false, lighting: false, running: true).isVisible)
    }

    @Test func theIslandHidesTheLightWhileOpenOrClosing() {
        for pointer in [true, false] {
            #expect(look(pointer: pointer, covers: true, running: true) == LightLook(isVisible: false, hover: 0, isSwollen: false))
        }
    }

    /// The island closing under the pointer gives the notch its swell back.
    @Test func closingTheIslandUnderThePointerSwellsTheNotchAgain() {
        #expect(!look(pointer: true, covers: true).isSwollen)
        #expect(look(pointer: true, covers: false).isSwollen)
    }
}
