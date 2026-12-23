import BoomPlayer
import Foundation

/// What the app knows about a newer version. Changed only by `next(_:)`.
public enum UpdateState: Equatable, Sendable {
    /// Nothing is known.
    case idle
    case checking(UpdateCheck)
    /// A newer version is there; `isAsking` while the question about it is on screen.
    case available(AppRelease, isAsking: Bool)
    case upToDate
    /// The listener asked, and there was no answer to go by.
    case failed

    enum Event {
        case looks(id: Int, byHand: Bool)
        /// `isQuiet`: the listener said "Later" to that version not long ago.
        case answered(id: Int, UpdateAnswer, isQuiet: Bool)
        /// The question was answered, with "Later" or with a download.
        case putOff
    }

    func next(_ event: Event) -> UpdateState {
        switch (self, event) {
        case (.checking(var check), .looks(_, let byHand)):
            check.isByHand = check.isByHand || byHand
            return .checking(check)
        case (.available(_, isAsking: true), .looks): return self
        case (_, .looks(let id, let byHand)): return .checking(UpdateCheck(id: id, isByHand: byHand, known: release))
        case (.checking(let check), .answered(let id, let answer, let isQuiet)) where check.id == id:
            switch answer {
            // Asked for by hand, the settings show it where the listener is looking.
            case .newer(let release): return .available(release, isAsking: !check.isByHand && !isQuiet)
            case .upToDate: return .upToDate
            case .unreadable: return check.known.map { .available($0, isAsking: false) } ?? (check.isByHand ? .failed : .idle)
            }
        case (.available(let release, _), .putOff): return .available(release, isAsking: false)
        case (_, .answered), (_, .putOff): return self
        }
    }

    /// The newer version known so far.
    var release: AppRelease? {
        switch self {
        case .available(let release, _): release
        case .checking(let check): check.known
        case .idle, .upToDate, .failed: nil
        }
    }
}

public struct UpdateCheck: Equatable, Sendable {
    let id: Int
    var isByHand: Bool
    /// The newer version an earlier check found.
    let known: AppRelease?
}

/// The version the listener said "Later" to, and when.
struct UpdateLater: Codable, Equatable {
    static let silence: TimeInterval = 24 * 3600

    let build: Int
    let since: Date

    func isQuiet(about release: AppRelease, at now: Date) -> Bool {
        // A clock set back since then does not make the silence longer.
        release.build == build && now >= since && now.timeIntervalSince(since) < Self.silence
    }
}

/// Finds out by itself that a newer version of the app was released. One per app.
@MainActor
@Observable
public final class UpdateStore {
    typealias Load = @MainActor (URL) async throws -> Data
    typealias Sleep = @MainActor (Duration) async throws -> Void

    public private(set) var state = UpdateState.idle
    #if os(macOS)
    let download: UpdateDownloader
    /// Whether this copy may offer the disk image; every other one is sent to the page.
    let offersDownload: Bool
    #endif

    @ObservationIgnored private let source: UpdateSource
    @ObservationIgnored private let platform: UpdatePlatform
    @ObservationIgnored private let ownBuild: Int
    @ObservationIgnored private let load: Load
    @ObservationIgnored private let later: () -> UpdateLater?
    @ObservationIgnored private let keepLater: (UpdateLater) -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private var lastID = 0
    @ObservationIgnored private(set) var timer: Task<Void, Never>?

    init(
        source: UpdateSource, platform: UpdatePlatform, ownBuild: Int, load: @escaping Load,
        later: @escaping () -> UpdateLater?, keepLater: @escaping (UpdateLater) -> Void,
        now: @escaping () -> Date = { .now }, sleep: @escaping Sleep
    ) {
        self.source = source
        self.platform = platform
        self.ownBuild = ownBuild
        self.load = load
        self.later = later
        self.keepLater = keepLater
        self.now = now
        self.sleep = sleep
        #if os(macOS)
        download = .live(source)
        offersDownload = Self.offersDownload(to: Bundle.main.bundleIdentifier)
        #endif
    }

    /// The running app's own.
    public convenience init(source: UpdateSource) {
        #if os(macOS)
        let platform = UpdatePlatform.mac
        #else
        let platform = UpdatePlatform.ios
        #endif
        let defaults = UserDefaults.standard, key = "updates.later"
        self.init(
            // A build without a readable number is never told to update.
            source: source, platform: platform, ownBuild: Int(BuildInfo.build) ?? .max,
            load: { try await UpdateWire.load($0, source: source) },
            later: { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(UpdateLater.self, from: $0) } },
            keepLater: { defaults.set(try? JSONEncoder().encode($0), forKey: key) },
            sleep: { try await Task.sleep(for: $0, tolerance: $0 / 20) })
    }

    /// Looks 10 seconds from now and then every 6 hours, as long as the app runs.
    public func start() {
        guard timer == nil else { return }
        #if os(macOS)
        UpdateDownloader.sweep()
        #endif
        timer = Task { [weak self, sleep] in
            var wait = Duration.seconds(10)
            while (try? await sleep(wait)) != nil, let self {
                await self.look(byHand: false)
                wait = .seconds(6 * 3600)
            }
        }
    }

    public func look(byHand: Bool) async {
        let id = lastID + 1
        state = state.next(.looks(id: id, byHand: byHand))
        guard case .checking(let check) = state, check.id == id else { return }
        lastID = id
        let data = try? await load(source.feed)
        let answer = data.map { ReleaseFeed.answer($0, platform: platform, ownBuild: ownBuild, source: source) } ?? .unreadable
        var isQuiet = false
        if case .newer(let release) = answer { isQuiet = later()?.isQuiet(about: release, at: now()) == true }
        state = state.next(.answered(id: id, answer, isQuiet: isQuiet))
        BoomTrace.note("update check: \(state.traceName)")
    }

    /// The question was answered: 24 hours of silence about that version.
    func putOff() {
        guard let release = state.release else { return }
        keepLater(UpdateLater(build: release.build, since: now()))
        state = state.next(.putOff)
    }

    #if os(macOS)
    /// Fetches the newer version's disk image, which also answers the question.
    func fetch() {
        guard offersDownload, let release = state.release else { return }
        putOff()
        download.start(release)
    }

    /// Only the copy other people download: its disk image, dragged over a copy somebody built themselves, would change
    /// that one's identifier and with it its data folders.
    nonisolated static func offersDownload(to identifier: String?) -> Bool { identifier == "io.github.boomboom.app.mac" }

    /// For the app's end: a download on its way stops and nothing of it stays.
    public func quit() {
        download.close()
        UpdateDownloader.sweep()
    }
    #endif
}

private extension UpdateState {
    var traceName: String {
        switch self {
        case .idle: "no answer"
        case .checking: "checking"
        case .available(let release, let isAsking): "build \(release.build)\(isAsking ? ", asking" : "")"
        case .upToDate: "up to date"
        case .failed: "failed"
        }
    }
}
