import AppKit
import BoomModels
import BoomPlayer
import FeatureBrowse
import QuartzCore

/// Scrolls the app's pages as two fingers on a trackpad do and says how evenly they moved, without touching the
/// pointer or the focus:
///   -BoomScrollTest <name>:<x>:<y>:<down|up|right|left>:<seconds>@<s>,...
///        from that moment, flicks at that spot of the main window (fractions of its width and height from the top
///        left), turning back at an end; then prints one "BOOM scroll" line. A scroll waits for the one before it.
///        Without "right" or "left" in it, a spot over a sideways shelf still means the page.
///   -BoomScrollStall <ms>   holds up the main thread that long every half second of a scroll: the measure must show it
///   -BoomScrollDrift <share>  how far a scroll also goes across, as a hand never moves quite straight (0.1: a tenth)
///   -BoomScrollClick 1      clicks the spot 50 ms after each scroll has stopped and says whether another song plays
///   -BoomScrollTrace 1      also prints every frame: tick, points asked for (g: gliding), points moved, busy ms, missed,
///                           and the test's own share of the busy ms
///
/// The events carry a trackpad's phases (fingers down, moved, up, then the glide), one for each refresh of the screen,
/// and go through the app's own event queue. The line says: frames shown and expected; how many came late; the
/// longest time between two frames; the time frames were late by, in ms per second (hitch); how long the main thread
/// worked for a frame (median, 99th percentile) and its longest stretch without a rest; how far any one frame's
/// movement was from what its event asked, or in the glide from its neighbours' (stray: worst and 99th percentile), taken from the pictures and texts on the
/// page themselves and not only from the scroll position; how far the page went, and how far the shelf under the
/// spot went across it; the app's memory. What the window server does after the app has handed it a frame is not seen.
@MainActor
final class MacScrollTest: NSObject {
    private struct Step {
        var name: String
        var spot: CGPoint
        var isSideways: Bool
        /// Up and left: towards the start of the content.
        var isBackwards: Bool
        var seconds: Double
        var at: Double
    }

    private struct Frame {
        var asked = 0.0
        /// Whether its event was one of the glide's.
        var isGliding = false
        var moved: Double?
        var busy = 0.0
        /// The part of `busy` that was this test's own.
        var own = 0.0
        var missed = 0
        var isAtEnd = false
    }

    private let window: @MainActor () -> NSWindow?
    private let stall = UserDefaults.standard.double(forKey: "BoomScrollStall") / 1000
    private let isTraced = UserDefaults.standard.bool(forKey: "BoomScrollTrace")
    private let drift = UserDefaults.standard.double(forKey: "BoomScrollDrift")
    private let clicks = UserDefaults.standard.bool(forKey: "BoomScrollClick")
    private weak var services: AppServices?
    private var task: Task<Void, Never>?

