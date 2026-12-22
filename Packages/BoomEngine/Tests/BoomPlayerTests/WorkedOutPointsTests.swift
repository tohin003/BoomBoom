import Foundation
import Testing
@testable import BoomPlayer

// Parametric starts with the sound of the ten sliders; and the switch "Full sound".

@MainActor
private final class Heard: SoundProcessing {
    private(set) var last = SoundSettings()
    let isHeadTrackingAvailable = false
    func apply(_ settings: SoundSettings) { last = settings }
    func takeLevels() -> SoundLevels { SoundLevels() }
    func spectrum(bands: Int) -> [Float] { [] }
}

@MainActor
@Suite struct WorkedOutPointsTests {
    private static let dualBoost: [Float] = [6, 5, 4, 2.5, 1, 1, 2.5, 4, 5, 6]
    private static let sound = """
        "preamp":6,"bass":0,"treble":0,"boost":3,"isLimiterEnabled":false,"isAutoHeadroomEnabled":false,"deepBass":0.2,"air":0,\
        "balance":0,"width":1.2,"crossfeed":0,"isSpatialEnabled":false
        """

    /// What today's app left on the owner's Mac: Parametric without a point, and a sound of their own made with the sliders.
    private func ownersDefaults() -> MemoryDefaults {
        let defaults = MemoryDefaults()
        defaults.set(2, forKey: "sound.settingsVersion")
        defaults.set(Data("""
            {"isEnabled":true,"mode":"parametric","points":[],"gains":[6,5,4,2.5,1,1,2.5,4,5,6],\(Self.sound),\
            "isLoudnessNormalizationEnabled":false,"isHeadTrackingEnabled":true}
            """.utf8), forKey: "sound.settings")
        defaults.set(Data("""
            [{"id":"custom-dual","name":"dual-boost","gains":[6,5,4,2.5,1,1,2.5,4,5,6],"isBuiltIn":false,"mode":"graphic","points":[],\
            "sound":{\(Self.sound)}}]
            """.utf8), forKey: "sound.customPresets")
        return defaults
    }

    /// The most the two ways of making the sound differ, 30 Hz to 16 kHz.
    private func difference(_ settings: SoundSettings) -> Double {
        let places = (0..<200).map { 30 * pow(16_000 / 30.0, Double($0) / 199) }
        var sliders = settings, dots = settings
        sliders.mode = .graphic
        dots.mode = .parametric
        return zip(sliders.response(at: places), dots.response(at: places)).map { abs($0 - $1) }.max() ?? .infinity
    }

    @Test func theOwnersParametricOpensWithTheirSoundAsFiveDots() {
        let heard = Heard(), defaults = ownersDefaults()
        defaults.set("flat", forKey: "sound.selectedPreset")    // A name that does not fit the sound is not shown.
        let store = EqualizerStore(sink: heard, defaults: defaults)
        #expect(store.settings.mode == .parametric && store.settings.points.map(\.frequency) == [68, 130, 743, 4428, 9000])
        #expect(difference(store.settings) < 0.6, "\(difference(store.settings))")
        print("dual-boost: worst difference \(difference(store.settings))", store.settings.points.map(\.gain))
        #expect(heard.last == store.settings && store.settings.preamp == 6 && store.settings.boost == 3)
        #expect(store.selectedPresetID == "custom-dual")
        store.setMode(.graphic)
        #expect(store.selectedPresetID == "custom-dual" && store.settings.gains == Self.dualBoost)
        store.setMode(.parametric)
        #expect(store.selectedPresetID == "custom-dual")
    }

    @Test func everyBuiltInSoundFitsInTenDots() {
        let store = EqualizerStore(defaults: MemoryDefaults())
        store.setMode(.parametric)
        for preset in EqualizerStore.builtInPresets {
            store.select(preset)
            #expect(store.settings.mode == .parametric && store.selectedPresetID == preset.id)
            #expect((5...10).contains(store.settings.points.count) && difference(store.settings) < 1, "\(preset.name) \(difference(store.settings))")
            store.setMode(.graphic)
            #expect(store.selectedPresetID == preset.id && store.settings.gains == preset.gains)
            store.setMode(.parametric)
        }
    }

