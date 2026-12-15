import CoreGraphics
import Testing
@testable import FeatureNotch

struct NotchGeometryTests {
    /// The 14-inch MacBook Pro this was built on, at its default resolution.
    private let builtIn = NotchGeometry(
        screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
        auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
        auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))

    @Test func findsThisMacsNotch() throws {
        let geometry = try #require(builtIn)
        #expect(geometry.notch == CGRect(x: 663.5, y: 950, width: 185, height: 32))
    }

    @Test func screenWithoutNotchHasNone() {
        #expect(NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440), safeAreaTop: 0,
            auxiliaryTopLeft: .zero, auxiliaryTopRight: .zero) == nil)
        #expect(NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
            auxiliaryTopLeft: .zero, auxiliaryTopRight: .zero) == nil)
    }

    /// A closed MacBook on an external display: the only screen is the display, which reports no top safe area and no
    /// side areas, so there is no notch and the notch's controls are put away (`NotchPresence`).
    @Test func closedMacBookOnAnExternalDisplayHasNone() {
        #expect(NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080), safeAreaTop: 0,
            auxiliaryTopLeft: .zero, auxiliaryTopRight: .zero) == nil)
    }

    @Test func notchFollowsTheScreenInGlobalCoordinates() throws {
        let geometry = try #require(NotchGeometry(
            screenFrame: CGRect(x: -1512, y: 300, width: 1512, height: 982), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: -1512, y: 1250, width: 663.5, height: 32),
            auxiliaryTopRight: CGRect(x: -663.5, y: 1250, width: 663.5, height: 32)))
        #expect(geometry.notch == CGRect(x: -848.5, y: 1250, width: 185, height: 32))
    }

    @Test func islandHangsFromTheNotchInsideTheScreen() throws {
        let geometry = try #require(builtIn)
        let island = geometry.islandFrame()
        #expect(island.midX == geometry.notch.midX)
        #expect(island.maxY == geometry.screen.maxY)
        #expect(island.size == NotchGeometry.islandSize)
        #expect(geometry.screen.contains(island))
        #expect(island.contains(geometry.notch))
    }

    @Test func islandStaysOnScreenNearAnEdge() throws {
        let geometry = try #require(NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 600, height: 400), safeAreaTop: 30,
            auxiliaryTopLeft: CGRect(x: 0, y: 370, width: 40, height: 30),
            auxiliaryTopRight: CGRect(x: 140, y: 370, width: 460, height: 30)))
        let island = geometry.islandFrame()
        #expect(geometry.screen.contains(island))
        #expect(island.minX == 0)
    }

    /// AppKit puts windows on whole points; the collapsed island is the notch rounded inward, never beside it.
    @Test func collapsedIslandIsTheNotchOnWholePoints() throws {
        let geometry = try #require(builtIn)
        let collapsed = geometry.collapsedIslandFrame
        #expect(collapsed == CGRect(x: 664, y: 950, width: 184, height: 32))
        #expect(geometry.notch.contains(collapsed))
        #expect(geometry.notch.width - collapsed.width < 2)
    }

    @Test func lightSurroundsTheNotchBelowTheScreensEdge() throws {
        let geometry = try #require(builtIn)
        let light = geometry.lightFrame
        #expect(light.maxY == geometry.screen.maxY)
        #expect(light == light.integral)
        #expect(light.contains(geometry.notch.insetBy(dx: -NotchGeometry.lightMargin, dy: 0)))
        #expect(light.minY < geometry.notch.minY)
    }
}
