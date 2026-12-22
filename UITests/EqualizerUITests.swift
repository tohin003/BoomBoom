import XCTest

/// The equaliser's sheet, touched as a finger would: the graph's faders and points, the sliders, the switches, Compare, Reset and Done.
/// Every test opens the sheet over a playing song (silently) and starts from flat with the equaliser on.
final class EqualizerUITests: BoomUITestCase {

    // MARK: Faders

    /// A fader dragged up and then flicked down follows the finger; the sheet neither scrolls nor pulls down.
    func testFaderDragsUpAndDownWithoutMovingTheSheet() {
        openSound()
        let band = expect(element("sound.band.5"), "the 1K fader")
        let doneBefore = element("sound.done").frame
        let bandBefore = band.frame
        XCTAssertEqual(bandValue(5), 0, "the 1K band starts flat")

        drag(band, by: CGVector(dx: 0, dy: -80), velocity: .slow)
        checkpoint("1K dragged up")
        let raised = bandValue(5) ?? 0
        XCTAssertGreaterThan(raised, 3, "dragging 80 pt up raises the band by about 4 dB (it reads \(raised))")
        XCTAssertLessThan(raised, 12, "the band moves from where it was, not to the finger (it reads \(raised))")
        assertSame(band.frame, bandBefore, "the faders did not scroll")
        assertSame(element("sound.done").frame, doneBefore, "the sheet stayed where it was")

        // A quick downward flick: the gesture that would pull a sheet down if the fader did not hold the finger.
        drag(band, by: CGVector(dx: 0, dy: 150), velocity: .fast, hold: 0)
        pause(0.8)
        checkpoint("1K flicked down")
        let lowered = bandValue(5) ?? 99
        XCTAssertLessThan(lowered, raised - 8, "flicking down lowers the band (\(raised) → \(lowered))")
        XCTAssertTrue(element("sound.done").exists, "the sheet is still open after a downward flick on a fader")
        assertSame(element("sound.done").frame, doneBefore, "the sheet stayed where it was")
        assertSame(band.frame, bandBefore, "the faders did not scroll")
    }

    func testDoubleTapZeroesAFader() {
        openSound()
        let band = expect(element("sound.band.2"), "the 125 Hz fader")
        drag(band, by: CGVector(dx: 0, dy: -60), velocity: .slow)
        let raised = bandValue(2) ?? 0
        XCTAssertGreaterThan(raised, 3, "the 125 Hz band went up first (\(raised))")
        checkpoint("125 raised")
        band.doubleTap()
        eventually("a double tap sets the band to 0 (it reads \(bandValue(2) ?? -99))", timeout: 3) { bandValue(2) == 0 }
        checkpoint("125 zeroed")
    }

    /// A sideways stroke across the faders draws a curve through every band it crosses.
    func testStrokeAcrossFadersDrawsACurve() {
        openSound()
        let from = expect(element("sound.band.2"), "the 125 Hz fader")
        let to = element("sound.band.7")
        let start = from.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let end = to.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        pause(0.5)
        checkpoint("stroke drawn")
        let values = bandValues()
        for index in 2...7 {
            XCTAssertEqual(values[index], 3, "band \(index) follows the stroke, a quarter down a scale of 6 dB (\(values))")
        }
        XCTAssertEqual(values[0], 0, "bands outside the stroke stay put (\(values))")
        XCTAssertEqual(values[9], 0, "bands outside the stroke stay put (\(values))")
    }

    // MARK: Presets

    func testChoosingASoundMovesTheFaders() {
        openSound()
        choose("Rock")
        eventually("the menu shows Rock", timeout: 5) { element("sound.presets").value as? String == "Rock" }
        eventually("the faders follow the sound (\(bandValues()))", timeout: 5) {
            let values = bandValues()
            return values.first == 5 && values.last == 4.5
        }
        checkpoint("rock")
    }

    /// A sound of the listener's own keeps all of it: the boost comes back with it.
    func testSavedSoundBringsBackTheBoost() {
        openSound()
        let boost = element("sound.boost")
        scrollTo(boost)
        boost.adjust(toNormalizedSliderPosition: 0.5)
        let saved = decibels(boost.value as? String) ?? 0
        XCTAssertGreaterThan(saved, 2, "the boost is up before saving (\(saved))")

        choose("Save as…")
        let name = "Boost test \(Int.random(in: 100...999))"
        let field = expect(app.alerts.textFields.firstMatch, "the name field")
        field.tap()
        field.typeText(name)
        app.alerts.buttons["Save"].firstMatch.tap()
        eventually("the new sound is chosen", timeout: 5) { element("sound.presets").value as? String == name }
        checkpoint("saved")

        boost.adjust(toNormalizedSliderPosition: 0)
        eventually("changing the boost leaves the saved sound", timeout: 5) { element("sound.presets").value as? String == "Custom" }
        choose(name)
        eventually("choosing it brings the boost back to \(saved) (\(boost.value as? String ?? "-"))", timeout: 5) {
            decibels(boost.value as? String) == saved
        }

        choose("Edit my sounds")
        for item in [name, "Delete"] { expect(app.buttons[item].firstMatch, item, timeout: 5).tap() }
        eventually("the deleted sound is no longer chosen", timeout: 5) { element("sound.presets").value as? String == "Custom" }
    }