    @Test func dotsFollowTheSlidersUntilTheListenerMovesOne() throws {
        let store = EqualizerStore(defaults: ownersDefaults())
        store.setMode(.graphic)
        store.setGain(-6, band: 0)
        store.setMode(.parametric)
        try #require(store.settings.points.count >= 5)
        #expect(store.settings.points[0].gain < 0 && difference(store.settings) < 1)
        // Writing back what is there is no change.
        store.setPoint(store.settings.points[2])
        #expect(!store.settings.hasOwnPoints)
        var voice = store.settings.points[2]
        voice.gain = 7
        store.setPoint(voice)
        let own = store.settings.points
        #expect(store.settings.hasOwnPoints && store.selectedPresetID == nil)
        store.setMode(.graphic)
        store.setGain(3, band: 4)
        store.setMode(.parametric)
        #expect(store.settings.points == own && store.settings.hasOwnPoints)
        store.startAgainFromBands()
        #expect(!store.settings.hasOwnPoints && store.settings.points != own && difference(store.settings) < 1)
    }

    @Test func theSoundComesBackByNameAfterStartingAgain() throws {
        let store = EqualizerStore(defaults: ownersDefaults())
        try #require(store.settings.points.count == 5)
        store.removePoint(id: store.settings.points[4].id)
        #expect(store.selectedPresetID == nil)
        store.startAgainFromBands()
        #expect(store.selectedPresetID == "custom-dual" && store.settings.points.count == 5)
    }

    @Test func ownDotsSurviveARestartAndUntouchedOnesSaveAsBands() throws {
        let defaults = ownersDefaults()
        let store = EqualizerStore(defaults: defaults)
        store.setBoost(1)
        #expect(store.saveCurrentAsPreset(named: "Softer").mode == .graphic)
        #expect(EqualizerStore(defaults: defaults).settings == store.settings)
        #expect(EqualizerStore(defaults: defaults).presets.last?.name == "Softer")
        store.addPoint(EqualizerPoint(frequency: 300, gain: 3))
        #expect(store.saveCurrentAsPreset(named: "Mine").mode == .parametric)
        let again = EqualizerStore(defaults: defaults)
        #expect(again.settings == store.settings && again.settings.hasOwnPoints && again.presets.last?.points.count == 6)
    }

    @Test func anOutputLeftWithoutDotsGetsThem() {
        let defaults = ownersDefaults()
        defaults.set(true, forKey: "sound.keepsPerOutput")
        let kept = String(decoding: defaults.data(forKey: "sound.settings") ?? Data(), as: UTF8.self)
        defaults.set(Data(#"{"settings":\#(kept)}"#.utf8), forKey: "sound.output.buds")
        let store = EqualizerStore(defaults: defaults)
        store.reset()
        store.setFullSoundEnabled(false)
        store.outputChanged(to: SoundOutput(id: "buds", name: "Buds"))
        #expect(store.settings.points.count == 5 && store.settings.gains == Self.dualBoost && store.selectedPresetID == "custom-dual")
        #expect(!store.settings.isFullSoundEnabled)
    }

    /// A finger does not wait for it: a few milliseconds in the app, about twenty without the optimiser. The processor's
    /// time for it and not the clock's, as other programs take the processor meanwhile; a slow core takes three times as long.
    @Test func workingThemOutIsQuick() {
        func work(for gains: [Float]) -> UInt64 {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = WorkedOutPoints.points(for: gains)
            return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
        }
        let slowest = EqualizerStore.builtInPresets.compactMap { preset in (0..<5).map { _ in work(for: preset.gains) }.min() }.max() ?? 0
        print("slowest sound worked out in \(slowest / 1_000_000) ms of processor time")
        #expect(slowest < 100_000_000)
    }

    // MARK: Full sound

    @Test func fullSoundIsOnFromTheStartAndIndependentOfTheMasterSwitch() throws {
        let heard = Heard(), defaults = MemoryDefaults()
        let store = EqualizerStore(sink: heard, defaults: defaults)
        #expect(store.settings.isFullSoundEnabled && !store.settings.isEnabled && !store.settings.isTransparent)
        #expect(heard.last.profile.isFullSound)
        store.setComparing(true)
        #expect(heard.last.isTransparent && store.settings.isFullSoundEnabled)
        store.setComparing(false)
        #expect(heard.last.profile.isFullSound)
        store.setFullSoundEnabled(false)
        #expect(store.settings.isTransparent && !store.settings.isEnabled)
        store.select(EqualizerStore.builtInPresets[7])
        store.reset()
        #expect(!store.settings.isFullSoundEnabled && !EqualizerStore(defaults: defaults).settings.isFullSoundEnabled)
        let old = try JSONDecoder().decode(SoundSettings.self, from: Data(#"{"isEnabled":true}"#.utf8))
        #expect(old.isFullSoundEnabled)
    }
}