    /// - Parameter services: The made-up account's, when it is the one shown: given songs played, downloaded and
    ///   playing, as a real account in use has.
    init?(services: AppServices?, window: @escaping @MainActor () -> NSWindow?) {
        self.window = window
        self.services = services
        super.init()
        let steps = (UserDefaults.standard.string(forKey: "BoomScrollTest") ?? "").split(separator: ",").compactMap(Self.step)
        guard !steps.isEmpty else { return nil }
        Self.scrollListsOnMainThread()
        task = Task {
            // Neither App Nap nor a slower timer for an app behind others.
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "scroll test")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let start = CACurrentMediaTime()
            if let services { await Self.fill(services) }
            for step in steps {
                try? await Task.sleep(for: .seconds(max(0.6, step.at - (CACurrentMediaTime() - start))))
                await run(step)
            }
            print("BOOM scroll test done")
        }
    }

    private static func fill(_ services: AppServices) async {
        if services.listening.listens.isEmpty { await PreviewListening.seed(services) }
        if services.downloads.items.isEmpty, let songs = try? await services.api.library(.songs).shelves.first?.items {
            for song in songs.compactMap(\.song) { services.downloads.download(song) }
        }
        services.player.play(WatchEndpoint(playlistId: "LM"))
    }

    private static func step(_ text: Substring) -> Step? {
        let halves = text.split(separator: "@")
        guard halves.count == 2, let at = Double(halves[1]), case let parts = halves[0].split(separator: ":"),
              parts.count == 5, let x = Double(parts[1]), let y = Double(parts[2]), let seconds = Double(parts[4]),
              ["down", "up", "right", "left"].contains(parts[3]) else { return nil }
        return Step(
            name: String(parts[0]), spot: CGPoint(x: x, y: y), isSideways: parts[3] == "right" || parts[3] == "left",
            isBackwards: parts[3] == "up" || parts[3] == "left", seconds: seconds, at: at)
    }

    // MARK: One scroll

    private var link: CADisplayLink?
    private var frames: [Frame] = []
    private var step: Step?
    private var scroll: NSScrollView?
    private var crossing: NSScrollView?
    private var crossingStart = 0.0
    private var follower = Follower()
    private var flick = Flick()
    private var direction = 1.0
    private var startedAt = 0.0
    private var lastTick = 0.0
    private var period = 1.0 / 120
    private var nextStall = 0.0
    private var finish: CheckedContinuation<Void, Never>?
    // The main thread's work, from its run loop.
    private var awakeSince: Double?
    private var busy = 0.0
    private var stretch = 0.0
    private var longestStretch = 0.0
    private var committedAt: Double?

    private func run(_ step: Step) async {
        guard let window = window(), let content = window.contentView, let screen = window.screen ?? NSScreen.main else {
            return print("BOOM scroll \(step.name): no window")
        }
        let point = NSPoint(
            x: content.bounds.width * step.spot.x,
            y: content.bounds.height * (content.isFlipped ? step.spot.y : 1 - step.spot.y))
        var chain: [NSScrollView] = []
        var view = content.hitTest(content.convert(point, to: content.superview))
        while let each = view {
            if let scroll = each as? NSScrollView { chain.append(scroll) }
            view = each.superview
        }
        guard let scroll = chain.first(where: { Self.room(of: $0, sideways: step.isSideways) > 1 }) else {
            return print("BOOM scroll \(step.name): nothing to scroll at \(Int(point.x)),\(Int(point.y)) (\(chain.count) scroll views)")
        }
        self.step = step
        self.scroll = scroll
        crossing = chain.first { Self.room(of: $0, sideways: !step.isSideways) > 1 }
        crossingStart = crossing.map { Self.offset(of: $0, sideways: !step.isSideways) } ?? 0
        follower = Follower()
        flick = Flick()
        frames = []
        direction = step.isBackwards ? -1 : 1
        let offsetBefore = Self.offset(of: scroll, sideways: step.isSideways)
        spot = window.convertPoint(toScreen: content.convert(point, to: nil))
        windowNumber = window.windowNumber
        Self.holdPointer(at: content.convert(point, to: nil))
        restPointer(at: content.convert(point, to: nil), in: content)
        try? await Task.sleep(for: .milliseconds(400))
        (awakeSince, busy, longestStretch, stretch, committedAt) = (CACurrentMediaTime(), 0, 0, 0, nil)
        let observer = watchRunLoop()
        let link = screen.displayLink(target: self, selector: #selector(tick))
        let rate = Float(screen.maximumFramesPerSecond)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        period = 1 / Double(rate)
        self.link = link
        startedAt = CACurrentMediaTime()
        nextStall = startedAt + 0.5
        lastTick = 0
        await withCheckedContinuation { finish = $0; link.add(to: .main, forMode: .common) }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        report(step, travelled: Self.offset(of: scroll, sideways: step.isSideways) - offsetBefore, window: window)
        self.scroll = nil
        crossing = nil
        if clicks { await click(at: content.convert(point, to: nil), in: window, step) }
    }

    private func click(at place: NSPoint, in window: NSWindow, _ step: Step) async {
        try? await Task.sleep(for: .milliseconds(50))
        let before = services?.player.currentEntryID
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(60))
        }
        try? await Task.sleep(for: .milliseconds(300))
        print("BOOM scroll \(step.name): click \(services?.player.currentEntryID == before ? "changed nothing" : "played its song")")
    }

    private func watchRunLoop() -> CFRunLoopObserver? {
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
        // After Core Animation's own observer, which hands the frame over as the loop goes to rest.
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, .max) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                if activity == .afterWaiting {
                    self.awakeSince = now
                } else if let since = self.awakeSince {
                    self.busy += now - since
                    self.stretch += now - since
                    self.longestStretch = max(self.longestStretch, self.stretch)
                    self.stretch = 0
                    self.awakeSince = nil
                    if self.committedAt == nil { self.committedAt = now }
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        return observer
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let step, let scroll else { return }
        let now = CACurrentMediaTime()
        let first = lastTick == 0
        if let since = awakeSince {
            busy += now - since
            stretch += now - since
            longestStretch = max(longestStretch, stretch)
            awakeSince = now
        }
        let since = first ? period : link.timestamp - lastTick
        // Refreshes that went by without a frame: because this call came late, or because the last frame was handed
        // over after its refresh.
        let skipped = Int((since / period).rounded()) - 1
        let overrun = first ? 0 : Int(((committedAt ?? now) - lastTick) / period)
        let moved = follower.movement(in: scroll, sideways: step.isSideways)
        if !first {
            frames[frames.count - 1].busy = busy
            frames[frames.count - 1].missed = max(0, skipped, overrun)
        }
        busy = 0
        committedAt = nil
        lastTick = link.timestamp
        let offset = Self.offset(of: scroll, sideways: step.isSideways)
        let range = Self.range(of: scroll, sideways: step.isSideways)
        var frame = Frame(moved: moved)
        frame.own = CACurrentMediaTime() - now
        frame.isAtEnd = offset <= range.lowerBound + 0.5 || offset >= range.upperBound - 0.5

        if now - startedAt >= step.seconds, flick.isOver {
            link.invalidate()
            self.link = nil
            finish?.resume()
            finish = nil
            return
        }
        // One event for each refresh, those that went by during a late frame included, as the trackpad would send.
        for _ in 0..<max(1, skipped + 1) {
            if flick.isDue, now - startedAt < step.seconds {
                if direction > 0, offset > range.upperBound - 200 { direction = -1 }
                if direction < 0, offset < range.lowerBound + 200 { direction = 1 }
            }
            guard let sent = flick.next(startsAgain: now - startedAt < step.seconds) else { continue }
            post(sent, sideways: step.isSideways)
            frame.asked += Double(sent.points) * direction
            frame.isGliding = sent.momentum != 0
        }
        frames.append(frame)
        if stall > 0, now >= nextStall {
            nextStall += 0.5
            Thread.sleep(forTimeInterval: stall)
        }
    }

    // MARK: The events

    private var spot = NSPoint.zero
    private var windowNumber = 0
    private static let setWindowLocation = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map {
        unsafeBitCast($0, to: (@convention(c) (CGEvent, CGPoint) -> Void).self)
    }

    private func post(_ sent: Flick.Event, sideways: Bool) {
        let points = -Int32(Double(sent.points) * direction)
        let across = Int32((Double(sent.points) * drift).rounded())
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: sideways ? across : points,
            wheel2: sideways ? points : across, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: sent.phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: sent.momentum)
        event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        // The window server counts down from the first screen's top, and from the window's.
        let frame = NSApp.window(withWindowNumber: windowNumber)?.frame ?? .zero
        event.location = CGPoint(x: spot.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - spot.y)
        // The window an event is for, and the place in it: neither has a public name.
        if let window = CGEventField(rawValue: 51) { event.setIntegerValueField(window, value: Int64(windowNumber)) }
        Self.setWindowLocation?(event, CGPoint(x: spot.x - frame.minX, y: frame.maxY - spot.y))
        guard let event = NSEvent(cgEvent: event) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// Tells the views under the spot that the pointer rests there, as it does under a hand that scrolls. (The window
    /// server says so only for the real pointer, which stays where it is.)
    private func restPointer(at place: NSPoint, in content: NSView) {
        guard let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        let enter = NSEvent.enterExitEvent(
            with: .mouseEntered, location: place, modifierFlags: [], timestamp: event.timestamp, windowNumber: windowNumber,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
        func tell(_ view: NSView) {
            guard view.visibleRect.contains(view.convert(place, from: nil)) else { return }
            for area in view.trackingAreas where area.options.contains(.mouseMoved) {
                guard let owner = area.owner as? NSView else { continue }
                if let enter { owner.mouseEntered(with: enter) }
                owner.mouseMoved(with: event)
            }
            view.subviews.forEach(tell)
        }
        tell(content)
    }

    /// What a window answers when asked where the pointer is: SwiftUI asks after each scrolled frame, to see what is
    /// under it now.
    private static func holdPointer(at place: NSPoint) {
        guard let method = class_getInstanceMethod(
            NSWindow.self, #selector(getter: NSWindow.mouseLocationOutsideOfEventStream)) else { return }
        let answer: @convention(block) (NSWindow) -> NSPoint = { _ in place }
        method_setImplementation(method, imp_implementationWithBlock(answer))
    }

    /// AppKit's own lists follow a trackpad on a thread that reads the window server's events and never sees these;
    /// told that a list cannot, they take each event on the main thread, as SwiftUI's pages do.
    private static func scrollListsOnMainThread() {
        let selector = #selector(getter: NSView.isCompatibleWithResponsiveScrolling)
        guard let type = object_getClass(NSTableView.self), let method = class_getClassMethod(NSTableView.self, selector) else { return }
        let answer: @convention(block) (AnyObject) -> Bool = { _ in false }
        class_replaceMethod(type, selector, imp_implementationWithBlock(answer), method_getTypeEncoding(method))
    }

    // MARK: The scroll view

    private static func offset(of scroll: NSScrollView, sideways: Bool) -> Double {
        sideways ? scroll.contentView.bounds.minX : scroll.contentView.bounds.minY
    }

    private static func range(of scroll: NSScrollView, sideways: Bool) -> ClosedRange<Double> {
        let clip = scroll.contentView, insets = clip.contentInsets
        guard let document = scroll.documentView?.frame else { return 0...0 }
        let low = sideways ? document.minX - insets.left : document.minY - insets.top
        let high = sideways
            ? document.maxX + insets.right - clip.bounds.width : document.maxY + insets.bottom - clip.bounds.height
        return low...max(low, high)
    }

    private static func room(of scroll: NSScrollView, sideways: Bool) -> Double {
        let range = range(of: scroll, sideways: sideways)
        return range.upperBound - range.lowerBound
    }

    // MARK: The line

    private func report(_ step: Step, travelled: Double, window: NSWindow) {
        guard frames.count > 20 else { return print("BOOM scroll \(step.name): no frames") }
        let shown = frames.dropLast()
        let missed = shown.map(\.missed).reduce(0, +), late = shown.filter { $0.missed > 0 }.count
        let seconds = Double(shown.count + missed) * period
        let busy = shown.map { $0.busy * 1000 }.sorted()
        // Under the fingers a frame shows what the event before it asked for, one refresh later or a steady few. The
        // glide is AppKit's own, from the speed the fingers left it: there each frame moves as its neighbours do.
        func strays(lag: Int, gliding: Bool) -> [Double] {
            var values: [Double] = []
            for index in (lag + 4)..<(frames.count - 2) {
                let around = frames[(index - 4)...(index + 2)]
                guard let moved = frames[index].moved, around.allSatisfy({ !$0.isAtEnd && $0.moved != nil }),
                      frames[(index - lag - 2)...(index - lag + 2)].allSatisfy({ $0.isGliding == gliding }) else { continue }
                if gliding {
                    // Over two frames: once slow, AppKit's glide moves at every other refresh.
                    let paces = (index - 2...index + 2).map { at in
                        ((frames[at].moved ?? 0) + (frames[at - 1].moved ?? 0)) / Double(2 + frames[at - 1].missed + frames[at - 2].missed)
                    }
                    values.append(abs(paces[2] - paces.sorted()[2]))
                } else {
                    values.append(abs(moved - frames[index - lag].asked))
                }
            }
            return values
        }
        let sums = (1...4).map { strays(lag: $0, gliding: false).reduce(0, +) }
        let lag = (sums.firstIndex(of: sums.min() ?? 0) ?? 0) + 1
        let stray = (strays(lag: lag, gliding: false) + strays(lag: lag, gliding: true)).sorted()
        func part(_ values: [Double], _ share: Double) -> Double {
            values.isEmpty ? 0 : values[min(values.count - 1, Int(Double(values.count) * share))]
        }
        let across = crossing.map { Self.offset(of: $0, sideways: !step.isSideways) - crossingStart } ?? 0
        let worstGap = Double((shown.map(\.missed).max() ?? 0) + 1) * period * 1000
        let hitch = Double(missed) * period * 1000 / seconds
        let pace = String(
            format: "frames %d/%d late %d worst gap %.1f ms hitch %.1f ms/s busy p50 %.1f p99 %.1f longest %.1f ms",
            shown.count, shown.count + missed, late, worstGap, hitch, part(busy, 0.5), part(busy, 0.99), longestStretch * 1000)
        let path = String(
            format: "stray worst %.1f p99 %.1f pt (lag %d, %d frames) went %.0f across %.0f pt",
            stray.last ?? 0, part(stray, 0.99), lag, stray.count, travelled, across)
        print("BOOM scroll \(step.name): \(pace) \(path) memory \(Self.memory()) MB "
            + "seen=\(window.occlusionState.contains(.visible)) front=\(NSApp.isActive)")
        guard isTraced else { return }
        for (index, frame) in frames.enumerated() {
            print(String(
                format: "BOOM frame %@ %d %.0f%@ %@ %.1f %d %.1f%@", step.name, index, frame.asked, frame.isGliding ? "g" : "",
                frame.moved.map { String(format: "%.1f", $0) } ?? "-", frame.busy * 1000, frame.missed, frame.own * 1000, frame.isAtEnd ? " end" : ""))
        }
    }

    /// What the system counts as this app's memory, in MB.
    private static func memory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : 0
    }
}

