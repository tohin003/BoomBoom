import Foundation
import Testing
@testable import RenewerCore

struct ActivityTests {
    @Test func aRenewalRunsFromIdleThroughItsStepsBackToIdle() {
        var activity = RenewerActivity.idle.after(.started)
        #expect(activity == .renewing(.findingPhone))
        activity = activity.after(.reached(.building))
        #expect(activity == .renewing(.building))
        #expect(activity.after(.started) == .renewing(.building), "a second one doesn't start over it")
        #expect(activity.after(.ended) == .idle)
    }

    @Test func aLateLineDoesNotReviveAFinishedRenewal() {
        #expect(RenewerActivity.idle.after(.reached(.installing)) == .idle)
        #expect(RenewerActivity.elsewhere.after(.reached(.installing)) == .elsewhere)
    }

    @Test func nothingStartsWhileTheOtherAppHasTheLock() {
        let elsewhere = RenewerActivity.idle.after(.lockHeldElsewhere)
        #expect(elsewhere == .elsewhere)
        #expect(elsewhere.after(.started) == .elsewhere)
        #expect(elsewhere.after(.lockFree) == .idle)
        #expect(RenewerActivity.renewing(.findingPhone).after(.lockHeldElsewhere) == .elsewhere)
        #expect(RenewerActivity.renewing(.building).after(.lockHeldElsewhere) == .renewing(.building))
    }
}

struct PanelWordsTests {
    private func panel(
        now: Date = Fixture.saturday, expires: Date? = Fixture.expires, auto: Bool = false,
        attempt: RenewerRecord.Attempt? = nil, activity: RenewerActivity = .idle
    ) -> PanelWords {
        let stage = RenewalPolicy(timing: .beforeExpiry).stage(
            Situation(now: now, expires: expires, hasBuild: expires != nil, autoRenew: auto))
        return Words.panel(
            MenuFacts(
                now: now, expiry: expires.map { ExpiryInfo(expires: $0, source: .installedBuild) }, stage: stage,
                lastAttempt: attempt),
            activity: activity, calendar: Fixture.calendar, locale: Fixture.locale)
    }

    @Test func oneLineWhenThereIsNothingToAdd() {
        let words = panel()
        #expect(words.state.hasPrefix("Expires Fri"))
        #expect(words.note == nil)
        #expect(panel(now: Fixture.expires.addingTimeInterval(2.4 * 86_400)).state == "Expired 2 days ago")
    }

    @Test func theNextAutomaticOneIsNamed() {
        #expect(panel(auto: true).note == "Renews in 4 days.")
    }

    @Test func nothingInstalledSaysWhatToDo() {
        let words = panel(expires: nil)
        #expect(words.state == "No end date found")
        #expect(words.note == "Install BoomBoom once with scripts/renew.sh --from-tree.")
    }

    @Test func aFailureSaysWhyAndNamesTheButtonAsThePanelDoes() {
        let attempt = RenewerRecord.Attempt(
            at: Fixture.saturday, automatic: false, succeeded: false, message: Copy.unreachable)
        #expect(panel(attempt: attempt).note
            == "Couldn't renew today at 09:14. Your iPhone wasn't reachable. Connect it, then choose Renew now.")
        let done = RenewerRecord.Attempt(at: Fixture.saturday, automatic: false, succeeded: true)
        #expect(panel(attempt: done).note == "Renewed today at 09:14.")
    }

    @Test func aRenewalNamesItsStepAndTheNoteStaysThroughout() {
        let steps: [RenewalStep] = [.findingPhone, .preparing, .building, .installing]
        let words = steps.map { panel(auto: true, activity: .renewing($0)) }
        #expect(words[2].state == "Renewing: building…")
        #expect(Set(words.map(\.state)).count == 4)
        #expect(Set(words.map(\.note)).count == 1)
    }

    @Test func theOtherRenewerIsNamedInsteadOfAPlan() {
        #expect(panel(auto: true, activity: .elsewhere).note == Copy.panelElsewhere)
    }
}
