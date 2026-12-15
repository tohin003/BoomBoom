import Foundation
import Testing
@testable import InnerTube

/// The connection opened at launch says no more about the listener than any other call does.
@Suite struct WarmUpRequestTests {
    @Test func theWarmUpLooksLikeEveryOtherCallAndCarriesNoCookies() throws {
        let request = try #require(InnerTubeClient.warmUpRequest())
        let call = try InnerTubeRequest.make(endpoint: "browse", body: [:], session: InnerTubeSession(clientVersion: "1.2"))
        #expect(request.url?.absoluteString == "https://music.youtube.com/generate_204")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == call.value(forHTTPHeaderField: "User-Agent"))
        #expect(request.value(forHTTPHeaderField: "User-Agent") == InnerTubeSession.desktopSafariUserAgent)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(!request.httpShouldHandleCookies)
    }
}
