import Foundation

/// A device the sound can go to: this Mac's speakers, the AirPods.
public struct SoundOutput: Hashable, Sendable {
    /// The system's name for it, the same every time it is connected. For the app's own preferences only: never for a log.
    public let id: String
    public let name: String
    /// The loudspeakers built into this device: not its headphone jack, and nothing plugged in or wireless.
    public let isOwnSpeakers: Bool

    public init(id: String, name: String, isOwnSpeakers: Bool = false) {
        self.id = id
        self.name = name
        self.isOwnSpeakers = isOwnSpeakers
    }
}

/// The sounds kept for the outputs used last. Each has an entry of its own in the preferences, so that moving a slider
/// writes one of them and not all.
struct OutputSounds {
    struct Sound: Codable {
        var settings: SoundSettings
        var presetID: String?
    }

    static let limit = 20
    private static let order = "sound.outputs"
    private static func entry(_ id: String) -> String { "sound.output.\(id)" }

    let defaults: UserDefaults

    func sound(for output: SoundOutput) -> Sound? {
        guard let sound = defaults.data(forKey: Self.entry(output.id)).flatMap({ try? JSONDecoder().decode(Sound.self, from: $0) }),
              sound.settings.gains.count == EqualizerStore.bands.count
        else { return nil }
        return sound
    }

    /// Keeps the sound and puts the output first; the ones used longest ago make room.
    func keep(_ sound: Sound, for output: SoundOutput) {
        guard let data = try? JSONEncoder().encode(sound) else { return }
        defaults.set(data, forKey: Self.entry(output.id))
        let known = defaults.stringArray(forKey: Self.order) ?? []
        guard known.first != output.id else { return }
        let order = [output.id] + known.filter { $0 != output.id }
        for id in order.dropFirst(Self.limit) { defaults.removeObject(forKey: Self.entry(id)) }
        defaults.set(Array(order.prefix(Self.limit)), forKey: Self.order)
    }
}
