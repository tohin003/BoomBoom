import CBoomAudio
import Foundation

/// Which equaliser shapes the sound: the ten sliders, or the points. Each keeps its settings while the other is in use.
public enum EqualizerMode: String, Codable, Sendable, CaseIterable {
    case graphic, parametric
}

/// One point of the parametric equaliser. Its values are always within their ranges: what is set beyond one is brought
/// into it, and what is no number is not taken.
public struct EqualizerPoint: Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case bell, lowShelf, highShelf
        /// Takes away what lies below its frequency.
        case lowCut
        /// Takes away what lies above its frequency.
        case highCut
        case notch

        /// Cuts and notches have no gain.
        public var hasGain: Bool { self == .bell || self == .lowShelf || self == .highShelf }

        var raw: BoomPointKind {
            switch self {
            case .bell: BoomPointBell
            case .lowShelf: BoomPointLowShelf
            case .highShelf: BoomPointHighShelf
            case .lowCut: BoomPointLowCut
            case .highCut: BoomPointHighCut
            case .notch: BoomPointNotch
            }
        }
    }

    /// How many points there can be.
    public static let limit = Int(BOOM_DSP_POINTS)
    /// Hertz.
    public static let frequencyRange: ClosedRange<Double> = 20...20_000
    /// Decibels.
    public static let gainRange: ClosedRange<Float> = -18...18
    public static let qRange: ClosedRange<Float> = 0.1...12

    public let id: UUID
    public var kind: Kind
    public var isEnabled: Bool
    public var frequency: Double {
        didSet { frequency = Self.within(frequency, Self.frequencyRange, otherwise: oldValue) }
    }
    /// Without effect on a kind that has no gain.
    public var gain: Float {
        didSet { gain = Self.within(gain, Self.gainRange, otherwise: oldValue) }
    }
    /// How sharp it is: small is wide, large is narrow.
    public var q: Float {
        didSet { q = Self.within(q, Self.qRange, otherwise: oldValue) }
    }

    public init(
        id: UUID = UUID(), kind: Kind = .bell, frequency: Double = 1000, gain: Float = 0, q: Float = 1, isEnabled: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.isEnabled = isEnabled
        self.frequency = Self.within(frequency, Self.frequencyRange, otherwise: 1000)
        self.gain = Self.within(gain, Self.gainRange, otherwise: 0)
        self.q = Self.within(q, Self.qRange, otherwise: 1)
    }

    /// At most `limit` points, each with an id of its own.
    public static func usable(_ points: [EqualizerPoint]) -> [EqualizerPoint] {
        var seen = Set<UUID>()
        return Array(points.filter { seen.insert($0.id).inserted }.prefix(limit))
    }

    private static func within<Value: BinaryFloatingPoint>(
        _ value: Value, _ range: ClosedRange<Value>, otherwise: Value
    ) -> Value {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : otherwise
    }

    var raw: BoomPoint {
        let bytes = id.uuid
        let halves = withUnsafeBytes(of: bytes) { $0.loadUnaligned(as: (UInt64, UInt64).self) }
        return BoomPoint(
            id: halves.0 ^ halves.1, kind: kind.raw, enabled: isEnabled, frequency: frequency, gain_db: Double(gain), q: Double(q))
    }
}

extension EqualizerPoint: Codable {
    private enum CodingKeys: String, CodingKey { case id, kind, isEnabled, frequency, gain, q }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id), kind: try values.decode(Kind.self, forKey: .kind),
            frequency: try values.decode(Double.self, forKey: .frequency), gain: try values.decode(Float.self, forKey: .gain),
            q: try values.decode(Float.self, forKey: .q), isEnabled: try values.decode(Bool.self, forKey: .isEnabled))
    }
}
