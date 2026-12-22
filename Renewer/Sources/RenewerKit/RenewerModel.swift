import AppKit
import Foundation
import Observation
import RenewerCore

/// Which app this renewer works in, and with that how it shares the Mac with the other one.
public enum RenewerHost {
    /// BoomBoom Renewer, whose only work this is. It took the lock before it started and keeps it until it quits, and
    /// Renew Automatically is in renewer.json, on unless the person turned it off.
    case ownApp
    /// BoomBoom's menu bar panel. It holds the lock only while it renews or renews automatically, and keeps its switch in
    /// its own preferences, off until the person turns it on there, whatever renewer.json says for the other app.
    case boomBoom(UserDefaults)
}

/// The renewer's state and actions, for BoomBoom Renewer's menu and BoomBoom's menu bar panel. It reads the dates,
/// checks at login, on wake and every 30 minutes, and renews through scripts/renew.sh. Everything that decides lives in
/// RenewerCore (RenewalPolicy, RenewerActivity, Words); this class only gathers the facts, runs the subprocesses and
/// keeps the record.
@MainActor
@Observable
public final class RenewerModel {
    /// BoomBoom's own switch, in its preferences.
    public static let switchKey = "BoomRenewAutomatically"

    private(set) var now: Date = Date()
    private(set) var state: InstallState? = nil
    private(set) var xcodeProfile: ProfileSummary? = nil
    private(set) var record: RenewerRecord
    private(set) var activity: RenewerActivity = .idle
    private(set) var decision: Decision? = nil
    public private(set) var autoRenew: Bool

