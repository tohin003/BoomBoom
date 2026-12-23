import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
@testable import FeatureBrowse

private let newest = AppRelease(
    version: "1.1", build: 2, url: URL(string: "https://github.com/tohin003/BoomBoom/releases/download/mac-v1.1/BoomBoom.dmg")!,
    page: URL(string: "https://getboomboom.vercel.app/#mac")!, notes: ["One", "Two"],
    file: .init(sha256: String(repeating: "a", count: 64), size: 12))

private func with(build: Int) -> AppRelease {
    AppRelease(version: "1.\(build)", build: build, url: newest.url, page: newest.page, notes: [], file: newest.file)
}

/// releases.json with `changes` laid over a good entry for the Mac; a nil value leaves that key out.
private func feed(_ changes: [String: Any?] = [:]) -> Data {
    var entry: [String: Any] = [
        "version": "1.1", "build": 2, "date": "2026-12-23", "url": newest.url.absoluteString,
        "sha256": String(repeating: "A", count: 64), "size": 12, "page": newest.page.absoluteString, "notes": ["One", "Two"],
    ]
    for (key, value) in changes { entry[key] = value }
    return try! JSONSerialization.data(withJSONObject: ["mac": entry, "ios": ["build": "broken"]], options: .sortedKeys)
}

private func answer(_ data: Data, build: Int = 1, platform: UpdatePlatform = .mac) -> UpdateAnswer {
    ReleaseFeed.answer(data, platform: platform, ownBuild: build, source: .released)
}

/// What releases.json says to an app.
struct ReleaseFeedTests {
    @Test func onlyAGreaterBuildIsNewer() {
        #expect(answer(feed(), build: 1) == .newer(newest))
        #expect(answer(feed(), build: 2) == .upToDate)
        #expect(answer(feed(), build: 3) == .upToDate)
        #expect(answer(feed(["version": "0.1"]), build: 1) != .upToDate, "the version is not compared")
    }

    @Test func aPlatformNotReleasedYetIsNoUpdate() {
        #expect(answer(Data(#"{"android":{"build":9}}"#.utf8)) == .upToDate)
        #expect(answer(Data(#"{"mac":null}"#.utf8)) == .upToDate)
    }

    @Test func anotherPlatformsMistakeChangesNothing() {
        #expect(answer(feed(), platform: .ios) == .unreadable)
        #expect(answer(feed()) == .newer(newest))
    }

