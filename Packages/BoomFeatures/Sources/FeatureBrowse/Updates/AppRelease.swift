import Foundation

/// A released version of the app, as releases.json describes it.
public struct AppRelease: Equatable, Sendable {
    let version: String
    let build: Int
    let url: URL
    let page: URL
    let notes: [String]
    /// What the downloaded file must be. The iPhone's has none: the listener's Mac builds it.
    let file: File?

    struct File: Equatable, Sendable {
        let sha256: String
        let size: Int
    }
}

public enum UpdatePlatform: String, Sendable {
    case mac, ios
}

/// Where releases are looked up, and which addresses may be opened or downloaded; every other one counts as malformed.
public struct UpdateSource: Sendable {
    let feed: URL
    let isTest: Bool

    public static let released = UpdateSource(
        feed: URL(string: "https://getboomboom.vercel.app/releases.json")!, isTest: false)

    /// For a test copy: a file by its whole path, or an address on this Mac.
    public static func test(_ address: String) -> UpdateSource? {
        if address.hasPrefix("/") { return UpdateSource(feed: URL(filePath: address), isTest: true) }
        guard let url = URL(string: address), isOnThisMac(url) else { return nil }
        return UpdateSource(feed: url, isTest: true)
    }

    func allows(_ url: URL) -> Bool {
        (isTest && Self.isOnThisMac(url)) || Self.isPlain(url) && ["github.com", "getboomboom.vercel.app"].contains(Self.host(url))
    }

    /// Also where GitHub sends a download on to: it keeps the files of its releases on hosts of their own.
    func allowsDownload(from url: URL) -> Bool {
        allows(url) || Self.isPlain(url) && Self.host(url).hasSuffix(".githubusercontent.com")
    }

    private static func isPlain(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.user() == nil && url.password() == nil && [nil, 443].contains(url.port)
    }

    private static func isOnThisMac(_ url: URL) -> Bool {
        url.scheme == "http" && url.user() == nil && ["localhost", "127.0.0.1"].contains(host(url))
    }

    private static func host(_ url: URL) -> String { url.host()?.lowercased() ?? "" }
}

/// What a look at releases.json found.
enum UpdateAnswer: Equatable, Sendable {
    case newer(AppRelease)
    case upToDate
    /// No answer, or not one to go by.
    case unreadable
}

/// Reads releases.json. What it holds came over the network: anything but a whole, well-formed entry is no update.
enum ReleaseFeed {
    /// The longest answer that is read, in bytes.
    static let largest = 64 * 1024
    static let mostNotes = 8
    static let longestNote = 160

    static func answer(_ data: Data, platform: UpdatePlatform, ownBuild: Int, source: UpdateSource) -> UpdateAnswer {
        guard data.count <= largest else { return .unreadable }
        let decoder = JSONDecoder()
        decoder.userInfo[platformKey] = platform.rawValue
        guard let feed = try? decoder.decode(Feed.self, from: data) else { return .unreadable }
        // A platform that is left out has not been released yet.
        guard let entry = feed.entry else { return .upToDate }
        guard let release = release(entry, platform: platform, source: source) else { return .unreadable }
        return release.build > ownBuild ? .newer(release) : .upToDate
    }

    private static func release(_ entry: Entry, platform: UpdatePlatform, source: UpdateSource) -> AppRelease? {
        // The version becomes part of a file's name.
        guard entry.version.count <= 20, entry.version.wholeMatch(of: /[0-9][0-9A-Za-z.\-]*/) != nil,
              let url = address(entry.url, source), let page = address(entry.page, source) else { return nil }
        var file: AppRelease.File?
        if platform == .mac {
            guard let sha256 = entry.sha256?.lowercased(), sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil,
                  let size = entry.size, size > 0 else { return nil }
            file = .init(sha256: sha256, size: size)
        }
        return AppRelease(
            version: entry.version, build: entry.build, url: url, page: page,
            notes: entry.notes.prefix(mostNotes).map { String($0.prefix(longestNote)) }, file: file)
    }

    private static func address(_ text: String, _ source: UpdateSource) -> URL? {
        URL(string: text, encodingInvalidCharacters: false).flatMap { source.allows($0) ? $0 : nil }
    }

    private static let platformKey = CodingUserInfoKey(rawValue: "platform")!

    /// Only this platform's entry: a mistake in another one is not this app's.
    private struct Feed: Decodable {
        let entry: Entry?

        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: any Decoder) throws {
            let platform = decoder.userInfo[platformKey] as? String ?? ""
            entry = try decoder.container(keyedBy: Key.self).decodeIfPresent(Entry.self, forKey: Key(stringValue: platform))
        }
    }

    private struct Entry: Decodable {
        let version: String
        let build: Int
        let url: String
        let page: String
        let notes: [String]
        let sha256: String?
        let size: Int?
    }
}