    let configuration: AppConfiguration
    private let host: RenewerHost
    private let files: RenewerFiles
    private let log: FileLog
    private let notifier: Notifier
    private let probes: Probes
    @ObservationIgnored private var loop: Task<Void, Never>? = nil
    @ObservationIgnored private var ticker: Task<Void, Never>? = nil
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)? = nil
    @ObservationIgnored private var checking: Bool = false
    @ObservationIgnored private var unreachableSince: Date? = nil
    @ObservationIgnored private var lastNote: String? = nil

    public init(configuration: AppConfiguration, host: RenewerHost) {
        let log = FileLog(url: configuration.paths.logFile)
        self.configuration = configuration
        self.host = host
        self.log = log
        self.files = RenewerFiles(configuration: configuration, log: log)
        self.notifier = Notifier(log: log, isAllowed: configuration.postsNotices)
        self.probes = Probes(configuration: configuration, log: log)
        switch host {
        case .ownApp:
            let record = RenewerRecord.load(from: configuration.paths.recordFile)
            self.record = record
            self.autoRenew = record.autoRenew
        case .boomBoom(let defaults):
            self.record = RenewerRecord()
            self.autoRenew = defaults.bool(forKey: Self.switchKey)
        }
    }

    // MARK: What the menu shows

    var expiry: ExpiryInfo? { Expiry.resolve(state: state, profile: xcodeProfile) }

    var situation: Situation {
        Situation(
            now: now, expires: expiry?.expires, hasBuild: state?.buildSnapshot != nil, autoRenew: autoRenew,
            unmovedExpiry: record.unmovedExpiry, lastAutomaticFailure: record.lastAutomaticFailure,
            automaticFailures: record.automaticFailures)
    }

    var stage: Stage { configuration.policy.stage(situation) }

    private var facts: MenuFacts {
        MenuFacts(
            now: now, expiry: expiry, stage: stage, decision: decision, renewing: activity.isRenewing,
            waitsForExpiry: configuration.policy.waitsForExpiry(situation), lastAttempt: record.lastAttempt,
            installedAt: state?.installedAt)
    }

    public var words: MenuWords { Words.menu(facts) }
    public var panelWords: PanelWords { Words.panel(facts, activity: activity) }

    public var isRenewing: Bool { activity.isRenewing }
    public var canRenewNow: Bool { activity == .idle && state?.buildSnapshot != nil }
    /// Off while another app does the renewing.
    public var canSwitch: Bool { activity != .elsewhere }

    // MARK: Starting

    /// Called once at launch; the work starts when the app's run loop does.
    public func start() {
        Task { await self.begin() }
    }

    private func begin() async {
        let timing = configuration.policy.timing == .beforeExpiry
            ? "from 1 day before the end date" : "right after the end date"
        log.write(
            "Started. Renew Automatically is \(autoRenew ? "on" : "off"); renewals run \(timing). "
                + "Repository: \(configuration.repository.path(percentEncoded: false))")
        if !FileManager.default.isExecutableFile(atPath: configuration.renewScript.path(percentEncoded: false)) {
            log.write("scripts/renew.sh wasn't found in that repository, so nothing can be renewed.")
        }
        await refresh()
        if checksByItself { notifier.requestPermission() }
        observeWake()
        startTicker()
        scheduleChecks(after: configuration.policy.startDelay)
    }

    /// BoomBoom leaves everything alone until its switch is on; the renewer's own app also warns while its is off.
    private var checksByItself: Bool {
        if case .ownApp = host { return true }
        return autoRenew
    }

    private func observeWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.didWake() }
        }
    }

    private func didWake() {
        log.write("Woke from sleep: checking in a minute.")
        unreachableSince = nil
        scheduleChecks(after: configuration.policy.wakeDelay)
    }

    /// The check loop: after `delay`, then every 30 minutes or at the next edge (RenewalPolicy.nextCheck).
    private func scheduleChecks(after delay: TimeInterval) {
        loop?.cancel()
        guard checksByItself else { return }
        loop = Task { [weak self] in
            var wait = delay
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                await self.check()
                wait = max(5, self.nextCheck().timeIntervalSinceNow)
            }
        }
    }

    private func nextCheck() -> Date {
        configuration.policy.nextCheck(after: Date(), expires: expiry?.expires, stage: stage)
    }

    /// Once a minute the count moves on, and what a run by hand or the other app wrote or took is seen.
    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                await self.refresh()
            }
        }
    }

    public func refresh() async {
        await reload()
        await settle()
    }

    func reload() async {
        let dates = await files.dates()
        now = Date()
        if dates.state != state { state = dates.state }
        if dates.xcodeProfile != xcodeProfile { xcodeProfile = dates.xcodeProfile }
    }

    /// BoomBoom's hold on the lock follows what it has to do, and shows when the other app has it. The other app's
    /// lock is settled for life before it starts.
    private func settle() async {
        guard case .boomBoom = host else { return }
        let standing = await files.settle(holding: autoRenew || activity.isRenewing)
        if let newer = standing.record, newer != record { record = newer }
        let next = activity.after(standing.isHeldElsewhere ? .lockHeldElsewhere : .lockFree)
        if next != activity { activity = next }
    }

    // MARK: The menu's actions

    public func setAutoRenew(_ on: Bool) {
        guard canSwitch, autoRenew != on else { return }
        autoRenew = on
        log.write("Renew Automatically turned \(on ? "on" : "off").")
        switch host {
        case .ownApp:
            record.autoRenew = on
            saveRecord()
            if on { scheduleChecks(after: 2) }
        case .boomBoom(let defaults):
            defaults.set(on, forKey: Self.switchKey)
            if on { notifier.requestPermission() }
            scheduleChecks(after: 2)
            Task { await self.settle() }
        }
    }

    public func renewNow() {
        guard canRenewNow else { return }
        Task { await self.renew(automatic: false, device: nil) }
    }

    // MARK: The check (at login, on wake, every 30 minutes)

    func check() async {
        guard !checking, !activity.isRenewing else { return }
        checking = true
        defer { checking = false }
        await refresh()
        guard activity == .idle else { return }
        let stage = self.stage
        var phone: Reachability? = nil
        switch stage {
        case .due, .lastDay:
            phone = await probes.phone(preferring: state?.buildDevice)
        default:
            break
        }
        now = Date()
        let expires = expiry?.expires
        let decided = configuration.policy.decide(
            stage: stage, phone: phone, unreachableFor: unreachableTime(phone),
            alreadyNotified: record.wasNotified(.unreachable, for: expires))
        decision = decided
        note(stage, decided, phone)
        switch decided {
        case .renew(let device) where autoRenew: // finding the iPhone takes a while: it may be off by now
            await renew(automatic: true, device: device)
        case .waitForPhone(notify: true):
            if let expires {
                post(.unreachable, Copy.unreachableNotice(when: whenWords(expires), expired: expires <= now), for: expires)
            }
        default:
            break
        }
        if case .noBuild = stage, let expires, configuration.policy.isLastDay(now: now, expires: expires),
           !record.wasNotified(.noBuild, for: expires) {
            post(.noBuild, Copy.noBuildNotice(when: whenWords(expires), expired: expires <= now), for: expires)
        }
    }

    /// How long the iPhone has been out of reach, across checks (reset when it is seen, and on wake).
    private func unreachableTime(_ phone: Reachability?) -> TimeInterval? {
        switch phone {
        case nil:
            return nil
        case .some(.reachable), .some(.several):
            unreachableSince = nil
            return nil
        default:
            let since = unreachableSince ?? Date()
            unreachableSince = since
            return Date().timeIntervalSince(since)
        }
    }

    /// A check's line goes to the log only when it differs from the last one.
    private func note(_ stage: Stage, _ decision: Decision, _ phone: Reachability?) {
        var line = "Check: \(LogWords.stage(stage)); \(LogWords.decision(decision))"
        if let phone { line += "; iPhone \(LogWords.phone(phone))" }
        guard line != lastNote else { return }
        lastNote = line
        log.write(line)
    }

    // MARK: Renewing

    private func renew(automatic: Bool, device chosen: String?) async {
        guard activity == .idle else { return }
        activity = activity.after(.started)
        await refresh()
        guard activity.isRenewing else { return }
        await runRenewal(automatic: automatic, device: chosen)
        activity = activity.after(.ended)
        now = Date()
        await settle()
        if !automatic { scheduleChecks(after: 60) }
    }

    private func runRenewal(automatic: Bool, device chosen: String?) async {
        let startedAt = Date()
        let before = expiry?.expires
        guard let snapshot = state?.shortSnapshot else {
            refuse(.noBuild, automatic: automatic, at: startedAt, before: before)
            return
        }
        var target = chosen
        if target == nil {
            // Renew Now checks the iPhone first, as an automatic renewal does.
            switch await probes.phone(preferring: state?.buildDevice) {
            case .reachable(let found, _):
                target = found.identifier
            case .several:
                refuse(.severalPhones, automatic: automatic, at: startedAt, before: before)
                return
            default:
                refuse(.noIPhone, automatic: automatic, at: startedAt, before: before)
                return
            }
        }
        guard let device = target else { return }

        log.write("Renewing (\(automatic ? "automatic" : "Renew Now")): snapshot \(snapshot) on iPhone \(device).")
        let sink = log
        let result = await Runner.run(configuration.renewal(["--device", device]) { [weak self] line in
            sink.write(line)
            guard let step = RenewScript.step(in: line) else { return }
            // In the order the lines came, which a task for each would not promise.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.reach(step) } }
        })
        let finishedAt = Date()
        if let failure = result.launchFailure { log.write("renew.sh couldn't start: \(failure)") }
        let outcome = RenewScript.outcome(
            status: result.status, output: result.lines, timedOut: result.timedOut,
            couldNotStart: result.launchFailure != nil)

        await reload()
        var after: Date? = nil
        if outcome.succeeded {
            if let recorded = state?.profileExpires, let installedAt = state?.installedAt,
               installedAt >= startedAt.addingTimeInterval(-5) {
                after = recorded
            } else if case .renewed(let printed) = outcome {
                after = printed
            }
        }
        let moved = RenewalPolicy.dateMoved(before: before, after: after)
        let stillExpired = after.map { $0 <= finishedAt } ?? false
        let succeeded = outcome.succeeded && !stillExpired
        let message = succeeded ? nil : (outcome.succeeded ? Copy.stillExpired : Copy.reason(outcome))
        // Another renewal running only means "later"; the rest count as failures.
        let failed = !succeeded && (outcome.worthANotice || stillExpired)

        record.lastAttempt = RenewerRecord.Attempt(
            at: startedAt, finishedAt: finishedAt, automatic: automatic, succeeded: succeeded, message: message,
            expiryBefore: before, expiryAfter: after, dateMoved: moved)
        if succeeded {
            record.lastAutomaticFailure = nil
            record.automaticFailures = 0
            if moved == false, let after {
                // Xcode kept its cached profile: renewing again waits for this end date.
                record.unmovedExpiry = after
            } else if moved == true {
                record.unmovedExpiry = nil
            }
        } else if automatic, failed {
            record.lastAutomaticFailure = startedAt
            record.automaticFailures += 1
        }
        saveRecord()

        let minutes = max(1, Int((finishedAt.timeIntervalSince(startedAt) / 60).rounded()))
        if succeeded {
            let change = moved == false
                ? "the end date didn't move (\(LogWords.date(after)))"
                : "end date \(LogWords.date(before)) -> \(LogWords.date(after))"
            log.write("Renewed in about \(minutes) min: \(change).")
        } else {
            log.write("Couldn't renew (exit \(result.status), about \(minutes) min): \(message ?? Copy.seeLog)")
            let lines = result.lines.errorLines.isEmpty ? result.lines.tail : result.lines.errorLines
            for line in lines.suffix(15) { log.write("  " + line) }
            if automatic, failed, let expires = expiry?.expires, !record.wasNotified(.failed, for: expires) {
                let words = Copy.failedNotice(
                    reason: message ?? Copy.seeLog, when: whenWords(expires), expired: expires <= Date())
                post(.failed, words, for: expires)
            }
        }
    }

    private func reach(_ step: RenewalStep) {
        activity = activity.after(.reached(step))
    }

    /// Renew Now that didn't start renew.sh: the reason becomes the last result.
    private func refuse(_ refusal: Refusal, automatic: Bool, at startedAt: Date, before: Date?) {
        record.lastAttempt = RenewerRecord.Attempt(
            at: startedAt, finishedAt: Date(), automatic: automatic, succeeded: false,
            message: Copy.reason(refusal), expiryBefore: before)
        saveRecord()
        log.write("Didn't renew: \(Copy.reason(refusal))")
    }

    // MARK: Notices and the record

    private func post(_ notice: Notice, _ words: NoticeWords, for expires: Date) {
        notifier.post(notice, words: words)
        record.markNotified(notice, for: expires)
        saveRecord()
        log.write("Notified: \(words.title)")
    }

    private func whenWords(_ date: Date) -> String {
        TimeWords.when(date, now: Date(), calendar: .current, locale: .current)
    }

    private func saveRecord() {
        files.save(record)
    }
}
