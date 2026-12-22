import BoomAudio
import Foundation
import Testing
@testable import BoomPlayer

/// The settings screen's totals follow the cache by themselves: nobody calls `refresh()` when a song is kept.
@MainActor
@Suite struct CacheTotalsTests {
    @Test func totalsFollowKeptSongs() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "cache-totals-\(UUID().uuidString)")
        let suite = "cache-totals-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }
        let cache = AudioCache(folder: folder)
        let store = CacheStore(backend: AudioCacheSettings(cache), defaults: defaults)

        let buffer = TrackBuffer()
        for event in try FragmentedMP4Demuxer().feed(MP4.audioHeader() + MP4.audioFragment(first: 0, count: 100)) {
            switch event {
            case .track(let info): buffer.setTrack(info)
            case .packets(let packets): buffer.append(packets)
            }
        }
        buffer.seal()
        let details = CachedTrackDetails(savedAt: Date())

        cache.store("aaaaaaaaaaa", buffer: buffer, details: details)
        try await wait { store.songCount == 1 }
        #expect(store.usedBytes > 0)
        cache.store("bbbbbbbbbbb", buffer: buffer, details: details)
        try await wait { store.songCount == 2 }
        await store.clear()
        #expect(store.songCount == 0)
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }
}