    // MARK: Points

    /// Parametric starts with five named dots. A double tap adds one, a drag moves it both ways, its row deletes it, and the
    /// menu brings the sliders' dots back.
    func testAPointIsAddedMovedAndDeleted() {
        openSound()
        element("sound.mode").buttons["Parametric"].tap()
        for (index, name) in ["Bass", "Warmth", "Voice", "Clarity", "Sparkle"].enumerated() {
            let dot = expect(element("sound.point.\(index + 1)"), name, timeout: 5)
            XCTAssertTrue(dot.label.hasPrefix(name), "dot \(index + 1) is called \(dot.label)")
            XCTAssertEqual(dot.value as? String, "0 decibels", "\(name) is at 0 after Reset")
        }
        checkpoint("five dots")
        element("sound.graph").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).doubleTap()
        let point = expect(element("sound.point.6"), "the new point", timeout: 5)
        let before = (label: point.label, value: point.value as? String)
        drag(point, by: CGVector(dx: 60, dy: 50), velocity: .slow)
        checkpoint("point moved")
        XCTAssertNotEqual(point.label, before.label, "a sideways drag changes the frequency")
        XCTAssertNotEqual(point.value as? String, before.value, "a drag down changes the gain")
        element("sound.point.delete").tap()
        expectGone(element("sound.point.6"), "the deleted point")
        XCTAssertEqual(element("sound.presets").value as? String, "Custom", "the dots are the listener's own now")
        choose("Start again from the sliders")
        eventually("the sliders' sound is back by its name", timeout: 5) { element("sound.presets").value as? String == "Flat" }
        element("sound.mode").buttons["Graphic"].tap()
    }

    // MARK: Spatial

    /// Spatial switches on, brings its head-movement switch (disabled here, with the reason, since the simulator has
    /// no such headphones), dims crossfeed, and is still on after the sheet closes and opens again.
    func testSpatialTogglesAndIsRemembered() {
        openSound()
        let spatial = element("sound.spatial")
        scrollTo(spatial)
        XCTAssertFalse(isOn(spatial), "Spatial starts off after Reset")
        XCTAssertFalse(element("sound.headTracking").exists, "no head-movement switch while Spatial is off")
        tapSwitch(spatial)
        eventually("Spatial turns on", timeout: 5) { isOn(spatial) }
        let tracking = expect(element("sound.headTracking"), "the head-movement switch", timeout: 5)
        XCTAssertFalse(tracking.isEnabled, "head movement is unavailable without AirPods that report it")
        scrollTo(tracking)
        checkpoint("spatial on")

        reopenSound()
        let again = element("sound.spatial")
        scrollTo(again)
        XCTAssertTrue(isOn(again), "Spatial is still on after reopening the sheet")
        XCTAssertTrue(element("sound.headTracking").exists, "and so is its head-movement switch")
        checkpoint("spatial on after reopening")
        tapSwitch(again)
        eventually("Spatial turns off", timeout: 5) { !isOn(again) }
        expectGone(element("sound.headTracking"), "the head-movement switch once Spatial is off")
    }

    // MARK: Sliders

    func testASliderMovesAndADoubleTapPutsItBack() {
        openSound()
        let bass = element("sound.bass")
        scrollTo(bass)
        bass.adjust(toNormalizedSliderPosition: 0.8)
        XCTAssertGreaterThan(decibels(bass.value as? String) ?? 0, 3, "the bass went up (\(bass.value as? String ?? "-"))")
        checkpoint("bass moved")
        // On the knob: the row's frame also covers its name and its value, where a tap does nothing.
        let share = CGFloat(((decibels(bass.value as? String) ?? 0) + 12) / (2 * 12))
        bass.coordinate(withNormalizedOffset: CGVector(dx: 0.35 + 0.34 * share, dy: 0.5)).doubleTap()
        eventually("a double tap puts it back (\(bass.value as? String ?? "-"))", timeout: 3) {
            decibels(bass.value as? String) == 0
        }
    }

    // MARK: Switches

    func testEverySwitchToggles() {
        openSound()
        // From the top down, as on the screen: a row scrolled out of sight is gone, and `scrollTo` looks for it further down.
        for identifier in ["sound.master", "sound.full", "sound.limiter", "sound.autoHeadroom", "sound.spatial", "sound.normalise"] {
            let toggle = element(identifier)
            if identifier != "sound.master" { scrollTo(toggle) }
            let was = isOn(toggle)
            tapSwitch(toggle)
            eventually("\(identifier) turns \(was ? "off" : "on")", timeout: 5) { isOn(toggle) != was }
            checkpoint("\(identifier) toggled")
            tapSwitch(toggle)
            eventually("\(identifier) turns back \(was ? "on" : "off")", timeout: 5) { isOn(toggle) == was }
        }
    }

    // MARK: Original

    func testHoldingOriginalShowsItAndReleasingEndsIt() {
        openSound()
        let band = element("sound.band.4")
        drag(band, by: CGVector(dx: 0, dy: -70), velocity: .slow)
        let original = expect(element("sound.original"), "the Compare button")
        XCTAssertEqual(original.value as? String, "Off")

        // XCUITest's press blocks until the finger lifts. A timer on the run loop it spins looks in the middle.
        let box = HoldProbe()
        let timer = Timer(timeInterval: 1.2, repeats: false) { _ in
            MainActor.assumeIsolated {
                box.shot = XCUIScreen.main.screenshot()
                box.value = self.element("sound.original").value as? String
                box.graph = self.element("sound.graph").value as? String
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        original.press(forDuration: 2.5)
        timer.invalidate()
        if let shot = box.shot {
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "while holding Original"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertEqual(box.value, "Hearing the original", "while held, the button shows it (\(box.value ?? "not read"))")
        XCTAssertEqual(box.graph, "Original", "while held, the graph shows it (\(box.graph ?? "not read"))")
        eventually("releasing Original ends the comparison", timeout: 3) {
            (element("sound.original").value as? String) == "Off"
        }
        XCTAssertEqual(element("sound.graph").value as? String, "Equaliser on")
        checkpoint("Original released")
    }

    // MARK: Reset

    func testResetReturnsEverythingToFlat() {
        openSound()
        choose("Rock")
        eventually("Rock applied", timeout: 5) { bandValues().contains { $0 != 0 } }
        let boost = element("sound.boost")
        scrollTo(boost)
        boost.adjust(toNormalizedSliderPosition: 0.6)
        XCTAssertGreaterThan(decibels(boost.value as? String) ?? 0, 0, "the boost is up before Reset")
        let width = element("sound.width")
        scrollTo(width)
        width.adjust(toNormalizedSliderPosition: 0.8)
        checkpoint("before reset")

        choose("Reset…")
        let confirm = app.buttons["Reset everything"].firstMatch
        expect(confirm, "Reset asks first when something is set", timeout: 5)
        checkpoint("reset asks")
        confirm.tap()
        eventually("every band is flat after Reset (\(bandValues()))", timeout: 5) { bandValues().allSatisfy { $0 == 0 } }
        XCTAssertEqual(width.value as? String, "100%", "the width is back to as recorded")
        scrollTo(boost)
        XCTAssertEqual(decibels(boost.value as? String), 0, "the boost is back to 0")
        XCTAssertTrue(isOn(element("sound.master")), "the master switch stays on")
        checkpoint("after reset")
    }

    // MARK: Limiter

    func testLimiterMeterShowsReductionOnceTheBoostIsUp() {
        openSound()
        let output = element("sound.output")
        scrollTo(output)
        eventually("the output meters move (music is playing): \(output.value as? String ?? "-")", timeout: audio) {
            guard let value = output.value as? String else { return false }
            return !value.hasPrefix("Left -60") && !value.hasPrefix("Left −60")
        }
        let boost = element("sound.boost")
        scrollTo(boost)
        boost.adjust(toNormalizedSliderPosition: 1)
        XCTAssertEqual(decibels(boost.value as? String), 12, "the boost is at its top")
        let limiter = element("sound.limiterMeter")
        eventually("the limiter meter shows a reduction (\(limiter.value as? String ?? "-"))", timeout: 20) {
            (limiter.value as? String ?? "").hasPrefix("Holding back")
        }
        checkpoint("limiter working")
    }

    // MARK: Done

    func testDoneClosesTheSheet() {
        openSound()
        element("sound.done").tap()
        expectGone(element("sound.done"), "the sound sheet after Done")
        checkpoint("closed")
    }

    // MARK: Helpers

    /// Opens the sheet over a playing song, then: equaliser on, everything flat.
    private func openSound() {
        launch(["-BoomPlay", "dQw4w9WgXcQ", "-BoomShow", "equalizer", "-BoomShowAfter", "2"])
        expect(element("sound.done"), "the sound sheet", timeout: network)
        pause(1)
        let master = element("sound.master")
        if !isOn(master) {
            tapSwitch(master)
            eventually("the equaliser turns on", timeout: 5) { isOn(master) }
        }
        // Reset, asking again if a slow launch let the first tap or the dialog slip by.
        for _ in 0..<3 where !isFlat {
            choose("Reset…")
            let confirm = app.buttons["Reset everything"].firstMatch
            if confirm.waitForExistence(timeout: 4) { confirm.tap() }
            let deadline = Date.now.addingTimeInterval(4)
            while !isFlat, Date.now < deadline { pause(0.4) }
        }
        eventually("everything starts flat", timeout: 3) { isFlat }
        checkpoint("sound sheet, flat")
    }

    private func element(_ identifier: String) -> XCUIElement { any(identifier).firstMatch }

    private var isFlat: Bool {
        bandValues().allSatisfy { $0 == 0 } && decibels(element("sound.boost").value as? String) == 0
    }

    /// Picks something from the sound's menu. The system's menus drop identifiers, so it goes by the words; they are
    /// longer than the screen, so it scrolls.
    private func choose(_ words: String) {
        element("sound.presets").tap()
        pause(0.6)
        let item = app.collectionViews.buttons[words].firstMatch
        for _ in 0..<8 where !(item.exists && item.isHittable) { app.swipeUp(velocity: .slow) }
        expect(item, "\(words) in the sound's menu", timeout: 5).tap()
        pause(0.5)
    }

    /// Done, then the sheet again through the full player's sound button.
    private func reopenSound() {
        element("sound.done").tap()
        expectGone(element("sound.done"), "the sheet after Done")
        openFullPlayer()
        firstHittable(label(beginningWith: "Sound, equaliser")).tap()
        expect(element("sound.done"), "the sound sheet, opened again", timeout: 10)
        pause(1)
    }

    /// "+3.5 dB" → 3.5, "−2.0 dB" → -2, "0.0 dB, 100% level" → 0.
    private func decibels(_ value: String?) -> Double? {
        guard let value else { return nil }
        let number = value.components(separatedBy: " dB").first ?? ""
        return Double(number.replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "−", with: "-"))
    }

    private func bandValue(_ band: Int) -> Double? {
        decibels(element("sound.band.\(band)").value as? String)
    }

    private func bandValues() -> [Double] {
        (0..<10).map { bandValue($0) ?? .nan }
    }

    /// A finger put down on `element` (at `from`, as fractions of its frame), moved by `offset` points, lifted.
    private func drag(
        _ element: XCUIElement, from: CGVector = CGVector(dx: 0.5, dy: 0.5), by offset: CGVector,
        velocity: XCUIGestureVelocity, hold: TimeInterval = 0.1
    ) {
        let start = element.coordinate(withNormalizedOffset: from)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(offset), withVelocity: velocity, thenHoldForDuration: hold)
        pause(0.4)
    }

    private func assertSame(_ frame: CGRect, _ before: CGRect, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if abs(frame.minY - before.minY) > 1.5 || abs(frame.minX - before.minX) > 1.5 {
            failureShot("moved: \(what)")
            XCTFail("\(what): \(before) → \(frame)", file: file, line: line)
        }
    }

    private func isOn(_ toggle: XCUIElement) -> Bool { (toggle.value as? String) == "1" }

    /// The switch itself takes the tap, not its row's words, as in the system's Settings.
    private func tapSwitch(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }

    /// Scrolls the sheet until `element` sits fully below the header and above the screen's foot. The finger goes
    /// down in the left margin below the fixed curve, which only ever scrolls.
    private func scrollTo(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        for attempt in 0..<20 {
            let top = element("sound.mode").frame.maxY + 8
            // The form keeps only the rows near the screen: one that is not there is looked for further down, then up.
            let frame = target.exists ? target.frame : CGRect(x: 0, y: attempt < 7 ? window.maxY : 0, width: 1, height: 1)
            if frame.minY >= top, frame.maxY <= window.maxY - 20 { return }
            let up = frame.maxY > window.maxY - 20
            let distance = min(max(abs(frame.midY - window.midY), 120), up ? 360 : 300)
            let start = app.windows.firstMatch.coordinate(
                withNormalizedOffset: CGVector(dx: 12 / window.width, dy: 0.6))
            start.press(
                forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: up ? -distance : distance)),
                withVelocity: .slow, thenHoldForDuration: 0.15)
            pause(0.4)
        }
        failureShot("could not scroll to \(target)")
        XCTFail("could not scroll \(target) into view", file: file, line: line)
    }
}

/// What the timer saw while "Original" was held.
@MainActor
private final class HoldProbe {
    var shot: XCUIScreenshot?
    var value: String?
    var graph: String?
}
