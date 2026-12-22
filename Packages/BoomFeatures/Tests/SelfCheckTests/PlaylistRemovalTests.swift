import BoomModels
@testable import FeatureBrowse
import Testing

/// Taking a song out of the listener's own playlist from its page.
@MainActor
struct PlaylistRemovalTests {
    @Test func onlyTheSwipedEntryGoes() async throws {
        let api = PreviewMusicAPI(delays: false)
        let model = try await loaded(api)
        let before = try #require(model.state.value?.content.tracks)
        model.remove(before[3], api: api)
        #expect(model.state.value?.content.tracks == Array(before[..<3] + before[4...]))
        // The same swipe again takes nothing more.
        model.remove(before[3], api: api)
        #expect(model.state.value?.content.tracks.count == before.count - 1)
        try await until { api.log.count(prefix: "removeFromPlaylist") == 1 }
        #expect(model.removalNotice == nil)
    }

    @Test func aRefusedRemovalPutsTheSongBackInItsPlace() async throws {
        let api = PreviewMusicAPI(
            delays: false, signedIn: true, failsBrowsing: false, delayOverride: nil,
            failOverride: { call, _ in call == "removeFromPlaylist" })
        let model = try await loaded(api)
        let before = try #require(model.state.value?.content.tracks)
        model.remove(before[3], api: api)
        #expect(model.state.value?.content.tracks.count == before.count - 1)
        try await until { model.removalNotice != nil }
        #expect(model.state.value?.content.tracks == before)
    }

    private func loaded(_ api: PreviewMusicAPI) async throws -> PlaylistModel {
        let model = PlaylistModel(id: "LM")
        model.loadIfNeeded(api: api)
        try await until { model.state.isLoaded }
        return model
    }

    private func until(_ isDone: () -> Bool) async throws {
        for _ in 0..<200 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(isDone())
    }
}
