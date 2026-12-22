import AppKit
import BoomDesign
@_spi(Demo) import FeatureNotch
import ScreenCaptureKit

/// The scripted pictures (`--shots <folder>`): moments of a written song, held still while they are captured. Only the
/// demo's own windows are captured, with what is brighter than white, and measured: see the lines it prints.
extension Demo {
    func takeShots(in folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stage = Stage(notch: notch)
        // The pointer may happen to rest on the notch.
        notch.setHovering(false)
        do {
            let camera = try Camera(demo: self)
            if let only = options.only {
                try await film(only, stage, camera, in: folder)
                notch.script = nil
                return
            }
            try await measure(stage, camera)
            if let width = options.noNotch {
                try await portraitsWithoutNotch(stage, width: width, in: folder)
            } else {
                try await portraits(stage, camera, in: folder)
            }
            try await contrasts(stage, camera, in: folder)
        } catch {
            print("the pictures failed: \(error)")
        }
        notch.script = nil
    }

    /// Moving pictures, `step` seconds apart, on a dark desktop and a light one; or the titles' contrast at the strongest swells.
    private func film(_ part: String, _ stage: Stage, _ camera: Camera, in folder: URL) async throws {
        setIntensity(part == "titles" ? 1 : 0.6)
        notch.scriptedPalette = Self.palettes[part == "chorus" ? 1 : 2].1
        let (count, step, grounds) = switch part {
        case "kick": (12, 0.7 / 11, [false, true])
        case "chorus": (16, 0.125, [false])
        case "voice": (12, 0.15, [false])
        default: (0, 0, [])
        }
        for isLight in grounds {
            paintBackdrop(isLight: isLight, titles: true)
            switch part {
            case "kick": await stage.strike(DemoSong.steady(.chorus))
            case "chorus": await stage.play { DemoSong.moment(at: 34 + $0, beat: 0.5) }
            default:
                await stage.play { time in
                    var moment = DemoSong.moment(at: 23 + time, beat: 0.5)
                    (moment.kick, moment.snare, moment.hat) = (0, 0, 0)
                    return moment
                }
            }
            for index in 0..<count {
                await stage.age(Double(index) * step)
                try await camera.take().save(to: folder.appending(path: String(format: "\(part)-\(isLight ? "light" : "dark")-%02d.png", index)))
            }
        }
        if part == "titles" { try await contrasts(stage, camera, in: folder, of: [Self.palettes[3], Self.primaries[1]]) }
    }

    private func setIntensity(_ value: Double) {
        UserDefaults.standard.register(defaults: ["notch.intensity": value])
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
    }

    /// The table: light and reach at three intensities in five moments; then the edge from the notch to the corner.
    private func measure(_ stage: Stage, _ camera: Camera) async throws {
        paintBackdrop(isLight: false, titles: false)
        await stage.hold(DemoSong.steady(.silence))
        let ground = try await camera.take(withoutLight: true)
        print("intensity  moment       light   below   along  brightest")
        for intensity in [0.3, 0.6, 1.0] {
            setIntensity(intensity)
            for part in DemoSong.Part.allCases {
                await stage.hold(DemoSong.steady(part))
                camera.read(try await camera.take(), over: ground).report("\(intensity)        \(part.rawValue)")
            }
            await stage.strike(DemoSong.steady(.chorus))
            await stage.age(0.05)
            camera.read(try await camera.take(), over: ground).report("\(intensity)        chorus, kick")
        }
        var flat = DemoSong.steady(.chorus)
        flat.tones = flat.tones.map { _ in 0.8 }
        // One colour: the step to another is not a step in the light.
        notch.scriptedPalette = CoverPalette(colors: [Self.swatch(0x3D7BFF), Self.swatch(0x3D7BFF)], shares: [0.5, 0.5])
        for (name, voice, level) in [("loud", 0.75, 0.95), ("quiet", 0, 0.4)] {
            flat.voice = voice
            flat.level = level
            await stage.hold(flat)
            print("the edge, flat tones, \(name): " + camera.edge(try await camera.take(), over: ground))
        }
        notch.scriptedPalette = nil
    }

