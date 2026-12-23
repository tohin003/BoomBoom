#if os(macOS)
import AppKit
import BoomPlayer
import CryptoKit
import Synchronization

/// The way of a newer version's disk image to the Downloads folder. Changed only by `next(_:)`.
enum UpdateDownload: Equatable, Sendable {
    case none
    case fetching(AppRelease, attempt: Int, percent: Int)
    /// Checked, in the Downloads folder, and opened.
    case ready(AppRelease, URL)
    case failed(AppRelease, Failure)

    enum Failure: Error, Equatable {
        case notFetched
        /// Not the file that was released: its size or its checksum differs. It has been deleted.
        case damaged
        case notSaved
    }

    enum Event {
        case started(AppRelease, attempt: Int)
        case reached(attempt: Int, percent: Int)
        case ended(attempt: Int, Result<URL, Failure>)
        /// Stopped, or read and closed.
        case closed
    }

    func next(_ event: Event) -> UpdateDownload {
        switch (self, event) {
        case (.fetching, .started): self
        case (_, .started(let release, let attempt)): .fetching(release, attempt: attempt, percent: 0)
        case (.fetching(let release, let running, let old), .reached(let attempt, let percent)) where running == attempt:
            .fetching(release, attempt: attempt, percent: max(old, percent))
        case (.fetching(let release, let running, _), .ended(let attempt, let result)) where running == attempt:
            switch result {
            case .success(let file): .ready(release, file)
            case .failure(let failure): .failed(release, failure)
            }
        case (_, .closed): .none
        case (_, .reached), (_, .ended): self
        }
    }
}

/// Fetches a newer version's disk image, checks it against releases.json and opens it. It installs nothing.
@MainActor
@Observable
final class UpdateDownloader {
    /// Fetches a file of at most that many bytes to a temporary place, saying how many percent have arrived.
    typealias Fetch = @MainActor (URL, Int, @escaping @Sendable (Int) -> Void) async throws -> URL

    private(set) var state = UpdateDownload.none

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let openFile: (URL) -> Void
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    init(folder: URL, fetch: @escaping Fetch, open: @escaping (URL) -> Void) {
        self.folder = folder
        self.fetch = fetch
        openFile = open
    }

    static func live(_ source: UpdateSource) -> UpdateDownloader {
        UpdateDownloader(
            folder: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0],
            fetch: { try await DownloadRun.fetch($0, atMost: $1, source: source, progress: $2) },
            open: { NSWorkspace.shared.open($0) })
    }

    /// Where a download waits until it is checked: a folder of this app's own, so that whatever stays of one that
    /// was cut off by the app's end can be told and removed.
    nonisolated static let waiting = FileManager.default.temporaryDirectory
        .appending(path: "\(Bundle.main.bundleIdentifier ?? "BoomBoom").update", directoryHint: .isDirectory)

    /// Removes what is left there. Only while nothing is being fetched: at the app's start and end.
    static func sweep() { try? FileManager.default.removeItem(at: waiting) }

    /// A second press while it fetches changes nothing.
    func start(_ release: AppRelease) {
        guard let file = release.file else { return }
        let attempt = attempts + 1
        state = state.next(.started(release, attempt: attempt))
        guard case .fetching(_, attempt, _) = state else { return }
        attempts = attempt
        task = Task {
            let result = await bring(release, file, attempt: attempt)
            // Stopped meanwhile: the file is not opened.
            guard case .fetching(_, attempt, _) = state else { return }
            state = state.next(.ended(attempt: attempt, result))
            BoomTrace.note("update download: \(result)")
            openAgain()
        }
    }

    /// Stops the download, or puts what is said about it away.
    func close() {
        state = state.next(.closed)
        task?.cancel()
    }

    func openAgain() {
        if case .ready(_, let file) = state { openFile(file) }
    }

    private func bring(_ release: AppRelease, _ file: AppRelease.File, attempt: Int) async -> Result<URL, UpdateDownload.Failure> {
        let name = "BoomBoom \(release.version)"
        if let kept = await UpdateFile.kept(name: name, as: file, in: folder) { return .success(kept) }
        let arrived: URL
        do {
            arrived = try await fetch(release.url, file.size) { [weak self] percent in
                Task { @MainActor in
                    guard let self else { return }
                    self.state = self.state.next(.reached(attempt: attempt, percent: percent))
                }
            }
        } catch {
            return .failure(error as? UpdateDownload.Failure ?? .notFetched)
        }
        guard !Task.isCancelled else {
            try? FileManager.default.removeItem(at: arrived)
            return .failure(.notFetched)
        }
        return await UpdateFile.keep(arrived, name: name, as: file, in: folder)
    }
}

