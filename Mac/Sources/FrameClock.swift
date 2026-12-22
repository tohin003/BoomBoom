import AppKit
import QuartzCore

/// The screen's refreshes and what the main thread did in each, for the tests that measure movements.
@MainActor
final class FrameClock {
    /// What became of the frame before a tick.
    struct Past {
        /// Seconds the main thread worked in it.
        var busy: Double
        /// Refreshes that went by without a frame: because the tick came late (`skipped`), or because the frame was
        /// handed over after its refresh.
        var missed: Int
        var skipped: Int
    }

    private(set) var period = 1.0 / 120
    /// The longest the main thread worked without a rest, in seconds.
    private(set) var longestStretch = 0.0
    private var lastTick = 0.0
    private var awakeSince: Double?
    private var busy = 0.0
    private var stretch = 0.0
    private var committedAt: Double?
    private var observer: CFRunLoopObserver?

    /// A link at the screen's highest rate, still to be added to the run loop.
    func start(on screen: NSScreen, target: Any, selector: Selector) -> CADisplayLink {
        (awakeSince, busy, longestStretch, stretch, committedAt, lastTick) = (CACurrentMediaTime(), 0, 0, 0, nil, 0)
        observer = watchRunLoop()
        let link = screen.displayLink(target: target, selector: selector)
        let rate = Float(screen.maximumFramesPerSecond)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        period = 1 / Double(rate)
        return link
    }

    func stop() {
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        observer = nil
    }

    /// To be called first in the link's own call. Nil at the first tick.
    func tick(_ link: CADisplayLink, now: Double) -> Past? {
        if let since = awakeSince {
            busy += now - since
            stretch += now - since
            longestStretch = max(longestStretch, stretch)
            awakeSince = now
        }
        defer { (busy, committedAt, lastTick) = (0, nil, link.timestamp) }
        guard lastTick != 0 else { return nil }
        let skipped = Int(((link.timestamp - lastTick) / period).rounded()) - 1
        let overrun = Int(((committedAt ?? now) - lastTick) / period)
        return Past(busy: busy, missed: max(0, skipped, overrun), skipped: skipped)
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
}