    private func portraits(_ stage: Stage, _ camera: Camera, in folder: URL) async throws {
        func save(_ name: String) async throws { try await camera.take().save(to: folder.appending(path: name + ".png")) }
        setIntensity(1)
        paintBackdrop(isLight: false, titles: true)
        for (index, part) in DemoSong.Part.allCases.enumerated() {
            await stage.hold(DemoSong.steady(part))
            try await save("moment-\(index)-\(part.rawValue)")
        }
        await stage.strike(DemoSong.steady(.chorus))
        for step in 0..<12 {
            await stage.age(Double(step) * 0.0636)
            try await save(String(format: "kick-%03d", Int(Double(step) * 63.6)))
            if step == 1 { try await save("moment-4-chorus-kick") }
        }
        for (index, voice) in [0, 0.3, 0.6, 0.9, 0.5, 0.1].enumerated() {
            var moment = DemoSong.steady(.voice)
            moment.voice = voice
            await stage.hold(moment)
            try await save("voice-\(index)-\(Int(voice * 100))")
        }
        for (name, palette) in Self.palettes {
            notch.scriptedPalette = palette
            await stage.hold(DemoSong.steady(.chorus))
            try await save("cover-\(name)")
        }
        try await shares(stage, camera)
    }

    /// The five moments. A screen wider than this one is taken in two parts, a corner each, and put together.
    private func portraitsWithoutNotch(_ stage: Stage, width: Double, in folder: URL) async throws {
        setIntensity(1)
        paintBackdrop(isLight: false, titles: false)
        let isWide = width > (NSScreen.screens.first?.frame.width ?? 0)
        var parts: [[Camera.Picture]] = []
        for atRight in isWide ? [false, true] : [true] {
            if isWide {
                pretendScreen(width: width, atRight: atRight)
                try await Task.sleep(for: .seconds(0.5))
            }
            let camera = try Camera(demo: self)
            var pictures: [Camera.Picture] = []
            for part in DemoSong.Part.allCases {
                await stage.hold(DemoSong.steady(part))
                pictures.append(try await camera.take())
            }
            await stage.strike(DemoSong.steady(.chorus))
            await stage.age(0.033)
            pictures.append(try await camera.take())
            parts.append(pictures)
        }
        for (index, name) in ["silence", "quiet", "voice", "chorus", "chorus-kick"].enumerated() {
            let whole = isWide ? parts[0][index].continued(by: parts[1][index], width: Int(width) * 2) : parts[0][index]
            try whole.save(to: folder.appending(path: "moment-\(index)-\(name).png"))
        }
    }

    /// The hardest covers for the titles: the brightest and the darkest colours, at the loudest.
    private func contrasts(
        _ stage: Stage, _ camera: Camera, in folder: URL, of covers: [(String, CoverPalette)] = palettes + primaries
    ) async throws {
        setIntensity(1)
        for (name, palette) in covers {
            notch.scriptedPalette = palette
            var lines: [String] = []
            for isLight in [false, true] {
                paintBackdrop(isLight: isLight, titles: true)
                await stage.hold(DemoSong.steady(.chorus))
                let ground = try await camera.take(withoutLight: true)
                var loudest = DemoSong.steady(.chorus)
                (loudest.level, loudest.voice, loudest.snare) = (1, 1, 1)
                loudest.tones = loudest.tones.map { _ in 1 }
                await stage.strike(loudest)
                await stage.age(0.033)
                let picture = try await camera.take()
                if name == "70-20-10" || name == "white" {
                    try picture.save(to: folder.appending(path: "desktop-\(isLight ? "light" : "dark")-\(name).png"))
                }
                lines.append(String(format: "%.1f:1", camera.contrast(picture, over: ground, isLight: isLight)))
            }
            print("least contrast of a title, \(name): dark desktop \(lines[0]), light \(lines[1])")
        }
    }

    /// How much of the light each colour of a 70/20/10 cover holds, as the colours drift.
    private func shares(_ stage: Stage, _ camera: Camera) async throws {
        paintBackdrop(isLight: false, titles: false)
        notch.scriptedPalette = Self.palettes[1].1
        for _ in 0..<3 { await stage.hold(DemoSong.steady(.chorus)) }
        let ground = try await camera.take(withoutLight: true)
        for part in [DemoSong.Part.quiet, .voice, .chorus] {
            for drift in [0, 0.25, 0.5, 0.75] {
                await stage.hold(DemoSong.steady(part), drift: drift)
                let shares = camera.shares(try await camera.take(), over: ground, of: Self.palettes[1].1)
                print("70/20/10, \(part.rawValue), drift \(drift): "
                    + shares.map { String(format: "%.0f", $0 * 100) }.joined(separator: " / "))
            }
        }
    }

