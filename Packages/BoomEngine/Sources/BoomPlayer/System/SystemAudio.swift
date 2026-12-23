import AVFoundation
import Foundation
#if os(macOS)
import CoreAudio
#endif

/// The app's standing with the system as a music player: it may play in the background and with the ring switch
/// off, it steps aside for calls and alarms, and it stops when headphones are pulled out.
@MainActor
final class SystemAudio {
    /// A call, alarm or another app took the audio (`began`), or gave it back (`shouldResume` says whether to
    /// carry on playing).
    var onInterruption: ((_ began: Bool, _ shouldResume: Bool) -> Void)?
    /// The headphones or speaker that were playing went away.
    var onOutputLost: (() -> Void)?
    /// The sound goes to another device now.
    var onOutputChanged: ((SoundOutput?) -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var isConfigured = false
    #if os(macOS)
    private var watched: AudioObjectID?
    private lazy var sourceChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.onOutputChanged?(self?.output) }
    }
    #endif

    init() {
        #if os(iOS)
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            // 0: another player took the audio; 1: the app was suspended; 2: the microphone was muted; 4: the route went.
            let reason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let type else { return }
                switch type {
                case .began:
                    BoomTrace.note("audio interrupted, reason \(reason.map { String($0) } ?? "-")")
                    self.onInterruption?(true, false)
                case .ended:
                    BoomTrace.note("audio interruption over, resume=\(options.contains(.shouldResume))")
                    self.onInterruption?(false, options.contains(.shouldResume))
                @unknown default: break
                }
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
        ) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated {
                BoomTrace.note("audio route changed, reason \(reason?.rawValue ?? 0)")
                if reason == .oldDeviceUnavailable { self?.onOutputLost?() }
                self?.onOutputChanged?(self?.output)
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isConfigured = false
                self?.activate()
            }
        })
        #elseif os(macOS)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.watchSource()
                self?.onOutputChanged?(self?.output)
            }
        }
        watchSource()
        #endif
    }

    #if os(macOS)
    /// On some Macs the loudspeakers and the headphone jack are one device, which then only says that its source changed.
    private func watchSource() {
        let device = Self.defaultOutputDevice
        guard device != watched else { return }
        var address = Self.dataSource
        if let watched { AudioObjectRemovePropertyListenerBlock(watched, &address, .main, sourceChanged) }
        if let device { AudioObjectAddPropertyListenerBlock(device, &address, .main, sourceChanged) }
        watched = device
    }
    #endif

    /// The device the sound is going to. Nil where the system does not say.
    var output: SoundOutput? {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outputs.first.map {
            SoundOutput(id: $0.uid, name: $0.portName, isOwnSpeakers: outputs.count == 1 && $0.portType == .builtInSpeaker)
        }
        #elseif os(macOS)
        guard let device = Self.defaultOutputDevice, let id = Self.text(kAudioDevicePropertyDeviceUID, of: device),
              let name = Self.text(kAudioObjectPropertyName, of: device)
        else { return nil }
        return SoundOutput(
            id: id, name: name,
            isOwnSpeakers: Self.isOwnSpeakers(
                transport: Self.property(kAudioDevicePropertyTransportType, of: device, as: UInt32(0)),
                source: Self.property(Self.dataSource, of: device, as: UInt32(0))))
        #else
        return nil
        #endif
    }

    /// Where the sound is going and at what rate: "AirPods Pro · 48 kHz". Nil where the system does not say.
    var outputDescription: String? {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        guard let port = session.currentRoute.outputs.first else { return nil }
        return "\(port.portName) · \(String(format: "%g kHz", session.sampleRate / 1000))"
        #elseif os(macOS)
        guard let device = Self.defaultOutputDevice, let name = Self.text(kAudioObjectPropertyName, of: device) else { return nil }
        let rate = Self.property(kAudioDevicePropertyNominalSampleRate, of: device, as: Float64(0)) ?? 0
        return "\(name) · \(String(format: "%g kHz", rate / 1000))"
        #else
        return nil
        #endif
    }

    /// The rate the hardware is running at, in hertz (0 where the system does not say).
    var hardwareSampleRate: Double {
        #if os(iOS)
        return AVAudioSession.sharedInstance().sampleRate
        #elseif os(macOS)
        return Self.defaultOutputDevice.flatMap { Self.property(kAudioDevicePropertyNominalSampleRate, of: $0, as: Float64(0)) } ?? 0
        #else
        return 0
        #endif
    }

    #if os(macOS)
    /// The device the system sends sound to, which is where the audio engine plays.
    private static var defaultOutputDevice: AudioObjectID? {
        let device = property(
            kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject), as: kAudioObjectUnknown)
        return device == kAudioObjectUnknown ? nil : device
    }

    private static let dataSource = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDataSource, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)

    /// The headphone jack is built in, too: only the source tells it from the loudspeakers.
    static func isOwnSpeakers(transport: UInt32?, source: UInt32?) -> Bool {
        let internalSpeaker: UInt32 = 0x6973_706B    // "ispk"
        return transport == kAudioDeviceTransportTypeBuiltIn && source == internalSpeaker
    }

    private static func text(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String? {
        property(selector, of: object, as: Unmanaged<CFString>?.none)??.takeRetainedValue() as String?
    }

    /// One of a CoreAudio object's global properties, read as the type of `initial`. Nil where the system does not say.
    private static func property<T>(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, as initial: T) -> T? {
        property(
            AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain),
            of: object, as: initial)
    }

    private static func property<T>(_ address: AudioObjectPropertyAddress, of object: AudioObjectID, as initial: T) -> T? {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }
    #endif

    /// Tells the system the app is about to play. Cheap to call again.
    func activate() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            if !isConfigured {
                try session.setCategory(.playback, mode: .default, options: [])
                // The streams are 48 kHz. With the hardware at the same rate nothing is resampled on the way out;
                // a device that only runs at another rate (some Bluetooth ones) keeps its own, and the engine's
                // converter then does the work at its best quality (see `AudioOutput`).
                try? session.setPreferredSampleRate(48_000)
                isConfigured = true
            }
            try session.setActive(true)
        } catch {
            BoomTrace.note("audio session could not be activated: \(error.localizedDescription)")
            isConfigured = false
        }
        #endif
    }
}
