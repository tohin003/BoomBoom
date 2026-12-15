import AppKit
import BoomDesign
import SwiftUI

/// The notch's settings, kept in `UserDefaults.standard`. The notch follows changes at once.
public enum NotchSettings {
    /// Bool, default true: the light around the notch. The island opens either way.
    public static let lightingKey = "notch.lighting"
    /// Double 0...1, default 0.6: how bright the light is.
    public static let intensityKey = "notch.intensity"

    public static let defaultLighting = true
    public static let defaultIntensity = 0.6

    static func isLightingOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: lightingKey) as? Bool ?? defaultLighting
    }

    static func intensity(in defaults: UserDefaults) -> Double {
        let value = defaults.object(forKey: intensityKey) as? Double ?? defaultIntensity
        return value.isFinite ? min(max(value, 0), 1) : defaultIntensity
    }
}

/// Whether a screen with a notch is connected now, following screens as they come and go. Without one (a Mac with
/// no notch, or a closed MacBook on another display) the notch's controls would change nothing.
@MainActor
@Observable
final class NotchPresence {
    static let shared = NotchPresence()

    private(set) var hasNotch = NotchGeometry.current() != nil
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hasNotch = NotchGeometry.current() != nil }
        }
    }
}

/// The notch's rows for a Settings form: the light on or off, and how bright it is. Disabled, with a line saying
/// why, while no screen has a notch.
public struct NotchSettingsRows: View {
    @AppStorage(NotchSettings.lightingKey) private var isLightingOn = NotchSettings.defaultLighting
    @AppStorage(NotchSettings.intensityKey) private var intensity = NotchSettings.defaultIntensity

    public init() {}

    public var body: some View {
        let hasNotch = NotchPresence.shared.hasNotch
        // One label of a title over its note, in the fonts of the Settings rows around it.
        Toggle(isOn: $isLightingOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Notch lighting")
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(BoomColor.textPrimary)
                Text("A soft light around the notch that follows the beat and the cover's colours.")
                    .font(BoomFont.itemSubtitle)
                    .foregroundStyle(BoomColor.textSecondary)
            }
        }
        .tint(BoomColor.accent)
        .disabled(!hasNotch)
        Slider(value: $intensity, in: 0...1) {
            Text("Intensity")
                .font(BoomFont.itemTitle)
                .foregroundStyle(BoomColor.textPrimary)
        } minimumValueLabel: {
            Image(systemName: "sun.min").accessibilityLabel("Dimmer")
        } maximumValueLabel: {
            Image(systemName: "sun.max").accessibilityLabel("Brighter")
        }
        .disabled(!isLightingOn || !hasNotch)
        .accessibilityValue("\(Int((intensity * 100).rounded())) percent")
        if !hasNotch {
            Text("No screen connected now has a notch.")
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
        }
    }
}