    private static func swatch(_ hex: UInt32) -> CoverPalette.Swatch {
        .init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    private static let palettes = [
        ("one", CoverPalette(colors: [swatch(0x3D7BFF), swatch(0x9DBDFF)], shares: [0.8, 0.2])),
        ("70-20-10", CoverPalette(colors: [swatch(0xFF3B30), swatch(0x2F9BFF), swatch(0x3BE07A)], shares: [0.7, 0.2, 0.1])),
        ("five", CoverPalette(
            colors: [swatch(0xFF4FA3), swatch(0xFFA22E), swatch(0x35C8FF), swatch(0x8B6BFF), swatch(0x4FE08A)],
            shares: [0.32, 0.24, 0.18, 0.15, 0.11])),
        ("white", CoverPalette(colors: [swatch(0xFAF7F0), swatch(0xDDE3EC)], shares: [0.6, 0.4])),
    ]
    private static let primaries = [0xFF0000, 0x00FF00, 0x0000FF, 0xFFE000].map { (hex: UInt32) in
        (String(format: "%06X", hex), CoverPalette(colors: [swatch(hex), swatch(hex)], shares: [0.5, 0.5]))
    }
}

/// The moment the light draws while pictures are taken. Its clock goes on by one step with each picture the light
/// draws, up to the moment wanted, and then stands still.
@MainActor
private final class Stage {
    private let notch: NotchController
    private var moment = NotchController.Scripted(time: 0)
    private var now = 0.0, goal = 0.0, step = 0.1
    private var struck = Double.infinity
    /// A song that plays from `struck` on, in place of the moment and its kick.
    private var song: ((Double) -> NotchController.Scripted)?
    /// The colours' drift takes this long there and back (`LightStrip.drift`).
    private static let drift = 46.0

    init(notch: NotchController) {
        self.notch = notch
        notch.script = { [unowned self] in self.next() }
    }

    private func next() -> NotchController.Scripted {
        now = min(now + step, goal)
        if let song, struck.isFinite {
            var moment = song(now - struck)
            moment.time = now
            return moment
        }
        moment.time = now
        moment.kick = now >= struck ? exp(-(now - struck) / 0.12) : 0
        return moment
    }

    private func arrive() async {
        while now < goal { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(70))
    }

    /// The moment without a kick, once everything has glided there.
    func hold(_ moment: NotchController.Scripted, drift: Double = 0) async {
        self.moment = moment
        song = nil
        struck = .infinity
        now = ((now / Self.drift).rounded(.up) + 1 + drift) * Self.drift - 1.5
        (goal, step) = (now + 1.5, 0.1)
        await arrive()
    }

    /// The moment, with a kick at its end.
    func strike(_ moment: NotchController.Scripted) async {
        await hold(moment)
        struck = goal + 0.001
    }

    /// The song, two seconds after it began, so that all it set in motion is under way.
    func play(_ song: @escaping (Double) -> NotchController.Scripted) async {
        await strike(song(-2))
        self.song = { song($0 - 2) }
        await age(2)
        struck += 2
        self.song = song
    }

    /// `age` seconds after the kick, or into the song.
    func age(_ age: Double) async {
        (goal, step) = (struck + age, 1 / 60)
        await arrive()
    }
}

/// How much light one picture holds, against the bare backdrop. White is 1, so light can be above it.
private struct Reading {
    /// The sum over every square point outside the notch.
    var light: Double
    /// How far, in points, it can be seen: straight down from the notch (2 % of white), and along the edge (1 %).
    var below: Double
    var along: Double
    var brightest: Double

