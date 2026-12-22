import BoomDesign
import BoomModels
import SwiftUI

/// A mood or a genre: a tile in its own colour with its name at the foot, which opens its page.
struct MoodTile: View {
    let chip: Chip

    var body: some View {
        if let endpoint = chip.endpoint {
            NavigationLink(value: BrowseRoute.page(endpoint)) { label }
                .buttonStyle(PressButtonStyle())
                .accessibilityIdentifier("mood.tile")
        } else {
            label
        }
    }

    private var label: some View {
        let tint = MoodTint(hex: chip.colorHex ?? 0x777777)
        return Text(chip.title)
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 76, maxHeight: .infinity, alignment: .bottomLeading)
            .background(
                LinearGradient(colors: [tint.color(1), tint.color(0.62)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// A mood's colour as the service gives it, darkened as far as white text needs to read on it (4.5 : 1).
struct MoodTint {
    /// Linear light, 0...1.
    let red: Double
    let green: Double
    let blue: Double

    init(hex: UInt32) {
        func linear(_ shift: UInt32) -> Double {
            let value = Double((hex >> shift) & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let parts = (linear(16), linear(8), linear(0))
        let luminance = 0.2126 * parts.0 + 0.7152 * parts.1 + 0.0722 * parts.2
        // White is 1.05 / (luminance + 0.05) times as light: 4.6 at 0.178.
        let scale = luminance > 0.178 ? 0.178 / luminance : 1
        red = parts.0 * scale
        green = parts.1 * scale
        blue = parts.2 * scale
    }

    var whiteContrast: Double { 1.05 / (0.2126 * red + 0.7152 * green + 0.0722 * blue + 0.05) }

    /// The colour, or a part of its light.
    func color(_ share: Double) -> Color {
        Color(.sRGBLinear, red: red * share, green: green * share, blue: blue * share)
    }
}