/// Two fingers flicking again and again: down, moving faster for an eighth of a second, up, then the glide that dies
/// away as the system's does; the next flick catches the glide before it ends.
private struct Flick {
    struct Event {
        /// CGScrollPhase and CGMomentumScrollPhase.
        var phase: Int64 = 0, momentum: Int64 = 0
        var points = 0
    }

    private static let moving = 15, length = 105
    private static let speed = 26.0
    private var place = 0
    private var owed = 0.0

    var isDue: Bool { place == 0 }
    private(set) var isOver = false

    mutating func next(startsAgain: Bool) -> Event? {
        if place == 0, !startsAgain {
            isOver = true
            return nil
        }
        isOver = false
        defer { place = (place + 1) % (Self.length + (startsAgain ? 0 : 160)) }
        switch place {
        // Already moved a little, as a hand has: that says whether a page or the shelf in it takes the scroll.
        case 0: return Event(phase: 1, points: 1)
        case 1..<Self.moving:
            return Event(phase: 2, points: whole(Self.speed * Double(place) / Double(Self.moving)))
        case Self.moving: return Event(phase: 4)
        default:
            let speed = Self.speed * exp(-Double(place - Self.moving) / 39)
            if place == Self.length - 1 || speed < 0.25 {
                place = -1
                return Event(momentum: 3)
            }
            return Event(momentum: place == Self.moving + 1 ? 1 : 2, points: whole(speed))
        }
    }

