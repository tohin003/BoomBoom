import Foundation

/// The request for releases.json: a plain GET, without cookies, identifiers or parameters.
enum UpdateWire {
    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // In place of the system's own, which say its version and the listener's languages.
        configuration.httpAdditionalHeaders = ["User-Agent": "BoomBoom", "Accept-Language": "en"]
        return configuration
    }

    /// The answer's body. Throws for a status other than 200, and as soon as the body is longer than `ReleaseFeed.largest`.
    @concurrent
    static func load(_ url: URL, source: UpdateSource, session: URLSession? = nil) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        let session = session ?? {
            let configuration = configuration
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 30
            return URLSession(configuration: configuration)
        }()
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: FollowsOnly(allowed: source.allows))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= ReleaseFeed.largest else { throw URLError(.dataLengthExceedsMaximum) }
        }
        return data
    }
}

/// Follows a server to another address only when that one is allowed too. Refused, its own answer (a 302) is the last one.
private final class FollowsOnly: NSObject, URLSessionTaskDelegate {
    let allowed: @Sendable (URL) -> Bool

    init(allowed: @escaping @Sendable (URL) -> Bool) { self.allowed = allowed }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        request.url.map(allowed) == true ? request : nil
    }
}
