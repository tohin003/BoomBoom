import AppKit
import BoomDesign
import SwiftUI

/// The light's settings, kept in `UserDefaults.standard`. The light follows changes at once.
public enum NotchSettings {
    /// Bool, default true: the light along the top of the screen. The island opens either way.
    public static let lightingKey = "notch.lighting"
    /// Double 0...1, default 0.6: how bright the light is.
    public static let intensityKey = "notch.intensity"

    public static let defaultLighting = true
    public static let defaultIntensity = 0.6

    /// What the light's section in Settings is called.
    @MainActor public static var sectionTitle: String { NotchPresence.shared.hasNotch ? "Notch" : "Screen edge" }

    static func isLightingOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: lightingKey) as? Bool ?? defaultLighting
    }

    static func intensity(in defaults: UserDefaults) -> Double {
        let value = defaults.object(forKey: intensityKey) as? Double ?? defaultIntensity
        return value.isFinite ? min(max(value, 0), 1) : defaultIntensity
    }
}

/// Whether the light goes round a notch, as the notch's controller last found it: what the light's controls call it.
@MainActor
@Observable
final class NotchPresence {
    static let shared = NotchPresence()

    var hasNotch = NotchGeometry.current() != nil
    var lightingTitle: String { hasNotch ? "Notch lighting" : "Screen edge lighting" }
}

/// The light's rows for a Settings form: on or off, and how bright it is.
public struct NotchSettingsRows: View {
    @AppStorage(NotchSettings.lightingKey) private var isLightingOn = NotchSettings.defaultLighting
    @AppStorage(NotchSettings.intensityKey) private var intensity = NotchSettings.defaultIntensity

    public init() {}

    public var body: some View {
        let presence = NotchPresence.shared
        // One label of a title over its note, in the fonts of the Settings rows around it.
        Toggle(isOn: $isLightingOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(presence.lightingTitle)
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(BoomColor.textPrimary)
                Text(presence.hasNotch
                    ? "A soft light round the notch and along the top of the screen that follows the song, in the cover's colours."
                    : "A soft light along the top of the screen that follows the song, in the cover's colours.")
                    .font(BoomFont.itemSubtitle)
                    .foregroundStyle(BoomColor.textSecondary)
            }
        }
        .tint(BoomColor.accent)
        Slider(value: $intensity, in: 0...1) {
            Text("Intensity")
                .font(BoomFont.itemTitle)
                .foregroundStyle(BoomColor.textPrimary)
        } minimumValueLabel: {
            Image(systemName: "sun.min").accessibilityLabel("Dimmer")
        } maximumValueLabel: {
            Image(systemName: "sun.max").accessibilityLabel("Brighter")
        }
        .disabled(!isLightingOn)
        .accessibilityValue("\(Int((intensity * 100).rounded())) percent")
    }
}
