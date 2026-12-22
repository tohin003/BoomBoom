import AppKit
import BoomPlayer
import QuartzCore

/// Makes the main window's movements and says how evenly they went:
///   -BoomMotionTest <what>@<s>,...   what: sidebar, a click on its toolbar button; toggle, the split view's own command, as the View menu
///        sends it; any of `-BoomSteps`' steps (panel:lyrics,
///        nowplaying:on, open:album:<id> …); row:<n>, the sidebar's row; key:<key>, ⌘<key> ([ goes back a page); control:<item>, one of
///        the Controls menu's; drag:window:<w>, drag:sidebar:<w> or drag:panel:<w>, that edge dragged to that width in
///        a second, a step for every refresh. A movement waits for the one before it.
///   -BoomMotionTrace 1   also prints every frame: milliseconds since the request, busy ms, missed refreshes, and where
///        the sidebar's edge, the page and the rest of the window's things then were
///
/// One "BOOM motion" line for each, from the request until nothing has moved for a tenth of a second: frames shown and
/// expected; how many came late; the first frame's time and the longest between two after it; the time frames were late
/// by, in ms per second (hitch); how long the main thread worked for a frame, and its longest stretch without a rest;
/// how far the sidebar's edge went; and the unevenness: how far any one frame's step was from its neighbours', for that
/// edge, for the page's own pictures and texts, and for the other things in the window (the bar, the side panel, Now
/// Playing). Places are taken from the presentation layers, so what Core Animation moves by itself is seen too.
@MainActor
final class MacMotionTest: NSObject {
    private struct Frame {
        var at = 0.0
        var busy = 0.0
        var missed = 0
        /// Steps since the frame before.
        var edge: CGPoint?
        var page: [ObjectIdentifier: CGPoint] = [:]
        var rest: [ObjectIdentifier: CGPoint] = [:]
    }

    private weak var app: MacAppDelegate?
    private let clock = FrameClock()
    private let isTraced = UserDefaults.standard.bool(forKey: "BoomMotionTrace")
    private var task: Task<Void, Never>?
    private var link: CADisplayLink?
    private var frames: [Frame] = []
    private var page = Places(), rest = Places()
    private var edgeAt: CGPoint?
    private var ticks = 0
    private var stillSince = 0
    private var askedAt = 0.0
    private var what: [String] = []
    private var dragged: ((Double) -> Void)?
    private var button: MacDiagnostics.Target?
    private var finish: CheckedContinuation<Void, Never>?

    /// Frames watched before the request, so that its first step has neighbours.
    private static let before = 6
    private static let still = 12

