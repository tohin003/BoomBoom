@testable import BoomPlayer
import Foundation
import Testing
#if os(macOS)
import CoreAudio
#endif

@MainActor
private final class Heard: SoundProcessing {
    var separations: [Bool] = []
    func apply(_ settings: SoundSettings) {}
    func setSpeakerSeparation(_ isOn: Bool) { separations.append(isOn) }
    func takeLevels() -> SoundLevels { SoundLevels() }
    func spectrum(bands: Int) -> [Float] { [] }
    var isHeadTrackingAvailable: Bool { false }
}

@MainActor
@Suite struct SpeakerSeparationSettingTests {
    private let own = SoundOutput(id: "built-in", name: "Speakers", isOwnSpeakers: true)
    /// The jack of some Macs is the same device as the loudspeakers.
    private let jack = SoundOutput(id: "built-in", name: "Headphones")

    @Test func itIsOnOnlyWhileTheDevicesOwnSpeakersPlay() {
        let heard = Heard(), store = EqualizerStore(defaults: MemoryDefaults())
        store.attach(heard)
        #expect(heard.separations == [false] && !store.isOnOwnSpeakers)
        store.outputChanged(to: own)
        #expect(heard.separations.last == true && store.isOnOwnSpeakers)
        for other in [jack, SoundOutput(id: "buds", name: "Buds"), SoundOutput(id: "tv", name: "TV"), nil] {
            store.outputChanged(to: other)
            #expect(heard.separations.last == false && !store.isOnOwnSpeakers)
            #expect(store.isSpeakerSeparationEnabled)
            store.outputChanged(to: own)
            #expect(heard.separations.last == true)
        }
    }

    @Test func theSwitchIsOnFromTheStartAndRemembered() throws {
        let defaults = MemoryDefaults()
        // An install from before the switch, with a sound of its own.
        var old = SoundSettings()
        old.boost = 3
        defaults.set(try JSONEncoder().encode(old), forKey: "sound.settings")
        let store = EqualizerStore(defaults: defaults), heard = Heard()
        #expect(store.isSpeakerSeparationEnabled && store.settings.boost == 3)
        store.attach(heard)
        store.outputChanged(to: own)
        store.setSpeakerSeparationEnabled(false)
        #expect(heard.separations.last == false)
        #expect(!EqualizerStore(defaults: defaults).isSpeakerSeparationEnabled)
        store.setSpeakerSeparationEnabled(true)
        #expect(heard.separations.last == true && EqualizerStore(defaults: defaults).isSpeakerSeparationEnabled)
    }

    @Test func neitherAPresetNorAnOutputsSoundNorAResetTouchesIt() throws {
        let store = EqualizerStore(defaults: MemoryDefaults())
        store.setKeepsSoundPerOutput(true)
        store.outputChanged(to: own)
        let preset = store.saveCurrentAsPreset(named: "Mine")
        store.setSpeakerSeparationEnabled(false)
        store.select(preset)
        store.reset()
        store.outputChanged(to: jack)
        store.outputChanged(to: own)
        #expect(!store.isSpeakerSeparationEnabled)
    }

    @Test func comparingLetsTheSongBeHeardAsItWasMade() {
        let heard = Heard(), store = EqualizerStore(defaults: MemoryDefaults())
        store.attach(heard)
        store.outputChanged(to: own)
        store.setComparing(true)
        #expect(heard.separations.last == false)
        store.setComparing(false)
        #expect(heard.separations.last == true)
        store.setComparing(true)
        store.setBoost(2)
        #expect(heard.separations.last == true && !store.isComparing)
    }

    @Test func theAngleFollowsTheScreen() {
        for (width, wanted) in [(290.0, 13.0), (302, 14), (345, 16), (520, 19)] {
            #expect(abs(OwnSpeakers.degrees(screenWidth: width) - wanted) < 0.5)
        }
        #expect(OwnSpeakers.degrees(screenWidth: nil) == 14 && OwnSpeakers.degrees(screenWidth: 0) == 14)
    }

    #if os(macOS)
    @Test func onlyTheInternalSpeakerIsTheMacsOwn() {
        let speaker: UInt32 = 0x6973_706B, headphones: UInt32 = 0x6864_706E
        #expect(SystemAudio.isOwnSpeakers(transport: kAudioDeviceTransportTypeBuiltIn, source: speaker))
        #expect(!SystemAudio.isOwnSpeakers(transport: kAudioDeviceTransportTypeBuiltIn, source: headphones))
        #expect(!SystemAudio.isOwnSpeakers(transport: kAudioDeviceTransportTypeBuiltIn, source: nil))
        for transport in [
            kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeHDMI,
            kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeAirPlay, kAudioDeviceTransportTypeUSB,
            kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
        ] {
            #expect(!SystemAudio.isOwnSpeakers(transport: transport, source: speaker))
        }
    }
    #endif
}
