import Foundation
import RenewerCore

/// Where the repository and its script are, and how long each step may take.
public struct AppConfiguration: Sendable {
    /// BoomBoom's repository: renew.sh runs from its `scripts/`.
    public var repository: URL
    public var paths: RenewerPaths
    /// The iPhone app's bundle id (App/Base.xcconfig), for the Xcode-profile fallback before renew.sh has run.
    public var bundleId = "io.github.tohin003.BoomBoom"
    public var policy = RenewalPolicy()
    /// Xcode for every subprocess, set per process and never through the global xcode-select.
    var developerDir = "/Applications/Xcode.app/Contents/Developer"
    /// A renewal is stopped after this long (renew.sh has its own, shorter limits; this is the last resort).
    var renewTimeout: TimeInterval = 40 * 60
    var probeTimeout: TimeInterval = 90
    /// Runs devicectl for the check before a renewal. A test run names a stand-in, which finds a made-up iPhone.
    public var xcrun = URL(filePath: "/usr/bin/xcrun")
    /// Off in a test run: it logs the words of a notification instead of showing it on the person's screen.
    public var postsNotices = true

    public init(repository: URL, paths: RenewerPaths) {
        self.repository = repository
        self.paths = paths
    }

    var renewScript: URL { repository.appending(path: "scripts/renew.sh") }

    /// The Info.plist key both install scripts fill with the repository's path.
    static let repositoryKey = "BoomBoomRepository"

    /// One run of renew.sh, from the repository and on the files this configuration names.
    func renewal(_ arguments: [String], onLine: (@Sendable (String) -> Void)? = nil) -> RunRequest {
        var environment = Runner.environment(developerDir: developerDir)
        environment[RenewerPaths.supportFolderVariable] = paths.supportFolderPath
        return RunRequest(
            executable: renewScript, arguments: arguments, environment: environment, directory: repository,
            timeout: renewTimeout, streamsLines: true, onLine: onLine)
    }

    /// For BoomBoom itself, which renews only where Mac/install.sh put it: that is what names the repository in its
    /// Info.plist. Any other build (a test copy among them) gets nil here, looks nowhere else, and so has nothing it
    /// could run.
    public static func installed(
        info: [String: Any]? = Bundle.main.infoDictionary,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppConfiguration? {
        guard let named = info?[repositoryKey] as? String, named.hasPrefix("/") else { return nil }
        return AppConfiguration(
            repository: URL(filePath: named, directoryHint: .isDirectory),
            paths: RenewerPaths.standard(
                home: URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory), environment: environment))
    }

    /// The repository is `--repo PATH`, else the app's Info.plist, else `BOOMBOOM_REPO`, else the nearest folder
    /// above the executable that holds scripts/renew.sh (a development run from Renewer/.build).
    public static func resolve(arguments: [String], environment: [String: String], bundle: Bundle) -> AppConfiguration {
        let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
        var candidates: [String] = []
        if let index = arguments.firstIndex(of: "--repo"), index + 1 < arguments.count {
            candidates.append(arguments[index + 1])
        }
        if let named = bundle.object(forInfoDictionaryKey: repositoryKey) as? String { candidates.append(named) }
        if let named = environment["BOOMBOOM_REPO"] { candidates.append(named) }
        let repository = candidates.first(where: { !$0.isEmpty }).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? bundle.executableURL.flatMap { findRepository(above: $0) }
            ?? URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        return AppConfiguration(
            repository: repository, paths: RenewerPaths.standard(home: home, environment: environment))
    }

    static func findRepository(above executable: URL) -> URL? {
        var folder = executable.deletingLastPathComponent()
        for _ in 0..<10 {
            let script = folder.appending(path: "scripts/renew.sh").path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: script) { return folder }
            let parent = folder.deletingLastPathComponent()
            if parent.path(percentEncoded: false) == folder.path(percentEncoded: false) { return nil }
            folder = parent
        }
        return nil
    }
}