    func report(_ name: String) {
        print(name.padding(toLength: 22, withPad: " ", startingAt: 0)
            + String(format: "%7.0f  %6.1f  %6.0f  %9.2f", light, below, along, brightest))
    }
}

/// Captures the demo's own windows around the notch, in linear light.
@MainActor
private final class Camera {
    struct Picture {
        var width: Int, height: Int
        /// Red, green, blue, alpha.
        var pixels: [Float]
        subscript(x: Int, y: Int) -> SIMD3<Double> {
            let at = (y * width + x) * 4
            return SIMD3(Double(pixels[at]), Double(pixels[at + 1]), Double(pixels[at + 2]))
        }

        /// This picture, and right of it what `right`, whose right edge lies `width` pixels from this one's left, adds.
        func continued(by right: Picture, width: Int) -> Picture {
            var whole = Picture(width: width, height: height, pixels: [])
            whole.pixels.reserveCapacity(width * height * 4)
            for y in 0..<height {
                whole.pixels += pixels[(y * self.width * 4)..<((y + 1) * self.width * 4)]
                whole.pixels += right.pixels[((y + 1) * right.width - (width - self.width)) * 4..<((y + 1) * right.width * 4)]
            }
            return whole
        }

        /// As a picture for looking at: what is brighter than white is shown as white.
        func save(to url: URL) throws {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for index in 0..<(width * height) {
                for channel in 0..<3 {
                    let c = Double(min(max(pixels[index * 4 + channel], 0), 1))
                    bytes[index * 4 + channel] = UInt8((c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055) * 255)
                }
            }
            let image = bytes.withUnsafeMutableBytes { buffer in
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
            }
            guard let image else { return }
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    private let demo: Demo
    private let display: CGDirectDisplayID
    private var content: SCShareableContent?
    private let area: CGRect
    private let scale = 2
    /// The notch in the picture, in points from the top left; no height without one.
    private let notch: CGRect

    init(demo: Demo) throws {
        self.demo = demo
        guard let screen = NSScreen.screens.first, let frame = demo.notch.lightFrame,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { throw CancellationError() }
        display = id
        area = CGRect(x: max(frame.minX, screen.frame.minX), y: 0, width: min(frame.width, screen.frame.width), height: 120)
        let real = demo.notch.windows.island?.frame
        notch = CGRect(x: (real?.minX ?? frame.midX) - area.minX, y: 0, width: real?.width ?? 0, height: real?.height ?? 0)
    }

    func take(withoutLight: Bool = false) async throws -> Picture {
        let ours = [demo.backdrop, demo.notch.windows.island, withoutLight ? nil : demo.notch.windows.light]
            .compactMap { $0?.windowNumber }
        // Asking for the list of windows takes a second; it changes only when the light is made anew.
        if !ours.allSatisfy({ number in content?.windows.contains { Int($0.windowID) == number } ?? false }) {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        guard let content, let display = content.displays.first(where: { $0.displayID == display })
        else { throw CancellationError() }
        let filter = SCContentFilter(display: display, including: content.windows.filter { ours.contains(Int($0.windowID)) })
        let settings = SCStreamConfiguration(preset: .captureHDRScreenshotLocalDisplay)
        settings.sourceRect = area
        settings.width = Int(area.width) * scale
        settings.height = Int(area.height) * scale
        settings.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings)
        var picture = Picture(width: image.width, height: image.height, pixels: [])
        picture.pixels = [Float](unsafeUninitializedCapacity: image.width * image.height * 4) { buffer, count in
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 32,
                bytesPerRow: image.width * 16, space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            count = image.width * image.height * 4
        }
        return picture
    }

    /// The mean light in a box of points.
    private func light(_ picture: Picture, over ground: Picture, x: Double, y: Double, width: Double, height: Double) -> Double {
        var sum = 0.0, count = 0.0
        for row in Int(y * 2)..<min(Int((y + height) * 2), picture.height) {
            for column in max(Int(x * 2), 0)..<min(Int((x + width) * 2), picture.width) {
                sum += (picture[column, row] - ground[column, row]).sum() / 3
                count += 1
            }
        }
        return count > 0 ? sum / count : 0
    }

    private var hole: CGRect {
        notch.height > 0 ? CGRect(x: notch.minX - 1, y: 0, width: notch.width + 2, height: notch.height + 1) : .null
    }

    func read(_ picture: Picture, over ground: Picture) -> Reading {
        var reading = Reading(light: 0, below: 0, along: 0, brightest: 0)
        for y in 0..<picture.height {
            for x in 0..<picture.width where !hole.contains(CGPoint(x: Double(x) / 2, y: Double(y) / 2)) {
                reading.light += (picture[x, y] - ground[x, y]).sum() / 3 / Double(scale * scale)
                reading.brightest = max(reading.brightest, picture[x, y].max())
            }
        }
        for y in stride(from: notch.height, to: area.height, by: 0.5)
            where light(picture, over: ground, x: notch.midX - 20, y: y, width: 40, height: 0.5) > 0.02 {
            reading.below = y - notch.height
        }
        for x in stride(from: notch.maxX, to: area.width, by: 1)
            where light(picture, over: ground, x: x, y: 0, width: 1, height: 4) > 0.01 {
            reading.along = x - notch.maxX
        }
        return reading
    }

    /// The light along the edge, its upper 8 pt, from the notch (or the middle) to the right corner.
    func edge(_ picture: Picture, over ground: Picture) -> String {
        let start = notch.maxX + (notch.height > 0 ? 8 : 0)
        let row = stride(from: start, to: area.width, by: 1).map { light(picture, over: ground, x: $0, y: 0, width: 1, height: 8) }
        let peak = row.max() ?? 1, steps = zip(row, row.dropFirst()).map { ($1 - $0) / peak * 100 }
        return String(
            format: "peak %.2f; largest rise %.2f %%, largest fall %.2f %% a point; %.2f %% at most in the last 20 pt", peak,
            max(steps.max() ?? 0, 0), -(steps.min() ?? 0), (row.suffix(20).max() ?? 0) / peak * 100)
    }

    /// The least contrast (WCAG) between a title or icon and the ground round it, in any 24 pt of the menu bar: from
    /// 8 to 26 pt down, and not in the 6 pt beside the notch that the system keeps free.
    func contrast(_ picture: Picture, over ground: Picture, isLight: Bool) -> Double {
        func luminance(_ c: SIMD3<Double>) -> Double {
            let c = c.clamped(lowerBound: SIMD3(), upperBound: SIMD3(repeating: 1))
            return 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
        }
        var least = Double.infinity
        let hole = hole.insetBy(dx: -6, dy: 0)
        for left in stride(from: 0, to: picture.width - 48, by: 24) {
            var text: [Double] = [], bare: [Double] = []
            for y in 16..<52 {
                for x in left..<(left + 48) where !hole.contains(CGPoint(x: Double(x) / 2, y: Double(y) / 2)) {
                    let before = luminance(ground[x, y]), now = luminance(picture[x, y])
                    if isLight ? before < 0.02 : before > 0.95 { text.append(now) }
                    if isLight ? before > 0.8 : before < 0.01 { bare.append(now) }
                }
            }
            guard text.count > 20, bare.count > 20 else { continue }
            // The worst twentieth of each: a stroke against the brightest (or darkest) ground beside it.
            text.sort()
            bare.sort()
            let low = isLight ? text[text.count * 19 / 20] : bare[bare.count * 19 / 20]
            let high = isLight ? bare[bare.count / 20] : text[text.count / 20]
            least = min(least, (high + 0.05) / (low + 0.05))
        }
        return least
    }

    /// How much of the light that is seen each of the palette's colours holds.
    func shares(_ picture: Picture, over ground: Picture, of palette: CoverPalette) -> [Double] {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let colors = palette.colors.map { color in
            let all = SIMD3(linear(color.red), linear(color.green), linear(color.blue))
            return all / all.sum()
        }
        var held = [Double](repeating: 0, count: colors.count)
        for y in 0..<picture.height {
            for x in 0..<picture.width where !hole.contains(CGPoint(x: Double(x) / 2, y: Double(y) / 2)) {
                let light = picture[x, y] - ground[x, y], sum = light.sum()
                guard sum > 0.01 else { continue }
                let nearest = colors.indices.min { (colors[$0] - light / sum).squared < (colors[$1] - light / sum).squared } ?? 0
                held[nearest] += sum
            }
        }
        return held.map { $0 / held.reduce(0, +) }
    }
}

private extension SIMD3<Double> {
    var squared: Double { (self * self).sum() }
}
