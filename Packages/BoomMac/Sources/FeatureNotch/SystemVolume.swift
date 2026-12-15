import AudioToolbox
import CoreAudio
import Foundation

/// How loud the Mac plays: the output device's volume (its menu bar slider), 0 while muted. Follows changes and a
/// change of output device while started. A device without a volume control counts as full volume.
@MainActor
final class SystemVolume {
    private(set) var level: Float = 1

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static var defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private static let volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    private static let muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    /// Safe to call again.
    func start() {
        guard defaultDeviceListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { @Sendable [weak self] _, _ in
            MainActor.assumeIsolated { self?.bindDefaultDevice() }
        }
        defaultDeviceListener = listener
        AudioObjectAddPropertyListenerBlock(Self.system, &Self.defaultDeviceAddress, .main, listener)
        bindDefaultDevice()
    }

    func stop() {
        if let listener = defaultDeviceListener {
            AudioObjectRemovePropertyListenerBlock(Self.system, &Self.defaultDeviceAddress, .main, listener)
        }
        defaultDeviceListener = nil
        unbindDevice()
    }

    private func bindDefaultDevice() {
        unbindDevice()
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var found = AudioObjectID(kAudioObjectUnknown)
        let status = AudioObjectGetPropertyData(Self.system, &Self.defaultDeviceAddress, 0, nil, &size, &found)
        device = status == noErr ? found : AudioObjectID(kAudioObjectUnknown)
        if device != kAudioObjectUnknown {
            let listener: AudioObjectPropertyListenerBlock = { @Sendable [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            deviceListener = listener
            for var address in [Self.volumeAddress, Self.muteAddress] where AudioObjectHasProperty(device, &address) {
                AudioObjectAddPropertyListenerBlock(device, &address, .main, listener)
            }
        }
        refresh()
    }

    private func unbindDevice() {
        if let listener = deviceListener, device != kAudioObjectUnknown {
            for var address in [Self.volumeAddress, Self.muteAddress] where AudioObjectHasProperty(device, &address) {
                AudioObjectRemovePropertyListenerBlock(device, &address, .main, listener)
            }
        }
        deviceListener = nil
        device = AudioObjectID(kAudioObjectUnknown)
    }

    private func refresh() {
        let volume = read(Self.volumeAddress, as: Float32(1)) ?? 1
        let muted = read(Self.muteAddress, as: UInt32(0)) ?? 0
        level = muted != 0 ? 0 : min(max(volume, 0), 1)
    }

    /// One of the device's properties, read as the type of `initial`. Nil where the device has no such property.
    private func read<Value>(_ address: AudioObjectPropertyAddress, as initial: Value) -> Value? {
        let device = device
        var address = address
        guard device != kAudioObjectUnknown, AudioObjectHasProperty(device, &address) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }
}
