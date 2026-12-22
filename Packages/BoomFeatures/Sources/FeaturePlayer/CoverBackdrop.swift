import BoomDesign
import BoomModels
import SwiftUI

/// The playing cover's colours. The bar that is always up works them out as each song starts and they are kept until
/// the next one, so the full player has them in the first frame it is seen.
@MainActor
@Observable
final class CoverColors {
    static let shared = CoverColors()

    private(set) var palette = CoverPalette.fallback
    /// The cover `palette` is of; nil while it is the stand-in for a missing one.
    @ObservationIgnored private var artwork: Artwork?

    /// Call it from a task that ends when the song changes: a slow answer for an earlier cover is then dropped.
    func load(_ artwork: Artwork?) async {
        guard artwork == nil || artwork != self.artwork else { return }
        var image: PlatformImage?
        if let url = artwork?.url(pixelWidth: 96) { image = try? await ImagePipeline.shared.image(for: url) }
        guard !Task.isCancelled else { return }
        #if canImport(UIKit)
        let picture = image?.cgImage
        #else
        let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
        // A cover that fails to load must not leave the song before's colours behind.
        self.artwork = picture == nil ? nil : artwork
        palette = picture.map(CoverPalette.extract(from:)) ?? .fallback
    }
}

/// The cover's colours as a soft mesh that drifts slowly behind the full player, each dark enough for the grey text on it.
/// Still with Reduce Motion on, and while it cannot be seen.
struct CoverBackdrop: View {
    var body: some View {
        let palette = CoverColors.shared.palette
        ZStack {
            CoverMesh(colors: Self.tones(palette).map { Color(cgColor: $0.cgColor) })
                .id(palette)
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: 1.2), value: palette)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// The most light (WCAG luminance) each of the mesh's nine colours may have, row by row: darker towards the foot,
    /// where the controls are. White at 70% keeps 4.5:1 up to 0.09, and at 60% (the lyrics' other lines) up to 0.06.
    static let mostLight = [0.07, 0.06, 0.07, 0.055, 0.05, 0.055, 0.03, 0.025, 0.03]

    /// The palette's first three colours spread over the mesh. Without a cover, greys: yellow means "on".
    static func tones(_ palette: CoverPalette) -> [CoverPalette.Swatch] {
        let grey = CoverPalette.Swatch(red: 0.5, green: 0.5, blue: 0.53)
        let colors = palette.isFallback ? [grey] : palette.colors
        let a = colors[0], b = colors[1 % colors.count], c = colors[2 % colors.count]
        return zip([a, b, a, b, c, a, c, a, b], mostLight).map { darkened($0, to: $1) }
    }

    /// The colour with its hue kept and no more light than `most`.
    private static func darkened(_ swatch: CoverPalette.Swatch, to most: Double) -> CoverPalette.Swatch {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func encoded(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        let red = linear(swatch.red), green = linear(swatch.green), blue = linear(swatch.blue)
        let share = min(1, most / max(0.2126 * red + 0.7152 * green + 0.0722 * blue, 0.0001))
        return CoverPalette.Swatch(
            red: encoded(red * share), green: encoded(green * share), blue: encoded(blue * share))
    }
}

private struct CoverMesh: View {
    let colors: [Color]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isOnScreen) private var isOnScreen
    @Environment(\.scenePhase) private var scenePhase
    /// The moment the mesh is drawn for, moved on by `drift`.
    @State private var time = Date.timeIntervalSinceReferenceDate

    /// Steps a second. The drift is so slow that no pixel changes by more than 2/255 from one step to the next, as
    /// at 30.
    private static let stepsPerSecond = 15.0

    /// The mesh is drawn this many times smaller than the window and scaled up: a gradient this smooth looks the same
    /// (within 2 levels a channel), and drawn full size it took about 50 MB.
    private static let shrink: CGFloat = 8

    /// The Mac's window goes on playing its part behind another app; an iPhone's screen only while the app is in front.
    private var isSeen: Bool {
        #if os(macOS)
        isOnScreen
        #else
        scenePhase == .active
        #endif
    }

    var body: some View {
        GeometryReader { geometry in
            MeshGradient(
                width: 3, height: 3, points: Self.points(at: time), colors: colors, background: BoomColor.background)
                // A point more on every side: its last row and column are soft, and let what is behind show through.
                .frame(
                    width: (geometry.size.width / Self.shrink).rounded(.up) + 2,
                    height: (geometry.size.height / Self.shrink).rounded(.up) + 2)
                .drawingGroup()
                .scaleEffect(Self.shrink, anchor: .topLeading)
                .offset(x: -Self.shrink, y: -Self.shrink)
        }
        .clipped()
        // Not a timeline view: one wakes the whole window at the display's rate however few steps it asks for,
        // which cost a sixth of a core; a sleeping task wakes only for its steps.
        .task(id: reduceMotion || !isSeen) { await drift() }
    }

    private func drift() async {
        guard !reduceMotion, isSeen else { return }
        while !Task.isCancelled {
            time = Date.timeIntervalSinceReferenceDate
            try? await Task.sleep(for: .seconds(1 / Self.stepsPerSecond))
        }
    }

    /// The mesh's nine points: corners fixed, edge points sliding along their edge, the middle wandering. Each moves
    /// on its own slow period (about 30 to 60 seconds), so the pattern never visibly repeats.
    private static func points(at time: TimeInterval) -> [SIMD2<Float>] {
        func wave(_ period: Double, _ phase: Double) -> Float { Float(sin(2 * .pi * time / period + phase)) }
        return [
            [0, 0], [0.5 + 0.22 * wave(37, 0), 0], [1, 0],
            [0, 0.5 + 0.22 * wave(43, 1.3)], [0.5 + 0.2 * wave(31, 2.1), 0.5 + 0.2 * wave(53, 0.4)],
            [1, 0.5 + 0.22 * wave(47, 2.8)],
            [0, 1], [0.5 + 0.22 * wave(59, 1.7), 1], [1, 1],
        ]
    }
}
