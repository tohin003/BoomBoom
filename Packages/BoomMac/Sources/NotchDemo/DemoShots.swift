import AppKit
@_spi(Demo) import FeatureNotch
import ScreenCaptureKit

/// The scripted screenshots (`--shots <folder>`): the light between beats and just after one, with two covers,
/// leaning with the sound to each side, nothing once paused, under the pointer, and the island open. Each is cropped to the notch's surroundings, which
/// the backdrop covers, so they hold only the demo's pixels.
extension Demo {
    func takeShots(in folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let windows = notch.windows else {
            print("no screen with a notch: no screenshots")
            return
        }
        let notchArea = windows.light.frame.insetBy(dx: -90, dy: 0).offsetBy(dx: 0, dy: -50)
            .union(windows.light.frame)
        let beat = 60 / options.bpm

        if options.empty {
            notch.openIsland()
            try? await Task.sleep(for: .seconds(1.2))
            await shoot("island-empty", around: windows.island.frame, in: folder, margin: 30)
            return
        }

        try? await Task.sleep(for: .seconds(2))
        await nextBeat()
        try? await Task.sleep(for: .seconds(beat * 0.7))
        await shoot("light-rest", around: notchArea, in: folder)
        await nextBeat()
        try? await Task.sleep(for: .milliseconds(40))
        await shoot("light-beat", around: notchArea, in: folder)

        services.player.next()
        try? await Task.sleep(for: .seconds(2.5))
        await nextBeat()
        try? await Task.sleep(for: .milliseconds(40))
        await shoot("light-beat-cover2", around: notchArea, in: folder)
        await nextBeat()
        try? await Task.sleep(for: .seconds(beat * 0.7))
        await shoot("light-rest-cover2", around: notchArea, in: folder)

        for right in [true, false] {
            try? await Task.sleep(for: .seconds(sound.secondsUntilLean(right: right)))
            await nextBeat()
            try? await Task.sleep(for: .milliseconds(40))
            await shoot(right ? "lean-right" : "lean-left", around: notchArea, in: folder)
        }

        services.player.togglePlayPause()
        try? await Task.sleep(for: .seconds(3))
        await shoot("paused", around: notchArea, in: folder)
        notch.setHovering(true)
        try? await Task.sleep(for: .seconds(0.7))
        await shoot("hover-paused", around: notchArea, in: folder)
        notch.setHovering(false)
        services.player.togglePlayPause()
        try? await Task.sleep(for: .seconds(1.5))

        notch.openIsland()
        try? await Task.sleep(for: .seconds(1.2))
        await shoot("island-open", around: windows.island.frame, in: folder, margin: 30)
        notch.closeIsland()
        try? await Task.sleep(for: .seconds(1))
        await shoot("island-closed-again", around: notchArea, in: folder)
    }

    private func nextBeat() async {
        await withCheckedContinuation { beatWaiters.append($0) }
    }

    /// Saves the screen inside `frame` (AppKit coordinates) widened by `margin`, as `<name>.png`.
    private func shoot(_ name: String, around frame: CGRect, in folder: URL, margin: CGFloat = 0) async {
        guard let primary = NSScreen.screens.first else { return }
        let area = frame.insetBy(dx: -margin, dy: 0)
        // Screen capture counts from the top left of the primary screen, AppKit from its bottom left.
        let rect = CGRect(x: area.minX, y: primary.frame.maxY - area.maxY, width: area.width, height: area.height + margin)
        do {
            let image = try await SCScreenshotManager.captureImage(in: rect)
            let url = folder.appending(path: "\(name).png")
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
            try data.write(to: url)
            print("shot \(name): \(url.path())")
        } catch {
            print("shot \(name) failed: \(error.localizedDescription)")
        }
    }
}
