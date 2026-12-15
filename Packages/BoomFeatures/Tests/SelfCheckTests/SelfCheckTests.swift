import FeatureBrowse
import FeaturePlayer
import Testing

/// Runs each self-check of the screens, one at a time (some time their answers); a test fails on any line that is
/// not a "PASS".
@MainActor
@Suite(.serialized)
struct SelfCheckTests {
    @Test func browse() async { expectAllPass(await BrowseSelfCheck.run()) }
    @Test func library() async { expectAllPass(await LibrarySelfCheck.run()) }
    @Test func player() async { expectAllPass(await PlayerSelfCheck.run()) }
    #if os(macOS)
    @Test func window() async { expectAllPass(await WindowSelfCheck.run()) }
    #endif

    private func expectAllPass(_ lines: [String]) {
        #expect(!lines.isEmpty)
        for line in lines where !line.hasPrefix("PASS") {
            Issue.record("\(line)")
        }
    }
}