/// The disk image on disk.
enum UpdateFile {
    /// An earlier download of the same file.
    @concurrent
    static func kept(name: String, as file: AppRelease.File, in folder: URL) async -> URL? {
        places(name, in: folder).prefix { exists($0) }.first { isWhole($0, file) }
    }

    /// Checks a fetched file and moves it to the folder, under a name nothing has there. A wrong one is deleted.
    @concurrent
    static func keep(_ arrived: URL, name: String, as file: AppRelease.File, in folder: URL) async -> Result<URL, UpdateDownload.Failure> {
        defer { try? FileManager.default.removeItem(at: arrived) }
        guard isWhole(arrived, file) else { return .failure(.damaged) }
        guard let place = places(name, in: folder).first(where: { !exists($0) }) else { return .failure(.notSaved) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: arrived, to: place)
            return .success(place)
        } catch {
            return .failure(.notSaved)
        }
    }

    private static func places(_ name: String, in folder: URL) -> [URL] {
        (1...50).map { folder.appending(path: $0 == 1 ? "\(name).dmg" : "\(name) \($0).dmg", directoryHint: .notDirectory) }
    }

    private static func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    private static func isWhole(_ url: URL, _ file: AppRelease.File) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url), (try? handle.seekToEnd()) == UInt64(file.size),
              (try? handle.seek(toOffset: 0)) != nil else { return false }
        defer { try? handle.close() }
        var hash = SHA256()
        while let part = try? handle.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
    }
}

/// One download, with its progress. It writes the file itself: what the system's download task has so far stays in the
/// temporary folder under a name of its own when the app ends.
private final class DownloadRun: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var waiting: CheckedContinuation<URL, any Error>?
        var file: FileHandle?
        var written = 0
        var percent = 0
        var failure: (any Error)?
    }

    private let state = Mutex(State())
    private let place = UpdateDownloader.waiting.appending(path: "\(UUID().uuidString).dmg", directoryHint: .notDirectory)
    private let size: Int
    private let source: UpdateSource
    private let progress: @Sendable (Int) -> Void

    private init(size: Int, source: UpdateSource, progress: @escaping @Sendable (Int) -> Void) {
        self.size = size
        self.source = source
        self.progress = progress
    }

    static func fetch(
        _ url: URL, atMost size: Int, source: UpdateSource, progress: @escaping @Sendable (Int) -> Void
    ) async throws -> URL {
        let run = DownloadRun(size: size, source: source, progress: progress)
        let session = URLSession(configuration: UpdateWire.configuration, delegate: run, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                run.state.withLock { $0.waiting = waiting }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        request.url.map(source.allowsDownload) == true ? request : nil
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            state.withLock { $0.failure = URLError(.badServerResponse) }
            return .cancel
        }
        do {
            try FileManager.default.createDirectory(at: UpdateDownloader.waiting, withIntermediateDirectories: true)
            try Data().write(to: place)
            let file = try FileHandle(forWritingTo: place)
            state.withLock { $0.file = file }
            return .allow
        } catch {
            state.withLock { $0.failure = UpdateDownload.Failure.notSaved }
            return .cancel
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let percent: Int? = state.withLock { state in
            guard state.failure == nil else { return nil }
            state.written += data.count
            // Never more than was announced, whatever the server sends.
            guard state.written <= size else {
                state.failure = UpdateDownload.Failure.damaged
                return nil
            }
            do { try state.file?.write(contentsOf: data) } catch {
                state.failure = UpdateDownload.Failure.notSaved
                return nil
            }
            let percent = Int(state.written * 100 / size)
            guard percent > state.percent else { return nil }
            state.percent = percent
            return percent
        }
        if state.withLock({ $0.failure }) != nil { dataTask.cancel() }
        if let percent { progress(percent) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (waiting, failure) = state.withLock { state in
            try? state.file?.close()
            defer { state.waiting = nil }
            return (state.waiting, state.failure ?? error)
        }
        if let failure {
            try? FileManager.default.removeItem(at: place)
            waiting?.resume(throwing: failure)
        } else {
            waiting?.resume(returning: place)
        }
    }
}
#endif