    /// Whole points, as a trackpad sends, carrying the rest over.
    private mutating func whole(_ points: Double) -> Int {
        owed += points
        let sent = Int(owed)
        owed -= Double(sent)
        return sent
    }
}

/// How far the things drawn in a scroll view moved since the last frame: a few of its layers, followed across the
/// window while they stay in it.
@MainActor
private struct Follower {
    private var followed: [(layer: CALayer, at: Double)] = []

    mutating func movement(in scroll: NSScrollView, sideways: Bool) -> Double? {
        guard let document = scroll.documentView?.layer, let base = scroll.window?.contentView?.layer else { return nil }
        // Measured in the window, upright like the page: down and right count up.
        func place(_ layer: CALayer) -> Double {
            let point = layer.convert(CGPoint(x: layer.bounds.midX, y: layer.bounds.midY), to: base)
            return sideways ? point.x : (base.isGeometryFlipped || base.contentsAreFlipped() ? point.y : -point.y)
        }
        var moves: [Double] = []
        for index in followed.indices {
            guard followed[index].layer.superlayer != nil else { continue }
            let now = place(followed[index].layer)
            moves.append(followed[index].at - now)
            followed[index].at = now
        }
        moves.sort()
        let visible = base.convert(scroll.convert(scroll.bounds, to: scroll.window?.contentView), from: base)
        let middle = visible.insetBy(dx: visible.width * 0.1, dy: visible.height * 0.1)
        followed.removeAll { item in
            guard item.layer.superlayer != nil else { return true }
            return !middle.contains(item.layer.convert(CGPoint(x: item.layer.bounds.midX, y: item.layer.bounds.midY), to: base))
        }
        if followed.count < 3 { pick(from: document, in: middle, base: base, place: place) }
        return moves.isEmpty ? nil : moves[moves.count / 2]
    }

    private mutating func pick(from document: CALayer, in area: CGRect, base: CALayer, place: (CALayer) -> Double) {
        var waiting = [document], seen = 0
        while let layer = waiting.popLast(), followed.count < 9, seen < 1500 {
            seen += 1
            let children = layer.sublayers ?? []
            if children.isEmpty, layer.contents != nil, layer.bounds.height > 6, layer.bounds.height < 400,
               !followed.contains(where: { $0.layer === layer }),
               area.contains(layer.convert(CGPoint(x: layer.bounds.midX, y: layer.bounds.midY), to: base)) {
                followed.append((layer, place(layer)))
            }
            waiting += children
        }
    }
}
