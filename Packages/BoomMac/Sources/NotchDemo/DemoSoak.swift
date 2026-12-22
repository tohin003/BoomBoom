import AppKit
@_spi(Demo) import FeatureNotch

/// Whether the light is always there: checked against the window server's list, not against what the app believes.
extension Demo {
    /// Our windows on the glass at the light's level.
    private var lightsOnGlass: [CGRect] {
        let pid = ProcessInfo.processInfo.processIdentifier
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return listed.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (info[kCGWindowLayer as String] as? Int) == NSWindow.Level.statusBar.rawValue + 2,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
    }

    /// Where the light belongs, counted as the window server does.
    private var place: CGRect? {
        guard let frame = notch.lightFrame, let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    private var isLit: Bool { place.map { lightsOnGlass.contains($0) } ?? false }

    func soak(rounds: Int) async {
        var random = SystemRandomNumberGenerator()
        func pause(_ range: ClosedRange<Double>) async {
            try? await Task.sleep(for: .seconds(Double.random(in: range, using: &random)))
        }
        if services.player.status == .playing { services.player.togglePlayPause() }
        try? await Task.sleep(for: .seconds(3))
        var lit = 0, dark = 0, longPauses = 0
        for round in 1...rounds {
            services.player.togglePlayPause()
            await pause(0.08...0.32)
            if isLit { lit += 1 } else { print("round \(round): playing without a light; on the glass: \(lightsOnGlass)") }
            services.player.togglePlayPause()
            // Mostly shorter than the light's fade; now and then long enough for it to be gone.
            if round % 20 == 0 {
                longPauses += 1
                try? await Task.sleep(for: .seconds(3))
                if lightsOnGlass.isEmpty { dark += 1 } else { print("round \(round): a light left over after a pause") }
            } else {
                await pause(0.02...0.25)
            }
        }
        print("soak: lit in \(lit) of \(rounds) plays; gone after \(dark) of \(longPauses) long pauses")
    }

    func sabotage() async {
        func wait(upTo seconds: Double, for wanted: Bool) async -> Double {
            let start = ContinuousClock.now
            while isLit != wanted, start.duration(to: .now) < .seconds(seconds) { try? await Task.sleep(for: .milliseconds(10)) }
            return start.duration(to: .now) / .seconds(1)
        }
        func timed(_ name: String, _ harm: () async -> Void) async {
            // A random moment between two of the controller's rounds, with a light that is there again either way.
            try? await Task.sleep(for: .seconds(Double.random(in: 0.5...2)))
            if !isLit {
                notch.stop()
                notch.start()
                _ = await wait(upTo: 3, for: true)
            }
            await harm()
            // The window server hears of it a moment later.
            let gone = await wait(upTo: 0.6, for: false)
            guard !isLit else { return print("sabotage, \(name): there again before it could be missed") }
            let back = await wait(upTo: 6, for: true)
            print("sabotage, \(name): " + (isLit ? String(format: "back after %.2f s", gone + back) : "NOT BACK after 6 s"))
        }
        func announceScreens() {
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        }
        await timed("ordered out") { notch.windows.light?.orderOut(nil) }
        await timed("moved") { notch.windows.light?.setFrameOrigin(CGPoint(x: 100, y: 300)) }
        await timed("level changed") { notch.windows.light?.level = .normal }
        await timed("closed") { notch.windows.light?.close() }
        await timed("moved, then a change of screens with the same notch") {
            notch.windows.light?.setFrameOrigin(CGPoint(x: 100, y: 300))
            announceScreens()
        }
        if notch.windows.island != nil {
            await timed("island closing while its panel is off the glass") {
                notch.openIsland()
                try? await Task.sleep(for: .seconds(0.8))
                notch.closeIsland()
                notch.windows.island?.orderOut(nil)
                try? await Task.sleep(for: .seconds(0.3))
            }
        }
        await timed("the notch comes or goes, and nothing announces it") { notch.hidesNotch.toggle() }
        await timed("and back again") { notch.hidesNotch.toggle() }
    }
}