    init?(app: MacAppDelegate, madeUp: AppServices?) {
        self.app = app
        super.init()
        let steps = (UserDefaults.standard.string(forKey: "BoomMotionTest") ?? "").split(separator: ",").compactMap { spec in
            spec.lastIndex(of: "@").flatMap { mark in
                Double(spec[spec.index(after: mark)...]).map { (spec[..<mark].split(separator: ":", maxSplits: 2).map(String.init), $0) }
            }
        }
        guard !steps.isEmpty else { return nil }
        task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "motion test")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let start = CACurrentMediaTime()
            if let madeUp { await MacScrollTest.fill(madeUp) }
            for (what, at) in steps {
                try? await Task.sleep(for: .seconds(max(0.3, at - (CACurrentMediaTime() - start))))
                await run(what)
            }
            print("BOOM motion test done")
        }
    }

    private func run(_ what: [String]) async {
        guard let window = app?.mainWindow, let screen = window.screen ?? NSScreen.main else { return print("BOOM motion: no window") }
        self.what = what
        (frames, page, rest, edgeAt, ticks, stillSince) = ([], Places(), Places(), nil, 0, 0)
        dragged = what.first == "drag" ? drag(what, in: window) : nil
        button = what == ["sidebar"] ? await MacDiagnostics.target("Sidebar", in: window) : nil
        scan(window)
        let link = clock.start(on: screen, target: self, selector: #selector(tick))
        self.link = link
        await withCheckedContinuation { finish = $0; link.add(to: .main, forMode: .common) }
        clock.stop()
        report(window)
    }

    private func ask() {
        guard let app else { return }
        switch (what.first, what.count) {
        case ("sidebar", 1): if let button { MacDiagnostics.click(button) } else { print("BOOM motion: no sidebar button") }
        case ("toggle", 1):
            (app.mainWindow.flatMap(Self.split)?.delegate as? NSSplitViewController)?.toggleSidebar(nil)
        case ("row", 2): _ = MacDiagnostics.chooseRow(Int(what[1]) ?? 0, in: app.mainWindow)
        case ("key", 2): _ = MacDiagnostics.press(what[1], in: app.mainWindow)
        case ("control", 2): _ = MacDiagnostics.choose(what[1])
        case ("drag", _): break
        default: Task { _ = await MacDiagnostics.perform(what, in: app) }
        }
    }

    /// The dragged edge's place for a share of the way, 0 to 1.
    private func drag(_ what: [String], in window: NSWindow) -> ((Double) -> Void)? {
        guard what.count == 3, let to = Double(what[2]), let split = Self.split(window) else { return nil }
        func place(_ from: CGFloat, _ share: Double) -> CGFloat { (from + (to - from) * share).rounded() }
        switch what[1] {
        case "window":
            let from = window.frame
            return { window.setFrame(NSRect(x: from.minX, y: from.minY, width: place(from.width, $0), height: from.height), display: false) }
        case "sidebar":
            let from = split.arrangedSubviews.first?.frame.width ?? 0
            return { split.setPosition(place(from, $0), ofDividerAt: 0) }
        case "panel":
            let from = UserDefaults.standard.object(forKey: "sidePanelWidth") as? Double ?? 330
            var isDown = false
            return { share in
                let type: NSEvent.EventType = isDown ? (share >= 1 ? .leftMouseUp : .leftMouseDragged) : .leftMouseDown
                isDown = type != .leftMouseUp
                guard let view = window.contentView, let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: view.bounds.width - 8 - place(from, share), y: view.bounds.midY),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                window.sendEvent(event)
            }
        default: return nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let window = app?.mainWindow else { return end() }
        let now = CACurrentMediaTime()
        let past = clock.tick(link, now: now)
        if let past, !frames.isEmpty {
            frames[frames.count - 1].busy = max(0, past.busy - own)
            frames[frames.count - 1].missed = past.missed
        }
        ticks += 1
        var frame = Frame(at: now)
        if let edge = Self.edge(in: window) {
            if let edgeAt { frame.edge = CGPoint(x: edge.x - edgeAt.x, y: edge.y - edgeAt.y) }
            edgeAt = edge
        }
        guard let base = window.contentView?.superview?.layer else { return end() }
        frame.page = page.steps(base)
        frame.rest = rest.steps(base)
        let moves = ([frame.edge].compactMap { $0 } + frame.page.values + frame.rest.values).contains { abs($0.x) + abs($0.y) > 0.05 }
        if moves { stillSince = ticks }
        frames.append(frame)
        if ticks == Self.before + 4 || ticks == Self.before + 12 { scan(window) }
        own = CACurrentMediaTime() - now
        if ticks == Self.before {
            askedAt = now
            stillSince = ticks
            ask()
        }
        let share = min(1, max(0, (now - askedAt) / 1))
        if ticks >= Self.before, let dragged {
            dragged(share)
            if share < 1 { stillSince = ticks }
        }
        if ticks > Self.before + 36, ticks - stillSince > Self.still || now - askedAt > 2.5 { end() }
    }

    /// What this test itself took of the frame.
    private var own = 0.0

    private func end() {
        link?.invalidate()
        link = nil
        dragged = nil
        finish?.resume()
        finish = nil
    }

    // MARK: Places

    private static func split(_ window: NSWindow) -> NSSplitView? {
        window.contentView.flatMap { MacDiagnostics.all(NSSplitView.self, in: $0).first { $0.delegate is NSSplitViewController } }
    }

    /// The sidebar's right edge.
    private static func edge(in window: NSWindow) -> CGPoint? {
        guard let side = split(window)?.arrangedSubviews.first?.layer, let base = window.contentView?.superview?.layer else { return nil }
        let place = Places.place(side, CGPoint(x: side.bounds.maxX, y: 0), base)
        return CGPoint(x: side.isHidden ? 0 : place.x, y: 0)
    }

    private func scan(_ window: NSWindow) {
        guard let content = window.contentView, let base = content.superview?.layer else { return }
        let sidebar = Self.split(window)?.arrangedSubviews.first
        // The page is the pages' tallest scroll view; everything outside it and the sidebar is the rest.
        let scroll = MacDiagnostics.all(NSScrollView.self, in: Self.split(window)?.arrangedSubviews.last ?? content)
            .filter { !$0.isHiddenOrHasHiddenAncestor }
            .max { $0.frame.height * $0.frame.width < $1.frame.height * $1.frame.width }
        let area = base.bounds
        if let document = scroll?.documentView?.layer { page.pick(from: document, in: area, base: base, leavingOut: [], most: 14) }
        rest.pick(from: base, in: area, base: base, leavingOut: [scroll?.layer, sidebar?.layer].compactMap { $0 }, most: 24)
    }

    // MARK: The line

    private func report(_ window: NSWindow) {
        let name = what.joined(separator: ":")
        let last = max(Self.before + 1, min(frames.count - 1, stillSince + 2))
        let shown = Array(frames[(Self.before - 1)..<last])
        let period = clock.period, missed = shown.map(\.missed).reduce(0, +)
        let busy = shown.map { $0.busy * 1000 }.sorted()
        func part(_ share: Double) -> Double { busy[min(busy.count - 1, Int(Double(busy.count) * share))] }
        /// How far the step of one thing in one frame was from the middle one of the five around it.
        func uneven(_ steps: [CGPoint?]) -> (worst: Double, frame: Int) {
            var worst = (0.0, 0)
            for axis in [\CGPoint.x, \CGPoint.y] {
                // A frame after missed refreshes goes as far as they would have: the pace counts.
                let paces = steps.enumerated().map { index, step in
                    step.map { $0[keyPath: axis] / Double(1 + (index > 0 ? frames[index - 1].missed : 0)) }
                }
                for index in 2..<max(2, paces.count - 2) {
                    let around = paces[(index - 2)...(index + 2)].compactMap { $0 }
                    guard around.count == 5, let pace = paces[index] else { continue }
                    let off = abs(pace - around.sorted()[2])
                    if off > worst.0 { worst = (off, index) }
                }
            }
            return worst
        }
        func group(_ steps: KeyPath<Frame, [ObjectIdentifier: CGPoint]>) -> String {
            let things = Set(frames.flatMap { $0[keyPath: steps].keys })
            let all = things.map { id in uneven(frames.map { $0[keyPath: steps][id] }) }.sorted { $0.worst < $1.worst }
            guard let worst = all.last else { return "-" }
            return String(format: "%.1f/%.1f pt at %.0f ms", all[all.count / 2].worst, worst.worst, (frames[worst.frame].at - askedAt) * 1000)
        }
        let edge = uneven(frames.map(\.edge)), went = frames.compactMap { $0.edge?.x }.reduce(0, +)
        print(String(
            format: "BOOM motion %@: took %.0f ms frames %d/%d late %d first %.1f ms worst gap %.1f ms hitch %.1f ms/s "
                + "busy p50 %.1f p99 %.1f longest %.1f ms edge went %.0f uneven %.1f pt page uneven %@ rest uneven %@",
            name, (frames[last - 1].at - askedAt) * 1000, shown.count, shown.count + missed, shown.filter { $0.missed > 0 }.count,
            Double(shown[0].missed + 1) * period * 1000, Double((shown.dropFirst().map(\.missed).max() ?? 0) + 1) * period * 1000,
            Double(missed) / Double(shown.count + missed) * 1000, part(0.5), part(0.99), clock.longestStretch * 1000,
            went, edge.worst, group(\.page), group(\.rest)))
        guard isTraced else { return }
        for frame in frames {
            func steps(_ of: [ObjectIdentifier: CGPoint]) -> String {
                let sorted = of.values.sorted { abs($0.x) + abs($0.y) < abs($1.x) + abs($1.y) }
                guard let middle = sorted.isEmpty ? nil : sorted[sorted.count / 2], let most = sorted.last else { return "-" }
                return String(format: "%.1f,%.1f most %.1f,%.1f of %d", middle.x, middle.y, most.x, most.y, sorted.count)
            }
            print(String(
                format: "BOOM frame %@ %.1f busy %.1f missed %d edge %.1f page %@ rest %@", name, (frame.at - askedAt) * 1000,
                frame.busy * 1000, frame.missed, frame.edge?.x ?? 0, steps(frame.page), steps(frame.rest)))
        }
    }
}

