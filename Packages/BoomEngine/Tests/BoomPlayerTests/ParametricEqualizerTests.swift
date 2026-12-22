import Foundation
import Testing
@testable import BoomPlayer

// The parametric equaliser as the screens see it: points, presets, the text it is exchanged in, a sound per output.

@MainActor
private final class Heard: SoundProcessing {
    private(set) var all: [SoundSettings] = []
    var levels = SoundLevels()
    let isHeadTrackingAvailable = false
    func apply(_ settings: SoundSettings) { all.append(settings) }
    func takeLevels() -> SoundLevels { levels }
    func spectrum(bands: Int) -> [Float] { Array(repeating: -90, count: bands) }
}

private func content(_ points: [EqualizerPoint]) -> [String] {
    points.map { "\($0.kind) \($0.frequency) \($0.gain) \($0.q) \($0.isEnabled)" }
}

@MainActor
@Suite struct ParametricEqualizerTests {
    // MARK: Points

    @Test func aPointKeepsItsValuesInRange() throws {
        var point = EqualizerPoint(frequency: 3, gain: 40, q: 0)
        #expect(point.frequency == 20 && point.gain == 18 && point.q == 0.1)
        point.frequency = 90_000
        point.gain = -.infinity
        point.q = .nan
        #expect(point.frequency == 20_000 && point.gain == 18 && point.q == 0.1)
        let saved = #"{"id":"\#(UUID().uuidString)","kind":"notch","isEnabled":true,"frequency":1e300,"gain":-99,"q":500}"#
        let loaded = try JSONDecoder().decode(EqualizerPoint.self, from: Data(saved.utf8))
        #expect(loaded.frequency == 20_000 && loaded.gain == -18 && loaded.q == 12)
    }

    @Test func pointsAndSlidersAreKeptApart() throws {
        let store = EqualizerStore(defaults: MemoryDefaults())
        store.setGain(6, band: 5)
        let point = try #require(store.addPoint(EqualizerPoint(frequency: 1000, gain: -9, q: 2)))
        #expect(store.settings.mode == .parametric && store.settings.isEnabled)
        #expect(abs(store.response(at: [1000])[0] + 9) < 0.01)
        store.setMode(.graphic)
        #expect(abs(store.response(at: [1000])[0] - 6) < 0.01)
        store.setMode(.parametric)
        #expect(store.settings.points == [point] && store.settings.gains[5] == 6)
        var moved = point
        moved.gain = 4
        store.setPoint(moved)
        #expect(abs(store.response(at: [1000])[0] - 4) < 0.01)
        store.setAutoHeadroomEnabled(true)
        #expect(abs(store.settings.headroom - 4) < 0.11)
        store.removePoint(id: point.id)
        store.setFullSoundEnabled(false)
        #expect(store.settings.points.isEmpty && store.settings.isTransparent)
        store.setGain(3, band: 0)
        #expect(store.settings.mode == .graphic)
    }

