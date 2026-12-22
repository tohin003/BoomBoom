#if os(macOS)
import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
@testable import FeatureBrowse
@testable import FeaturePlayer
import SwiftUI
import Testing

/// The window's look after Apple Music's: the player as a capsule in the middle of the page, and the sidebar's grey
/// selection.
extension SelfCheckTests {
    @MainActor
    struct NativeLookTests {
        /// The bar lies in the page's own area, in its middle, and each of its controls answers where it is drawn.
        @Test(arguments: [900.0, 1180.0, 1512.0], [(false, false), (false, true), (true, false), (true, true)])
        func theBarLiesInThePagesMiddle(width: Double, room: (hasPanel: Bool, isFolded: Bool)) async throws {
            let (hasPanel, isFolded) = room
            let look = Look()
            if hasPanel { look.panel = .related }
            let services = AppServices.preview(api: PreviewMusicAPI(delays: false), account: PreviewMusicAPI.previewAccount)
            let window = LookWindow.hosting(LookView(look: look).environment(services), size: NSSize(width: width, height: 760))
            defer { window.close() }
            services.player.play(WatchEndpoint(playlistId: "LM"))
            defer { services.player.pause() }
            try await settle(window)
            let split = try #require(window.contentView.flatMap { Self.all(NSSplitView.self, in: $0).first })
            let sidebar = try #require((split.delegate as? NSSplitViewController)?.splitViewItems.first)
            if sidebar.isCollapsed != isFolded {
                sidebar.isCollapsed = isFolded
                try await settle(window)
            }
            #expect(sidebar.isCollapsed == isFolded)

            let elements = Self.elements(in: window)
            let bar = try #require(elements.first { $0.label == "Player" }?.frame)
            let panel = hasPanel ? try #require(elements.first { $0.label == "Side panel" }?.frame) : .zero
            let left = isFolded ? 0 : sidebar.viewController.view.frame.width
            let right = hasPanel ? panel.minX : width
            #expect(bar.minX >= left + 12 && bar.maxX <= right - 12, "\(bar) between \(left) and \(right)")
            #expect(abs(bar.midX - (left + right) / 2) <= 1, "\(bar) between \(left) and \(right)")
            #expect(bar.width <= 760 && bar.height == 56)
            #expect(abs(bar.maxY - 740) <= 0.5, "\(bar)")
            if hasPanel { #expect(panel.maxX == width && panel.maxY == 760) }

            // Every control inside the bar, none over another.
            let names = ["Shuffle off", "Shuffle on", "Previous", "Play", "Pause", "Next", "Repeat off", "Like", "More", "Lyrics", "Up next",
                         "Sound, equaliser on", "Sound, equaliser off", "Volume"]
            let controls = elements.filter { names.contains($0.label) && bar.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
                .sorted { $0.frame.minX < $1.frame.minX }
            #expect(controls.count >= 6, "\(controls)")
            for control in controls { #expect(bar.insetBy(dx: -0.5, dy: -0.5).contains(control.frame), "\(control) \(bar)") }
            for (one, next) in zip(controls, controls.dropFirst()) {
                #expect(one.frame.maxX <= next.frame.minX + 0.5, "\(one) \(next)")
            }

            func click(_ label: String) async throws {
                let place = try #require(controls.first { $0.label == label }?.frame, "\(label)")
                try window.click(CGPoint(x: place.midX, y: place.midY))
                try await settle(window, rounds: 6)
            }
            if controls.contains(where: { $0.label.hasPrefix("Shuffle") }) {
                let wasShuffled = services.player.isShuffled
                try await click(wasShuffled ? "Shuffle on" : "Shuffle off")
                #expect(services.player.isShuffled != wasShuffled)
                services.player.toggleShuffle()
            }
            if let equalizer = controls.first(where: { $0.label.hasPrefix("Sound") }) {
                try await click(equalizer.label)
                #expect(look.equalizerOpened == 1)
            }
            try await click("Up next")
            #expect(look.panel == .upNext)
        }

        @Test func whatGivesWayFirst() {
            func shown(_ width: CGFloat) -> [Bool] {
                let fit = MacBarFit(width: width)
                return [fit.showsLyrics, fit.showsPosition, fit.showsLike, fit.showsShuffleAndRepeat, fit.showsEqualizer]
            }
            #expect(shown(760) == [true, true, true, true, true])
            // A narrower bar never shows what a wider one does not, and gives up from the end of the list.
            for width in stride(from: 280.0, through: 760, by: 1) {
                #expect(shown(width) == shown(width).sorted { $0 && !$1 }, "\(width)")
            }
        }

        /// Yellow under the row while the list had the keyboard. Grey now, in a window in front and in one behind.
        @Test(arguments: [true, false])
        func theChosenRowIsGrey(isInFront: Bool) async throws {
            let services = AppServices.preview(api: PreviewMusicAPI(delays: false), account: PreviewMusicAPI.previewAccount)
            let window = LookWindow.hosting(LookView(look: Look()).environment(services),
                                            size: NSSize(width: 1180, height: 760), isInFront: isInFront)
            defer { window.close() }
            try await settle(window)
            let content = try #require(window.contentView)
            let list = try #require(Self.all(NSOutlineView.self, in: content).first)
            #expect(window.makeFirstResponder(list))
            try await settle(window)
            #expect(list.selectedRow >= 0 && list.selectionHighlightStyle == .none)
            // The keyboard goes on choosing.
            let before = list.selectedRow
            let down = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
                isARepeat: false, keyCode: 125))
            list.keyDown(with: down)
            try await settle(window)
            #expect(list.selectedRow == before + 1)

            let row = try #require(list.rowView(atRow: list.selectedRow, makeIfNecessary: true))
            let layer = try #require(row.layer)
            let image = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(row.bounds.width), pixelsHigh: Int(row.bounds.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            layer.render(in: try #require(NSGraphicsContext(bitmapImageRep: image)).cgContext)
            var ground = 0, name = 0
            for x in 0..<image.pixelsWide {
                for y in 0..<image.pixelsHigh {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if abs(color.alphaComponent - 0.12) < 0.02, color.saturationComponent < 0.05 { ground += 1 }
                    // Such a picture has the words' shapes, not their colour.
                    if color.alphaComponent > 0.7 { name += 1 }
                }
            }
            let all = image.pixelsWide * image.pixelsHigh
            #expect(ground > all / 2, "a grey ground: \(ground) of \(all)")
            #expect((20..<all / 10).contains(name), "the name on it, and nothing filled: \(name) of \(all)")
        }

        private func settle(_ window: NSWindow, rounds: Int = 20) async throws {
            for _ in 0..<rounds {
                window.updateConstraintsIfNeeded()
                window.layoutIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
        }

        private static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
        }

        /// What the window's controls are called and where they are drawn, from its top left corner.
        private static func elements(in window: NSWindow) -> [(label: String, frame: CGRect)] {
            // SwiftUI names its views only for an app that says it is being assisted.
            NSApplication.shared.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
            window.layoutIfNeeded()
            var found: [(String, CGRect)] = [], waiting: [AnyObject] = [window]
            while !waiting.isEmpty {
                let element = waiting.removeFirst()
                if let label = element.accessibilityLabel?(), !label.isEmpty, let frame = element.accessibilityFrame?(), !frame.isEmpty {
                    let place = window.convertFromScreen(frame)
                    found.append((label, CGRect(x: place.minX, y: window.frame.height - place.maxY, width: place.width, height: place.height)))
                }
                waiting += (element.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            }
            return found
        }
    }
}

/// Counts as the window in front, or as one behind, whatever the tests' process is.
private final class LookWindow: NSWindow {
    private var isInFront = true
    override var isKeyWindow: Bool { isInFront }
    @objc var hasKeyAppearance: Bool { isInFront }
    @objc var hasMainAppearance: Bool { isInFront }

    static func hosting(_ view: some View, size: NSSize, isInFront: Bool = true) -> LookWindow {
        let window = LookWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isInFront = isInFront
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view)
        window.setFrame(NSRect(origin: .zero, size: size), display: false)
        // On the screen, or it takes no clicks: unseen, behind everything, and letting the pointer through.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        return window
    }

    /// Clicks there, from the window's top left corner, as the pointer would.
    func click(_ point: CGPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: point.x, y: frame.height - point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1)))
        }
    }
}

@MainActor
@Observable
private final class Look {
    var panel: NowPlayingPanel?
    var equalizerOpened = 0
}

private struct LookView: View {
    @Bindable var look: Look

    var body: some View {
        BrowseWindow(isPanelOpen: { look.panel != nil }) {
            MacPlayerBar(panel: $look.panel, onOpenNowPlaying: {})
        } sidePanel: {
            MacPlayerPanel(panel: $look.panel)
        }
        .environment(\.boomNavigator, BoomNavigator(openEqualizer: { look.equalizerOpened += 1 }))
    }
}
#endif