    /// Each key with a value (as JSON) it must not have; nil leaves the key out.
    @Test(arguments: [
        ("build", #""2""#), ("build", "2.5"), ("build", "true"), ("build", "null"), ("build", nil),
        ("version", "1.1"), ("version", #""""#), ("version", #""../../x""#), ("version", #""111111111111111111111""#),
        ("notes", #""One""#), ("notes", "[1]"), ("url", "5"), ("url", #""""#), ("page", nil),
        ("sha256", nil), ("sha256", #""abc""#), ("sha256", "\"" + String(repeating: "g", count: 64) + "\""),
        ("size", nil), ("size", "0"), ("size", "-1"), ("size", #""12""#),
    ] as [(String, String?)])
    func wrongTypesAreNoUpdate(_ key: String, _ json: String?) throws {
        let value = try json.map { try JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) }
        #expect(answer(feed([key: value])) == .unreadable)
    }

    @Test func aDamagedAnswerIsNoUpdate() {
        #expect(answer(Data()) == .unreadable)
        #expect(answer(Data("<html>".utf8)) == .unreadable)
        #expect(answer(Data("[]".utf8)) == .unreadable)
        #expect(answer(Data(#"{"mac":[]}"#.utf8)) == .unreadable)
        #expect(answer(feed().prefix(150)) == .unreadable, "cut off")
        #expect(answer(Data(repeating: UInt8(ascii: "["), count: 60_000)) == .unreadable)
        #expect(answer(Data(#"{"mac":{"build":1e999}}"#.utf8)) == .unreadable)
    }

    @Test func anAnswerOver64KBIsNoUpdate() {
        let padding = ReleaseFeed.largest - feed().count
        #expect(answer(feed() + Data(repeating: 32, count: padding)) == .newer(newest), "the limit itself is fine")
        #expect(answer(feed() + Data(repeating: 32, count: padding + 1)) == .unreadable)
    }

    @Test(arguments: [
        "http://github.com/a.dmg", "https://example.com/a.dmg", "https://github.com.evil.example/a.dmg",
        "https://evilgithub.com/a.dmg", "https://github.com@evil.example/a.dmg", "https://user:pw@github.com/a.dmg",
        "https://github.com:8443/a.dmg", "https://github.com\\.evil.example/a.dmg", "https://raw.github.com/a.dmg", "file:///etc/hosts",
        "http://localhost/a.dmg", "//github.com/a.dmg", "javascript:alert(1)", "https://", "https:///a.dmg",
    ])
    func onlyTheTwoHostsAreOpened(_ address: String) {
        #expect(answer(feed(["url": address])) == .unreadable)
        #expect(answer(feed(["page": address])) == .unreadable)
    }

    @Test func aDownloadMayOnlyGoOnToGitHubsFiles() {
        let source = UpdateSource.released
        #expect(source.allowsDownload(from: URL(string: "https://release-assets.githubusercontent.com/x?sig=1")!))
        #expect(!source.allows(URL(string: "https://release-assets.githubusercontent.com/x")!))
        #expect(!source.allowsDownload(from: URL(string: "http://release-assets.githubusercontent.com/x")!))
        #expect(!source.allowsDownload(from: URL(string: "https://githubusercontent.com.evil.example/x")!))
        #expect(!source.allowsDownload(from: URL(string: "https://evilgithubusercontent.com/x")!))
    }

    @Test func aTestCopyMayBePointedOnlyAtThisMac() {
        #expect(UpdateSource.test("/tmp/releases.json")?.feed == URL(filePath: "/tmp/releases.json"))
        #expect(UpdateSource.test("http://localhost:8123/releases.json")?.allows(URL(string: "http://localhost:8123/a.dmg")!) == true)
        #expect(UpdateSource.test("http://localhost.evil.example/releases.json") == nil)
        #expect(UpdateSource.test("https://example.com/releases.json") == nil)
        #expect(UpdateSource.test("releases.json") == nil)
    }

    @Test func aLongListOfNotesIsCut() {
        guard case .newer(let release) = answer(feed(["notes": Array(repeating: String(repeating: "x", count: 900), count: 50)]))
        else { return #expect(Bool(false)) }
        #expect(release.notes.count == ReleaseFeed.mostNotes)
        #expect(release.notes.allSatisfy { $0.count <= ReleaseFeed.longestNote })
    }

    @Test func theIPhoneNeedsNoChecksum() {
        let data = Data(#"""
        {"ios":{"version":"1.1","build":2,"date":"","url":"https://github.com/tohin003/BoomBoom/archive/refs/tags/apple-v1.1.zip","page":"https://getboomboom.vercel.app/#iphone","notes":[]}}
        """#.utf8)
        guard case .newer(let release) = answer(data, platform: .ios) else { return #expect(Bool(false)) }
        #expect(release.build == 2 && release.file == nil)
    }

    @Test func testCopiesAreToldFromInstalledOnes() {
        for id in ["io.github.boomboom.beacon", "io.github.boomboom.beacon.mac"] { #expect(BuildInfo.isTestCopy(id)) }
        // A friend's own identifier, as install.sh makes it from their team.
        for id in ["io.github.boomboom.app", "io.github.boomboom.app.mac", "io.github.tohin003.BoomBoom.mac",
                   "io.github.boomboom.ta1b2c3d4e5", "io.github.boomboom.ta1b2c3d4e5.mac", ""] {
            #expect(!BuildInfo.isTestCopy(id))
        }
    }
}

/// The allowed moves of `UpdateState`.
struct UpdateStateTests {
    private func checking(_ id: Int, byHand: Bool = false, known: AppRelease? = nil) -> UpdateState {
        .checking(UpdateCheck(id: id, isByHand: byHand, known: known))
    }

    @Test func aSecondCheckDoesNotStart() {
        #expect(checking(1).next(.looks(id: 2, byHand: false)) == checking(1))
        #expect(checking(1).next(.looks(id: 2, byHand: true)) == checking(1, byHand: true), "the press joins the one that runs")
    }

    @Test func anOldAnswerChangesNothing() {
        for state in [.idle, checking(2), .upToDate, .failed, .available(newest, isAsking: true)] {
            #expect(state.next(.answered(id: 1, .upToDate, isQuiet: false)) == state)
            #expect(state.next(.answered(id: 1, .newer(with(build: 9)), isQuiet: false)) == state)
        }
    }

    @Test func aFailureByItselfIsSilentAndForgetsNothing() {
        let failed = UpdateState.Event.answered(id: 1, .unreadable, isQuiet: false)
        #expect(checking(1).next(failed) == .idle)
        #expect(checking(1, byHand: true).next(failed) == .failed)
        #expect(checking(1, known: newest).next(failed) == .available(newest, isAsking: false))
    }

    @Test func aQuestionOnScreenStaysUntilItIsAnswered() {
        let asking = UpdateState.available(newest, isAsking: true)
        #expect(asking.next(.looks(id: 2, byHand: false)) == asking)
        #expect(asking.next(.putOff) == .available(newest, isAsking: false))
        #expect(UpdateState.upToDate.next(.putOff) == .upToDate)
    }
}

@MainActor
struct UpdateStoreTests {
    /// The world around a store: what the feed answers, the clock, and what is kept.
    @MainActor
    final class World {
        var answer: Result<Data, any Error> = .success(feed())
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var later: UpdateLater?
        var asked = 0
        var waits: [Duration] = []
        var waitsLeft = 0
        /// Holds the feed's answer back until it is let go.
        var isHeld = false
        var held: CheckedContinuation<Void, Never>?

        func store(build: Int = 1) -> UpdateStore {
            UpdateStore(
                source: .released, platform: .mac, ownBuild: build,
                load: { _ in try await self.load() }, later: { self.later }, keepLater: { self.later = $0 }, now: { self.now },
                sleep: { duration in try await self.wait(duration) })
        }

        func load() async throws -> Data {
            asked += 1
            if isHeld { await withCheckedContinuation { held = $0 } }
            return try answer.get()
        }

        func wait(_ duration: Duration) throws {
            guard waitsLeft > 0 else { throw CancellationError() }
            waitsLeft -= 1
            waits.append(duration)
        }
    }

    @Test func aNewerBuildIsAskedAbout() async {
        let store = World().store()
        await store.look(byHand: false)
        #expect(store.state == .available(newest, isAsking: true))
    }

    @Test func byHandTheSettingsAnswerInPlaceOfTheQuestion() async {
        let store = World().store()
        await store.look(byHand: true)
        #expect(store.state == .available(newest, isAsking: false))
    }

    @Test func noNetworkIsSilentUnlessAsked() async {
        let world = World()
        world.answer = .failure(URLError(.notConnectedToInternet))
        let store = world.store()
        await store.look(byHand: false)
        #expect(store.state == .idle)
        await store.look(byHand: true)
        #expect(store.state == .failed)
    }

    @Test func laterIsSilentFor24HoursAlsoAfterARestart() async {
        let world = World()
        var store = world.store()
        await store.look(byHand: false)
        store.putOff()
        world.now += 24 * 3600 - 1
        store = world.store()
        await store.look(byHand: false)
        #expect(store.state == .available(newest, isAsking: false), "Settings still shows it")
        world.now += 1
        await store.look(byHand: false)
        #expect(store.state == .available(newest, isAsking: true))
    }

    @Test func aStillNewerBuildAsksAtOnce() async {
        let world = World()
        let store = world.store()
        await store.look(byHand: false)
        store.putOff()
        world.answer = .success(feed(["build": 3]))
        await store.look(byHand: false)
        guard case .available(let release, isAsking: true) = store.state else { return #expect(Bool(false)) }
        #expect(release.build == 3)
    }

    @Test func aClockSetBackDoesNotKeepItSilent() async {
        let world = World()
        world.later = UpdateLater(build: 2, since: world.now + 90 * 24 * 3600)
        let store = world.store()
        await store.look(byHand: false)
        #expect(store.state == .available(newest, isAsking: true))
    }

    @Test func twoChecksAtOnceAreOneRequest() async {
        let world = World()
        world.isHeld = true
        let store = world.store()
        let first = Task { await store.look(byHand: false) }
        while world.held == nil { await Task.yield() }
        await store.look(byHand: true)
        #expect(world.asked == 1)
        world.held?.resume()
        await first.value
        #expect(world.asked == 1)
        #expect(store.state == .available(newest, isAsking: false))
    }

    @Test func itLooksAfter10SecondsAndThenEvery6Hours() async {
        let world = World()
        world.answer = .success(feed(["build": 1]))
        world.waitsLeft = 4
        let store = world.store()
        store.start()
        store.start()
        await store.timer?.value
        #expect(world.waits == [.seconds(10), .seconds(6 * 3600), .seconds(6 * 3600), .seconds(6 * 3600)])
        #expect(world.asked == 4)
        #expect(store.state == .upToDate)
    }
}

/// The request itself, against a stubbed network.
@Suite(.serialized)
struct UpdateWireTests {
    private static let feedURL = UpdateSource.released.feed

    @Test func itIsAPlainGet() async throws {
        Stub.replies.withLock { $0 = [Self.feedURL: .init(status: 200, body: feed())] }
        let data = try await UpdateWire.load(Self.feedURL, source: .released, session: Stub.session())
        #expect(data == feed())
        let request = try #require(Stub.sent.withLock { $0.last })
        #expect(request.httpMethod == "GET" && request.url == Self.feedURL)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "BoomBoom")
    }

    @Test(arguments: [404, 500, 204, 304])
    func anotherStatusFails(_ status: Int) async {
        Stub.replies.withLock { $0 = [Self.feedURL: .init(status: status, body: feed())] }
        await #expect(throws: (any Error).self) {
            try await UpdateWire.load(Self.feedURL, source: .released, session: Stub.session())
        }
    }

    @Test func aHugeAnswerIsNotReadToItsEnd() async {
        Stub.replies.withLock { $0 = [Self.feedURL: .init(status: 200, body: Data(repeating: 32, count: 5_000_000))] }
        await #expect(throws: (any Error).self) {
            try await UpdateWire.load(Self.feedURL, source: .released, session: Stub.session())
        }
    }

    @Test func itFollowsNoAddressToAnotherHost() async {
        let evil = URL(string: "https://evil.example/releases.json")!
        Stub.replies.withLock {
            $0 = [Self.feedURL: .init(status: 302, body: Data(), location: evil), evil: .init(status: 200, body: feed())]
        }
        await #expect(throws: (any Error).self) {
            try await UpdateWire.load(Self.feedURL, source: .released, session: Stub.session())
        }
    }
}

final class Stub: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var body: Data
        var location: URL?
    }

    static let replies = Mutex<[URL: Reply]>([:])
    static let sent = Mutex<[URLRequest]>([])

    static func session() -> URLSession {
        let configuration = UpdateWire.configuration
        configuration.protocolClasses = [Stub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.sent.withLock { $0.append(request) }
        guard let url = request.url, let reply = Self.replies.withLock({ $0[url] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let headers = ["Content-Length": "\(reply.body.count)"].merging(reply.location.map { ["Location": $0.absoluteString] } ?? [:]) { $1 }
        guard let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: headers) else { return }
        if let location = reply.location {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

#if os(macOS)
@MainActor
struct UpdateDownloadTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "BoomUpdate-\(UUID().uuidString)")
    private let image = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    private var release: AppRelease {
        AppRelease(
            version: "1.1", build: 2, url: newest.url, page: newest.page, notes: [],
            file: .init(sha256: SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined(), size: image.count))
    }

    private final class Opened { var files: [URL] = [] }

    private func downloader(delivers data: Data, opened: Opened, fetched: @escaping @MainActor (URL) -> Void = { _ in }) -> UpdateDownloader {
        let work = folder.appending(path: "work")
        return UpdateDownloader(folder: folder.appending(path: "Downloads"), fetch: { _, _, progress in
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let file = work.appending(path: UUID().uuidString)
            try data.write(to: file)
            progress(50)
            await fetched(file)
            return file
        }, open: { opened.files.append($0) })
    }

    private var downloads: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Downloads").path)) ?? []).sorted()
    }

    @Test func aGoodFileGoesToDownloadsAndIsOpened() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let opened = Opened()
        let downloader = downloader(delivers: image, opened: opened)
        downloader.start(release)
        await downloader.task?.value
        guard case .ready(_, let file) = downloader.state else { return #expect(Bool(false), "\(downloader.state)") }
        #expect(try Data(contentsOf: file) == image)
        #expect(file.lastPathComponent == "BoomBoom 1.1.dmg" && opened.files == [file])
    }

    @Test func aWrongChecksumDeletesTheFileAndSaysSo() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        var damaged = image
        damaged[7] ^= 1
        let opened = Opened()
        var arrived: URL?
        let downloader = downloader(delivers: damaged, opened: opened) { arrived = $0 }
        downloader.start(release)
        await downloader.task?.value
        #expect(downloader.state == .failed(release, .damaged))
        #expect(arrived.map { FileManager.default.fileExists(atPath: $0.path) } == false)
        #expect(downloads.isEmpty && opened.files.isEmpty)
    }

    @Test func aCutOffFileIsDamaged() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = downloader(delivers: image.dropLast(), opened: Opened())
        downloader.start(release)
        await downloader.task?.value
        #expect(downloader.state == .failed(release, .damaged) && downloads.isEmpty)
    }

    @Test func aFileOfTheListenersIsNeverReplaced() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = folder.appending(path: "Downloads/BoomBoom 1.1.dmg")
        try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: own)
        let downloader = downloader(delivers: image, opened: Opened())
        downloader.start(release)
        await downloader.task?.value
        #expect(downloads == ["BoomBoom 1.1 2.dmg", "BoomBoom 1.1.dmg"])
        #expect(try Data(contentsOf: own) == Data("mine".utf8))
    }

    @Test func theSameFileIsNotFetchedTwice() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        var fetches = 0
        let opened = Opened()
        let downloader = downloader(delivers: image, opened: opened) { _ in fetches += 1 }
        downloader.start(release)
        downloader.start(release)
        await downloader.task?.value
        downloader.start(release)
        await downloader.task?.value
        #expect(fetches == 1 && opened.files.count == 2 && downloads.count == 1)
    }

    @Test func aStoppedDownloadStaysStopped() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let opened = Opened()
        var stop: (() -> Void)?
        let downloader = downloader(delivers: image, opened: opened) { _ in stop?() }
        stop = { downloader.close() }
        downloader.start(release)
        let task = downloader.task
        await task?.value
        #expect(downloader.state == .none && opened.files.isEmpty && downloads.isEmpty)
    }

    @Test func lateProgressChangesNothing() {
        let fetching = UpdateDownload.fetching(newest, attempt: 2, percent: 40)
        #expect(fetching.next(.reached(attempt: 1, percent: 90)) == fetching)
        #expect(fetching.next(.reached(attempt: 2, percent: 30)) == fetching, "it never goes back")
        #expect(fetching.next(.ended(attempt: 1, .failure(.damaged))) == fetching)
        #expect(UpdateDownload.none.next(.reached(attempt: 2, percent: 90)) == .none)
    }
}

/// The real download code against a server on this Mac that stops after a fifth.
@Suite(.serialized)
@MainActor
struct UpdateLeftoverTests {
    private static func temporary() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        let own = (try? FileManager.default.contentsOfDirectory(atPath: UpdateDownloader.waiting.path)) ?? []
        return Set(names.filter { $0.hasPrefix("CFNetworkDownload") || $0.hasPrefix("BoomBoom-") } + own)
    }

    private func slowServer() async throws -> (NWListener, URL) {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                let head = "HTTP/1.1 200 OK\r\nContent-Length: 10000000\r\nContent-Type: application/octet-stream\r\n\r\n"
                connection.send(content: Data(head.utf8) + Data(count: 2_200_000), completion: .idempotent)
            }
        }
        await withCheckedContinuation { ready in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: .global())
        }
        return (listener, URL(string: "http://localhost:\(listener.port!.rawValue)/a.dmg")!)
    }

    @Test func aCancelledDownloadLeavesNoFile() async throws {
        let (listener, url) = try await slowServer()
        defer { listener.cancel() }
        let release = AppRelease(
            version: "0.0-test", build: 2, url: url, page: newest.page, notes: [],
            file: .init(sha256: String(repeating: "a", count: 64), size: 10_000_000))
        let before = Self.temporary()
        let downloader = UpdateDownloader.live(try #require(UpdateSource.test(url.absoluteString)))
        downloader.start(release)
        for _ in 0..<500 {
            if case .fetching(_, _, let percent) = downloader.state, percent >= 20 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .fetching(_, _, let percent) = downloader.state else { return #expect(Bool(false), "\(downloader.state)") }
        #expect(percent >= 20)
        downloader.close()
        await downloader.task?.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.temporary().subtracting(before).isEmpty)
    }

    @Test func theStartRemovesWhatAKilledAppLeftAndNothingElse() throws {
        let files = FileManager.default
        let left = UpdateDownloader.waiting.appending(path: "\(UUID().uuidString).dmg")
        let other = files.temporaryDirectory.appending(path: "BoomBoom-somebody-\(UUID().uuidString).dmg")
        defer { try? files.removeItem(at: other) }
        try files.createDirectory(at: UpdateDownloader.waiting, withIntermediateDirectories: true)
        try Data("half".utf8).write(to: left)
        try Data("kept".utf8).write(to: other)
        let store = UpdateStore(
            source: .released, platform: .mac, ownBuild: 1, load: { _ in throw CancellationError() }, later: { nil },
            keepLater: { _ in }, sleep: { _ in throw CancellationError() })
        store.start()
        #expect(!files.fileExists(atPath: left.path))
        #expect(files.fileExists(atPath: other.path))
    }

    @Test func onlyTheReleasedCopyIsOfferedTheDiskImage() {
        #expect(UpdateStore.offersDownload(to: "io.github.boomboom.app.mac"))
        for id in ["io.github.tohin003.BoomBoom.mac", "io.github.boomboom.ta1b2c3d4e5.mac", "io.github.boomboom.beacon.mac",
                   "io.github.boomboom.app.mac.dev", "", nil] as [String?] {
            #expect(!UpdateStore.offersDownload(to: id))
        }
    }
}
#endif