/// Some of the pictures and texts drawn in the window, followed from frame to frame.
@MainActor
private struct Places {
    private var followed: [(layer: CALayer, at: CGPoint)] = []

    static func place(_ layer: CALayer, _ point: CGPoint, _ base: CALayer) -> CGPoint {
        (layer.presentation() ?? layer).convert(point, to: base.presentation() ?? base)
    }

    private static func corner(_ layer: CALayer, _ base: CALayer) -> CGPoint { place(layer, layer.bounds.origin, base) }

    /// How far each went since the last call.
    mutating func steps(_ base: CALayer) -> [ObjectIdentifier: CGPoint] {
        func root(_ layer: CALayer) -> CALayer {
            var top = layer
            while let above = top.superlayer {
                if top.isHidden { return top }
                top = above
            }
            return top
        }
        let window = root(base)
        followed.removeAll { $0.layer.contents == nil || root($0.layer) !== window }
        var steps: [ObjectIdentifier: CGPoint] = [:]
        for index in followed.indices {
            let now = Self.corner(followed[index].layer, base), was = followed[index].at
            steps[ObjectIdentifier(followed[index].layer)] = CGPoint(x: now.x - was.x, y: now.y - was.y)
            followed[index].at = now
        }
        return steps
    }

    mutating func pick(from root: CALayer, in area: CGRect, base: CALayer, leavingOut: [CALayer], most: Int) {
        var waiting = [root], seen = 0
        while let layer = waiting.popLast(), followed.count < most, seen < 2500 {
            seen += 1
            if layer.isHidden || leavingOut.contains(where: { $0 === layer }) { continue }
            let children = layer.sublayers ?? []
            if children.isEmpty, layer.contents != nil, layer.bounds.height > 6, layer.bounds.height < 400,
               !followed.contains(where: { $0.layer === layer }) {
                let at = Self.corner(layer, base)
                if area.contains(at) { followed.append((layer, at)) }
            }
            waiting += children
        }
    }
}
