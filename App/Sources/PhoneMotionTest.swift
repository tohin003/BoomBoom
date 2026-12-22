import BoomModels
import QuartzCore
import UIKit

/// Says how much work the main thread has for each picture of a movement: a movement keeps up with a 120 Hz screen only
/// while that stays under 8.3 ms on the phone, whatever rate the simulator shows.
///   -BoomMotionTest <what>@<s>,...   makes that movement at that moment and prints one "BOOM motion" line. <what> is
///        any of the steps of -BoomSteps (measured for 1.2 s), or
///        flick:<name>:<seconds>   the page in front scrolls that long, 2400 points a second, turning at its ends
///        watch:<name>:<seconds>   nothing of its own: for a finger from outside, or for what moves by itself
///   -BoomMotionTrace 1     also prints every picture's work
///
/// The line says: pictures; the main thread's processor time for one (median, 99th percentile, longest and which; then the
/// first two apart, in which the movement is set up: UIKit makes a page or a cover in the turn after it is asked for); the longest time between two pictures, which another program on this Mac
/// can also cause; the whole app's processor time, in hundredths of a core.
@MainActor
final class PhoneMotionTest: NSObject {
    static let steps = PhoneDiagnostics.steps(from: "BoomMotionTest")

    private var link: CADisplayLink?
    private var work: [Double] = []
    private var worstGap = 0.0
    private var lastTick: (work: Double, time: Double)?
    private var begin: (() -> Void)?
    private var end = 0.0
    private var finish: CheckedContinuation<Void, Never>?
    private var page: UIScrollView?
    private var direction = 1.0

    /// Measures `step`, whose movement `act` makes in the first picture.
    static func run(_ step: [String], page: UIScrollView?, act: @escaping @MainActor () async -> String) async {
        let isTimed = step.count == 3 && (step[0] == "flick" || step[0] == "watch")
        let name = isTimed ? step[1] : step.joined(separator: ":")
        let test = PhoneMotionTest()
        if step.first == "flick" {
            guard let page else { return print("BOOM motion \(name): nothing to scroll") }
            test.page = page
        }
        await test.measure(name, seconds: isTimed ? Double(step[2]) ?? 1 : 1.2) {
            if !isTimed { Task { _ = await act() } }
        }
    }

    private func measure(_ name: String, seconds: Double, begin: @escaping () -> Void) async {
        self.begin = begin
        end = CACurrentMediaTime() + seconds
        let app = Self.processorTime(CLOCK_PROCESS_CPUTIME_ID), started = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        self.link = link
        await withCheckedContinuation { finish = $0; link.add(to: .main, forMode: .common) }
        let share = (Self.processorTime(CLOCK_PROCESS_CPUTIME_ID) - app) / (CACurrentMediaTime() - started) * 100
        guard work.count > 10 else { return print("BOOM motion \(name): no pictures") }
        let rest = work.dropFirst(2), sorted = rest.sorted()
        let longest = rest.indices.max { work[$0] < work[$1] } ?? 0
        print(String(
            format: "BOOM motion %@: pictures %d work p50 %.1f p99 %.1f longest %.1f (picture %d) first %.1f+%.1f ms worst gap %.0f ms app %.0f%%",
            name, work.count, sorted[sorted.count / 2], sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))],
            work[longest], longest, work[0], work[1], worstGap * 1000, share))
        if UserDefaults.standard.bool(forKey: "BoomMotionTrace") {
            print("BOOM motion \(name) all: " + work.map { String(format: "%.1f", $0) }.joined(separator: " "))
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let time = CACurrentMediaTime(), used = Self.processorTime(CLOCK_THREAD_CPUTIME_ID)
        if let lastTick {
            work.append((used - lastTick.work) * 1000)
            worstGap = max(worstGap, time - lastTick.time)
        }
        guard time < end else {
            link.invalidate()
            finish?.resume()
            finish = nil
            return
        }
        lastTick = (Self.processorTime(CLOCK_THREAD_CPUTIME_ID), time)
        begin?()
        begin = nil
        if let page { flick(page, by: 2400 * (link.targetTimestamp - link.timestamp)) }
    }

    private func flick(_ page: UIScrollView, by points: Double) {
        let inset = page.adjustedContentInset
        let top = -inset.top, foot = page.contentSize.height + inset.bottom - page.bounds.height
        if page.contentOffset.y >= foot - 100 { direction = -1 }
        if page.contentOffset.y <= top + 1 { direction = 1 }
        page.contentOffset.y = min(max(page.contentOffset.y + points * direction, top), foot)
    }

    /// Seconds the processor has worked for this thread or this app: other programs on a busy Mac do not add to it.
    private static func processorTime(_ clock: clockid_t) -> Double {
        Double(clock_gettime_nsec_np(clock)) / 1_000_000_000
    }
}
