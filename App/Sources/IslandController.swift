import ActivityKit
import AppIntents
import BoomIsland
import BoomPlayer
import UIKit

/// Brings the library's button intent into the app's App Intents metadata, so the island's buttons run here.
struct BoomBoomIntents: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [BoomIslandIntents.self] }
}

/// BoomBoom's own Live Activity: the song in the Dynamic Island and on the Lock Screen, with the player's controls.
/// There is at most one. It starts while the app is in front (the system refuses it otherwise) or from one of its
/// own buttons, follows the player from then on, and ends as soon as nothing is loaded.
final class IslandController {
    private let player: PlayerStore
    private let equalizer: EqualizerStore
    /// The activity shown. Only its id is kept: an `Activity` may not cross actors, so each use looks it up afresh.
    private var activityID: String?
    /// The song a start was last tried for. A start the system refuses is not tried again for the same song until
    /// the app comes to the front again or a button is tapped.
    private var triedSong: String?

    private var current: IslandState? { IslandState(player: player, equalizer: equalizer, now: .now) }
    private lazy var outbox = IslandOutbox(
        present: { [weak self] in self?.current },
        deliver: { [weak self] state, mayStart in await self?.deliver(state, mayStart: mayStart) ?? nil })

    init(player: PlayerStore, equalizer: EqualizerStore) {
        self.player = player
        self.equalizer = equalizer
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "BoomIslandDemo") {
            showDemo()
            return
        }
        #endif
        // One left from an earlier launch is taken over; any other is ended.
        let earlier = Activity<BoomIslandAttributes>.activities.map(\.id)
        activityID = earlier.first
        Task { await Self.end(Array(earlier.dropFirst())) }

        IslandHook.handler = { [weak self] command in await self?.run(command) }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // An update refused in the background is not known as refused: send the present state afresh.
                Task { await self.outbox.refresh(mayStart: true, fresh: true) }
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Self.endBeforeExit() }
        }
        // The controller lives as long as the app. A clock tick that changes nothing shown stops in the outbox,
        // before any ActivityKit call.
        Task {
            for await _ in Observations({ IslandState(player: player, equalizer: equalizer, now: .now) }) {
                let inFront = UIApplication.shared.applicationState == .active
                await outbox.refresh(mayStart: inFront && player.current?.videoId != triedSong)
            }
        }
    }

    /// A tap on one of the island's buttons, inside its intent: does it, then makes the island show the outcome.
    private func run(_ command: IslandCommand) async {
        let before = current
        command.run(player: player, equalizer: equalizer)
        // Play and pause take the engine a moment: wait for it, briefly, so the update leaves inside the intent.
        for _ in 0..<10 {
            guard let before, let now = current, now.looksLike(before) else { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await outbox.refresh(mayStart: true, fresh: true)
    }

    /// Run by the outbox only, one at a time: shows `state` and says what the island now shows.
    private func deliver(_ state: IslandState?, mayStart: Bool) async -> IslandState? {
        guard let state else {
            await end()
            return nil
        }
        if let activityID, Self.isShowing(activityID) {
            // An update the system refuses is dropped; the next change sends a fresh one.
            await Self.update(activityID, to: state)
            return state
        }
        activityID = nil
        return mayStart ? await start(state) : nil
    }

    private func start(_ state: IslandState) async -> IslandState? {
        triedSong = player.current?.videoId
        // Never two: whatever is left (ended by the system or dismissed) goes first.
        await Self.end(Activity<BoomIslandAttributes>.activities.map(\.id))
        activityID = (try? Activity.request(attributes: BoomIslandAttributes(), content: Self.content(state)))?.id
        return activityID == nil ? nil : state
    }

    private func end() async {
        triedSong = nil
        guard let ending = activityID else { return }
        activityID = nil
        await Self.end([ending])
    }

    private static func isShowing(_ id: String) -> Bool {
        Activity<BoomIslandAttributes>.activities.contains { $0.id == id && ($0.activityState == .active || $0.activityState == .stale) }
    }

    @concurrent nonisolated private static func update(_ id: String, to state: IslandState) async {
        for activity in Activity<BoomIslandAttributes>.activities where activity.id == id {
            await activity.update(content(state))
        }
    }

    nonisolated private static func content(_ state: IslandState) -> ActivityContent<IslandState> {
        ActivityContent(state: state, staleDate: state.staleDate(sentAt: .now))
    }

    /// A terminating app gets only a moment, and an end is asynchronous: it is waited for here, briefly. A killed
    /// app gets no moment at all; then the stale date makes the island stop claiming the song plays.
    private static func endBeforeExit() {
        let ids = Activity<BoomIslandAttributes>.activities.map(\.id)
        guard !ids.isEmpty else { return }
        let ended = DispatchSemaphore(value: 0)
        Task.detached {
            await end(ids)
            ended.signal()
        }
        _ = ended.wait(timeout: .now() + 2)
    }

    @concurrent nonisolated private static func end(_ ids: [String]) async {
        for activity in Activity<BoomIslandAttributes>.activities where ids.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    #if DEBUG
    /// `-BoomIslandDemo 1`: a made-up paused song with a sleep timer, for pictures of the island on the simulator,
    /// shown once the app is in front. The player is not followed then, so nothing ends it. `2` shows two at once,
    /// which is how the island's minimal look can be seen. `-BoomIslandDemoLook playing|stale|long|custom` shows it
    /// playing, as a stale island draws it, playing an hour-long song, or with the sound tuned by hand.
    private func showDemo() {
        let count = UserDefaults.standard.integer(forKey: "BoomIslandDemo")
        let look = UserDefaults.standard.string(forKey: "BoomIslandDemoLook") ?? ""
        let state = Self.demo(look)
        let content = ActivityContent(state: state, staleDate: state.staleDate(sentAt: .now))
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let live = Activity<BoomIslandAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
                for _ in 0..<max(0, count - live.count) {
                    _ = try? Activity.request(attributes: BoomIslandAttributes(), content: content)
                }
            }
        }
    }

    private static func demo(_ look: String) -> IslandState {
        var state = IslandState(
            title: "Midnight City Lights (Extended Version) – Live at the Royal Albert Hall",
            artist: "The Long Name Orchestra & Friends", isPlaying: false, position: .stopped(at: 83), duration: 247,
            isLiked: true, isShuffled: true, repeatMode: .all, isEqualizerOn: true, presetName: "Bass boost",
            sleep: .at(.now.addingTimeInterval(25 * 60)), hasNext: true)
        switch look {
        case "playing":
            state.isPlaying = true
            state.position = .running(since: .now.addingTimeInterval(-83))
        case "stale":
            state.isPlaying = true
            state.position = .running(since: .now.addingTimeInterval(-83))
            state = state.stale(at: .now)
        case "long":
            state.isPlaying = true
            state.duration = 4000
            state.position = .running(since: .now.addingTimeInterval(-3725))
        case "custom":
            state.presetName = nil
        default:
            break
        }
        return state
    }
    #endif
}
