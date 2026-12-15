import Foundation
@testable import BoomPlayer

/// The capture broker on a stand-in tab and a clock the test moves: the tab's events go in, and what the broker asks
/// of the page comes out as plain lines (`load T1 a`, `pump T1 1.6`, `cancel T1`, `held true`), each job's token
/// written as T1, T2… in the order they first appear.
@MainActor
final class FakeTab: CaptureTab {
    var phase: HiddenBrowser.TabPhase
    var pageLoadedAt: Date? {
        if case .loaded(let at, _) = phase { return at }
        return nil
    }
    var isSignedIn = false
    var activeProfileID = "default"
    var onEvent: (@MainActor (TapEvent) -> Void)?
    var onPhaseChange: (@MainActor () -> Void)?
    private(set) var log: [String] = []
    private var names: [String: String] = [:]

    init(phase: HiddenBrowser.TabPhase) {
        self.phase = phase
    }

    @discardableResult
    func call(_ expression: String) async -> Any? {
        log.append(line(for: expression))
        return expression.hasPrefix("window.__boom.load(") ? "ok" : nil
    }

    func open(_ url: URL) { log.append("open \(url.absoluteString)") }

    /// The tab's phase changes, as the real tab reports it.
    func turn(to phase: HiddenBrowser.TabPhase) {
        self.phase = phase
        onPhaseChange?()
    }
    func reload() { log.append("reload") }
    func setHeldAwake(_ held: Bool) { log.append("held \(held)") }

    /// The token the broker gave its n-th job (1-based).
    func token(_ number: Int) -> String? {
        names.first { $0.value == "T\(number)" }?.key
    }

    /// A message from the page's script, as `boom-tap.js` posts it.
    func post(_ message: [String: Any]) {
        guard let event = TapEvent(message: message) else { fatalError("not a tab message: \(message)") }
        onEvent?(event)
    }

    func takeLog() -> [String] {
        defer { log = [] }
        return log
    }

    /// `window.__boom.load("…", "a", {…})` as `load T1 a {…}`.
    private func line(for expression: String) -> String {
        var text = expression.replacingOccurrences(of: "window.__boom.", with: "")
        let uuid = /[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}/
        for match in text.matches(of: uuid) {
            let token = String(match.output)
            if names[token] == nil { names[token] = "T\(names.count + 1)" }
        }
        for (token, name) in names { text = text.replacingOccurrences(of: token, with: name) }
        text = text.replacingOccurrences(of: "\"", with: "")
        guard let open = text.firstIndex(of: "("), text.hasSuffix(")") else { return text }
        let name = text[..<open]
        let arguments = text[text.index(after: open)..<text.index(before: text.endIndex)]
        return ([String(name)] + arguments.split(separator: ", ").map(String.init)).joined(separator: " ")
    }
}

/// A broker on a `FakeTab` whose page is loaded (with its player, unless told otherwise), a clock that moves only
/// when told, and a cache in a folder of its own. The broker's timer runs on that clock too: it beats only as the
/// test moves the clock on.
@MainActor
final class CaptureRig {
    @MainActor final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000) {
            didSet { wakeSleepers() }
        }
        private var sleepers: [(until: Date, wake: UnsafeContinuation<Void, Never>)] = []

        /// Returns once the clock has been moved on by `seconds`.
        func sleep(_ seconds: TimeInterval) async {
            let until = now.addingTimeInterval(seconds)
            await withUnsafeContinuation { sleepers.append((until, $0)) }
        }

        private func wakeSleepers() {
            let due = sleepers.filter { $0.until <= now }
            sleepers.removeAll { $0.until <= now }
            for sleeper in due { sleeper.wake.resume() }
        }
    }

    let tab: FakeTab
    let broker: StreamBroker
    let clock = Clock()
    let folder: URL

    var now: Date {
        get { clock.now }
        set { clock.now = newValue }
    }

    init(hasPlayer: Bool = true) {
        tab = FakeTab(phase: .loaded(at: clock.now, hasPlayer: hasPlayer))
        folder = FileManager.default.temporaryDirectory.appending(path: "boom.capture.\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: "boom.capture.\(UUID().uuidString)")!
        broker = StreamBroker(
            browser: tab, cache: AudioCache(folder: folder.appending(path: "cache")),
            downloads: DownloadLibrary(folder: folder.appending(path: "downloads")), defaults: defaults,
            now: { [clock] in clock.now }, sleep: { [clock] in await clock.sleep($0) })
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Lets the broker's queued calls into the page run, then hands back what it asked since the last look.
    func asked() async -> [String] {
        for _ in 0..<20 { await Task.yield() }
        return tab.takeLog()
    }

    /// The player's answer. With `wantsPicture`, the picture the app asked for comes with it, unless `offersPicture`
    /// is false (the player has none in H.264).
    func player(_ token: Int, _ videoId: String, seconds: Double, wantsPicture: Bool = false, offersPicture: Bool = true) {
        var message: [String: Any] = [
            "t": "player", "token": tab.token(token) as Any, "videoId": videoId, "status": "OK",
            "seconds": seconds, "isLive": false, "audio": [] as [Any],
        ]
        if wantsPicture {
            message["wantsPicture"] = true
        }
        if wantsPicture, offersPicture {
            message["picture"] = ["itag": 135, "mime": "video/mp4; codecs=\"avc1.4d401e\"", "width": 854, "height": 480]
        }
        tab.post(message)
    }

    func buffer(_ token: Int, id: Int, mime: String = "audio/mp4; codecs=\"mp4a.40.2\"") {
        tab.post(["t": "buffer", "token": tab.token(token) as Any, "id": id, "mime": mime])
    }

    func append(_ token: Int, id: Int, _ data: Data) {
        tab.post(["t": "append", "token": tab.token(token) as Any, "id": id, "d": data.base64EncodedString()])
    }

    func end(_ token: Int, id: Int) {
        tab.post(["t": "end", "token": tab.token(token) as Any, "id": id])
    }
}