    @Test func thereAreNeverMoreThanSixteenPoints() throws {
        let defaults = MemoryDefaults()
        let store = EqualizerStore(defaults: defaults)
        for _ in 0..<16 { #expect(store.addPoint() != nil) }
        #expect(store.addPoint() == nil)
        #expect(store.settings.points.count == 16)
        // Nor from what is stored: too many, one twice, and one of a kind this version does not know.
        var settings = SoundSettings()
        settings.mode = .parametric
        settings.points = (0..<20).map { EqualizerPoint(frequency: 100 + Double($0)) }
        settings.points.insert(settings.points[0], at: 1)
        let text = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        let odd = try #require(text.range(of: "\"bell\"")).lowerBound
        let changed = text.replacingCharacters(in: odd..<text.index(odd, offsetBy: 6), with: "\"tilt\"")
        defaults.set(Data(changed.utf8), forKey: "sound.settings")
        let loaded = EqualizerStore(defaults: defaults).settings
        #expect(loaded.mode == .parametric && loaded.points.count == 16)
        #expect(Set(loaded.points.map(\.id)).count == 16)
    }

    @Test func everythingIsSetInOneGo() {
        let heard = Heard()
        let store = EqualizerStore(sink: heard, defaults: MemoryDefaults())
        store.addPoint(EqualizerPoint(gain: 6))
        store.setBoost(6)
        let mine = store.saveCurrentAsPreset(named: "Mine")
        store.select(EqualizerStore.builtInPresets[1])
        let before = heard.all.count
        store.select(mine)
        #expect(heard.all.count == before + 1)
        #expect(heard.all.last?.mode == .parametric && heard.all.last?.points == mine.points && heard.all.last?.boost == 6)
    }

    // MARK: Presets

    @Test func anUntouchedSoundIsFlatNotCustom() {
        let defaults = MemoryDefaults()
        let store = EqualizerStore(defaults: defaults)
        #expect(store.selectedPresetID == "flat")
        store.setGain(5, band: 1)
        #expect(store.selectedPresetID == nil)
        #expect(EqualizerStore(defaults: defaults).selectedPresetID == nil)
    }

    @Test func aPresetKeepsItsModeAndPoints() {
        let defaults = MemoryDefaults()
        let store = EqualizerStore(defaults: defaults)
        store.setGain(5, band: 1)
        store.addPoint(EqualizerPoint(kind: .lowShelf, frequency: 90, gain: 5))
        let mine = store.saveCurrentAsPreset(named: "Mine")
        #expect(store.selectedPresetID == mine.id)
        store.setMode(.graphic)
        store.select(EqualizerStore.builtInPresets[7])
        #expect(store.settings.mode == .graphic && store.settings.points == mine.points)

        let again = EqualizerStore(defaults: defaults)
        #expect(again.presets.last == mine)
        again.select(again.presets.last!)
        #expect(again.settings.mode == .parametric && again.settings.points == mine.points)
        // The sliders stay where Rock had put them.
        #expect(again.settings.gains == EqualizerStore.builtInPresets[7].gains)
        #expect(again.selectedPresetID == mine.id)
        again.setMode(.graphic)
        #expect(again.selectedPresetID == EqualizerStore.builtInPresets[7].id)
        again.overwritePreset(id: mine.id)
        #expect(again.presets.last?.mode == .graphic && again.presets.last?.points.isEmpty == true)
    }

    @Test func whatTodaysAppSavedLoadsAndItCanReadWhatIsSavedNow() throws {
        let defaults = MemoryDefaults()
        defaults.set(2, forKey: "sound.settingsVersion")
        defaults.set(Data(#"{"isEnabled":true,"gains":[1,2,3,4,5,6,7,8,9,10],"boost":7,"isLimiterEnabled":false}"#.utf8), forKey: "sound.settings")
        defaults.set(Data(#"[{"id":"custom-1","name":"Old","gains":[1,2,3,4,5,6,7,8,9,10],"isBuiltIn":false}]"#.utf8), forKey: "sound.customPresets")
        defaults.set("custom-1", forKey: "sound.selectedPreset")
        let store = EqualizerStore(defaults: defaults)
        #expect(store.settings.gains == (1...10).map(Float.init) && store.settings.boost == 7 && !store.settings.isLimiterEnabled)
        #expect(store.settings.mode == .graphic && store.settings.points.isEmpty)
        #expect(store.presets.last?.mode == .graphic && store.presets.last?.name == "Old" && store.selectedPresetID == "custom-1")

        store.addPoint(EqualizerPoint(gain: 3))
        store.saveCurrentAsPreset(named: "New")
        // Today's app takes these keys and ignores the others.
        struct OldPreset: Decodable { let id: String, name: String, gains: [Float], isBuiltIn: Bool }
        struct OldSettings: Decodable { let isEnabled: Bool, gains: [Float], boost: Float, isLimiterEnabled: Bool }
        let presets = try JSONDecoder().decode([OldPreset].self, from: try #require(defaults.data(forKey: "sound.customPresets")))
        #expect(presets.map(\.name) == ["Old", "New"] && presets.allSatisfy { $0.gains.count == 10 })
        let settings = try JSONDecoder().decode(OldSettings.self, from: try #require(defaults.data(forKey: "sound.settings")))
        #expect(settings.gains == (1...10).map(Float.init) && settings.boost == 7)
    }

    @Test func resetClearsBothAndStaysWhereTheListenerIs() {
        let store = EqualizerStore(defaults: MemoryDefaults())
        store.setGain(5, band: 1)
        store.addPoint()
        store.reset()
        #expect(store.settings.mode == .parametric && store.settings.points.count == 5 && store.settings.points.allSatisfy { $0.gain == 0 })
        #expect(store.settings.gains.allSatisfy { $0 == 0 } && store.selectedPresetID == "flat")
        store.setFullSoundEnabled(false)
        #expect(store.settings.isTransparent)
    }

    @Test func theMeterTellsWhatTheAmplifierGives() async {
        let heard = Heard()
        heard.levels.loudness = SoundLoudness(before: -16, after: -9.5)
        let store = EqualizerStore(sink: heard, defaults: MemoryDefaults())
        store.startMetering()
        for _ in 0..<100 where store.meter.loudness == nil { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(store.meter.loudness?.gain == 6.5)
        store.stopMetering()
        #expect(store.meter.loudness == nil)
    }

    // MARK: Text

    /// Laid out as AutoEq writes it, with the line ends and the mark a Windows editor leaves.
    private let autoEq = "\u{FEFF}Preamp: -6.2 dB\r\nFilter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70\r\n"
        + "Filter 2: ON PK Fc 2210 Hz Gain -3.4 dB Q 1.42\r\nFilter 3: ON HSC Fc 10000 Hz Gain -2.0 dB Q 0.70\r\n"

    @Test func aCorrectionBecomesASelectedPreset() throws {
        let store = EqualizerStore(defaults: MemoryDefaults())
        store.setBoost(3)
        store.setGain(2, band: 0)
        let result = try store.importPreset(from: Data(autoEq.utf8), named: "Some Headphones.txt")
        #expect(result.note == nil && result.preset.name == "Some Headphones" && !result.preset.isBuiltIn)
        #expect(store.selectedPresetID == result.preset.id && store.presets.last == result.preset)
        #expect(store.settings.mode == .parametric && store.settings.isEnabled && store.settings.preamp == -6.2)
        #expect(store.settings.boost == 3 && store.settings.gains[0] == 2)
        #expect(content(store.settings.points) == [
            "lowShelf 105.0 5.5 0.7 true", "bell 2210.0 -3.4 1.42 true", "highShelf 10000.0 -2.0 0.7 true",
        ])
        #expect(try store.importPreset(from: Data(autoEq.utf8)).preset.name == "Imported")
    }

    @Test func everyWayOfWritingAFilterIsRead() throws {
        let text = """
            # Equalizer APO
            Preamp: -2 dB
            preamp: -1,5 dB
            Filter  1: ON  PEQ      Fc    63,5 Hz   Gain  -3,0 dB  Q  4,00
            Filter: ON PK Fc 1,000 Hz Gain 3 dB BW Oct 1
            Filter 3: ON LS Fc 100Hz Gain 2.5dB
            Filter 4: OFF HS Fc 8000 Hz Gain 1.0 dB Q 0.9
            Filter 5: ON LP Fc 18000 Hz
            Filter 6: ON LPQ Fc 17000 Hz Q 0.5
            Filter 7: ON HP Fc 25 Hz   # rumble
            Filter 8: ON HPQ Fc 30 Hz Q 1.1
            Filter 9: ON NO Fc 50 Hz
            Filter 10: OFF None
            Channel: all
            """
        for data in [Data(text.utf8), try #require(text.data(using: .utf16))] {
            let read = try EqualizerText.read(data)
            #expect(read.preamp == -3.5)
            #expect(read.note(clampedPreamp: false) == nil)
            #expect(content(read.points) == [
                "bell 63.5 -3.0 4.0 true", "bell 1000.0 3.0 1.4142135 true", "lowShelf 100.0 2.5 0.70710677 true",
                "highShelf 8000.0 1.0 0.9 false", "highCut 18000.0 0.0 0.70710677 true", "highCut 17000.0 0.0 0.5 true",
                "lowCut 25.0 0.0 0.70710677 true", "lowCut 30.0 0.0 1.1 true", "notch 50.0 0.0 12.0 true",
            ])
        }
    }

    @Test func whatIsNoCorrectionSaysSoAndChangesNothing() throws {
        let heard = Heard(), defaults = MemoryDefaults()
        let store = EqualizerStore(sink: heard, defaults: defaults)
        store.setGain(4, band: 3)
        let settings = store.settings, presets = store.presets, count = heard.all.count
        let picture = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D]) + Data((0..<4000).map { UInt8(truncatingIfNeeded: $0 &* 37) })
        let wrong: [(Data, EqualizerText.Problem)] = [
            (Data("GraphicEQ: 20 -1.2; 21 -1.3; 22 -1.4".utf8), .graphic), (Data(), .empty), (Data(" \r\n\n".utf8), .empty),
            (picture, .notText), (Data(repeating: 0x41, count: 5_000_000), .tooLarge), (Data("Dear diary, today: rain.".utf8), .noFilters),
            (Data("Channel: L\nFilter: ON PK Fc 100 Hz Gain 3 dB Q 1".utf8), .perChannel),
            (Data("Filter 1: ON PK Fc nan Hz Gain 3 dB Q 1\nFilter 2: ON PK Fc 100 Hz Gain inf dB Q 1".utf8), .noFilters),
        ]
        for (data, problem) in wrong {
            #expect(throws: problem) { try store.importPreset(from: data, named: "x.txt") }
            #expect(problem.localizedDescription.hasSuffix("."))
        }
        #expect(store.settings == settings && store.presets == presets && heard.all.count == count)
    }

    @Test func aLineOfNothingButColonsIsNoFilter() throws {
        for text in [":\n", "::\n", " : # x\n"] {
            #expect(throws: EqualizerText.Problem.noFilters) { try EqualizerText.read(Data(text.utf8)) }
        }
        let read = try EqualizerText.read(Data("Filter 1: ON PK Fc 100 Hz Gain 3 dB Q 1\n:\n".utf8))
        #expect(read.points.count == 1 && read.linesLeftOut == 1)
    }

    @Test func noJumbleOfAwkwardLinesEndsTheApp() {
        let nines = String(repeating: "9", count: 400)
        let pieces = [
            "", ":", "::", " ", "\t", "#", "Filter", "Filter 1:", "Filter 1: ON", "Filter 1: ON PK Fc", "Preamp:",
            "Preamp: dB", "Preamp: \(nines)", "Preamp: 1e308 dB", "Channel:", "GraphicEQ", "\u{0}",
            "Filter 1: ON PK Fc nan Hz Gain inf dB Q 0", "Filter 1: ON PK Fc \(nines) Hz Gain 1 dB Q 1",
            "Filter 1: ON PK Fc 100 Hz Gain 1e300 dB BW Oct 1e9", "Filter 1: ON PK Fc 100 Hz Gain 3 dB Q 1",
        ]
        var seed: UInt64 = 1
        func next(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        for _ in 0..<500 {
            let lines = (0..<(1 + next(8))).map { _ in pieces[next(pieces.count)] + (next(4) == 0 ? pieces[next(pieces.count)] : "") }
            guard let read = try? EqualizerText.read(Data(lines.joined(separator: "\n").utf8)) else { continue }
            #expect(read.points.count <= EqualizerPoint.limit)
            for point in read.points {
                #expect(EqualizerPoint.frequencyRange.contains(point.frequency) && EqualizerPoint.gainRange.contains(point.gain)
                    && EqualizerPoint.qRange.contains(point.q), "\(lines)")
            }
        }
    }

    @Test func whatCouldNotBeTakenAsItWasIsSaid() throws {
        let store = EqualizerStore(defaults: MemoryDefaults())
        let lines = ["Preamp: -20 dB", "Filter 1: ON AP Fc 900 Hz Q 1"]
            + (2...21).map { "Filter \($0): ON PK Fc \($0 * 100) Hz Gain \($0 == 2 ? 30 : 1) dB Q 1" }
        let result = try store.importPreset(from: Data(lines.joined(separator: "\n").utf8))
        #expect(store.settings.points.count == 16 && store.settings.points[0].gain == 18 && store.settings.preamp == -12)
        #expect(result.note == "It has 20 filters; the first 16 are used. One line could not be used. "
            + "Some values were beyond the equaliser's range and were brought into it.")
        #expect(store.selectedPresetID == result.preset.id)
    }

    @Test func whatIsWrittenReadsBackTheSame() throws {
        let store = EqualizerStore(defaults: MemoryDefaults())
        store.setPreamp(-4.3)
        for (index, kind) in EqualizerPoint.Kind.allCases.enumerated() {
            store.addPoint(EqualizerPoint(
                kind: kind, frequency: 31.7 * pow(2.9, Double(index)), gain: kind.hasGain ? -7.77 + Float(index) * 5 : 0,
                q: 0.31 + Float(index) * 1.9, isEnabled: index != 2))
        }
        let read = try EqualizerText.read(Data(store.pointsAsText.utf8))
        #expect(read.preamp == -4.3 && content(read.points) == content(store.settings.points))
        #expect(store.pointsAsText.hasPrefix("Preamp: -4.3 dB\nFilter 1: ON PK Fc 31.7 Hz Gain -7.77 dB Q 0.31\n"))
    }

    // MARK: A sound for each output

    private let speakers = SoundOutput(id: "speakers", name: "Speakers"), buds = SoundOutput(id: "buds", name: "Buds")

    @Test func oneSoundForAllUntilAskedOtherwise() {
        let defaults = MemoryDefaults()
        let store = EqualizerStore(defaults: defaults)
        store.outputChanged(to: speakers)
        store.setBoost(3)
        store.outputChanged(to: buds)
        #expect(store.output == buds && store.settings.boost == 3)
        store.setBoost(5)
        store.outputChanged(to: speakers)
        #expect(store.settings.boost == 5)
        #expect(!defaults.keys.contains { $0.hasPrefix("sound.output") })
    }

    @Test func eachOutputGetsItsOwnSoundBack() throws {
        let defaults = MemoryDefaults(), heard = Heard()
        let store = EqualizerStore(sink: heard, defaults: defaults)
        store.outputChanged(to: speakers)
        store.setKeepsSoundPerOutput(true)
        store.select(EqualizerStore.builtInPresets[1])
        store.setBoost(6)
        // Met for the first time: it carries on with what was playing.
        store.outputChanged(to: buds)
        #expect(store.settings.boost == 6 && store.selectedPresetID == EqualizerStore.builtInPresets[1].id)
        let correction = try store.importPreset(from: Data(autoEq.utf8)).preset
        store.setBoost(0)
        store.setLoudnessNormalizationEnabled(true)
        store.outputChanged(to: speakers)
        #expect(store.settings.boost == 6 && store.settings.mode == .graphic && store.settings.preamp == 0)
        #expect(store.selectedPresetID == EqualizerStore.builtInPresets[1].id)
        #expect(store.settings.isLoudnessNormalizationEnabled)
        #expect(heard.all.last == store.settings)

        // The next launch begins on the other output.
        let next = EqualizerStore(defaults: defaults)
        next.outputChanged(to: buds)
        #expect(next.keepsSoundPerOutput && next.settings.boost == 0 && next.settings.points == correction.points)
        next.deletePreset(id: correction.id)
        next.outputChanged(to: speakers)
        next.outputChanged(to: buds)
        #expect(next.selectedPresetID == nil && next.settings.points == correction.points)
        // Nowhere to play, then back.
        next.outputChanged(to: nil)
        next.setBoost(9)
        next.outputChanged(to: buds)
        #expect(next.settings.boost == 0)
    }

    @Test func theLastTwentyOutputsAreKept() {
        let defaults = MemoryDefaults()
        let store = EqualizerStore(defaults: defaults)
        store.setKeepsSoundPerOutput(true)
        for index in 0..<25 {
            store.outputChanged(to: SoundOutput(id: "\(index)", name: "Output"))
            store.setBoost(Float(index) / 4)
            if index % 5 == 0 { store.outputChanged(to: SoundOutput(id: "0", name: "Output")) }
        }
        #expect(defaults.keys.filter { $0.hasPrefix("sound.output.") }.count == 20)
        store.outputChanged(to: SoundOutput(id: "0", name: "Output"))
        #expect(store.settings.boost == 0)
        store.outputChanged(to: SoundOutput(id: "24", name: "Output"))
        #expect(store.settings.boost == 6)
    }
}
