import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// What the "Lyrics" and "Related" tabs fetched for a song, kept while the player is open so switching tabs does
/// not fetch again.
@MainActor
@Observable
final class PlayerExtras {
    /// One tab's fetch and the song (video id) it is for. Changed only in `load` and `leave`.
    enum Load<Value: Sendable> {
        case idle
        /// The one request for `song`, shared by every view showing that tab (the Mac's side panel and Now Playing
        /// both show the lyrics); `views` counts those still waiting for it.
        case loading(song: String?, request: Task<Value, Error>, views: Int)
        case loaded(song: String?, Value)
        case failed(song: String?)

        /// What the tab shows while `song` is playing. Content for another song is never shown: it reads as loading
        /// until this song's own arrives.
        func shown(for song: String?) -> Shown<Value> {
            switch self {
            case .loaded(let owner, let value) where owner == song: .loaded(value)
            case .failed(let owner) where owner == song: .failed
            case .idle, .loading, .loaded, .failed: .loading
            }
        }
    }

    enum Shown<Value> {
        case loading
        case loaded(Value)
        case failed
    }

    /// The iPhone's cover is on its way to the corner until then: an answer waits, as making its rows would hold up the
    /// movement. Nil on the Mac, where nothing moves.
    @ObservationIgnored var movesUntil: ContinuousClock.Instant?

    private var lyricsLoad: Load<Lyrics?> = .idle
    private var relatedLoad: Load<[Shelf]> = .idle

    func lyrics(for song: String?) -> Shown<Lyrics?> { lyricsLoad.shown(for: song) }
    func related(for song: String?) -> Shown<[Shelf]> { relatedLoad.shown(for: song) }

    /// Fetches the current song's lyrics unless they are already here. Also the "Try again" action.
    func loadLyrics(_ player: PlayerStore) async {
        await loadLyrics(song: player.current?.videoId) { try await player.lyrics() }
    }

    /// The same with any fetch, for `PlayerSelfCheck`.
    func loadLyrics(song: String?, fetch: @escaping @MainActor () async throws -> Lyrics?) async {
        await load(\.lyricsLoad, song: song, fetch: fetch)
    }

    func loadRelated(_ player: PlayerStore) async {
        await load(\.relatedLoad, song: player.current?.videoId) { try await player.related() }
    }

    private func load<Value: Sendable>(
        _ slot: ReferenceWritableKeyPath<PlayerExtras, Load<Value>>, song: String?,
        fetch: @escaping @MainActor () async throws -> Value
    ) async {
        let request: Task<Value, Error>
        switch self[keyPath: slot] {
        case .loaded(let owner, _) where owner == song:
            return
        case .loading(let owner, let running, let views) where owner == song && !running.isCancelled:
            // Another view asked for this song already: wait for the same answer.
            request = running
            self[keyPath: slot] = .loading(song: song, request: running, views: views + 1)
        case let other:
            // A request for an earlier song is called off; a failed or called-off one is asked again.
            if case .loading(_, let running, _) = other { running.cancel() }
            request = Task { try await fetch() }
            self[keyPath: slot] = .loading(song: song, request: request, views: 1)
        }
        let leave = { @MainActor in self.leave(slot, request) }
        let result = await withTaskCancellationHandler {
            let result = await request.result
            if let movesUntil { try? await Task.sleep(until: movesUntil) }
            return result
        } onCancel: {
            Task { await leave() }
        }
        // Only the request in the slot may land, so a slow answer (or failure) for an earlier song or try is dropped.
        guard case .loading(_, request, _) = self[keyPath: slot] else { return }
        switch result {
        case .success(let value):
            self[keyPath: slot] = .loaded(song: song, value)
        case .failure(let error):
            // Given up because every view left, not failed: the next look fetches again.
            self[keyPath: slot] = request.isCancelled || error is CancellationError ? .idle : .failed(song: song)
        }
    }

    /// A view stopped waiting (its tab closed, or its song changed). The last one to go calls the request off.
    private func leave<Value: Sendable>(
        _ slot: ReferenceWritableKeyPath<PlayerExtras, Load<Value>>, _ request: Task<Value, Error>
    ) {
        guard case .loading(let song, request, let views) = self[keyPath: slot] else { return }
        if views == 1 { request.cancel() }
        self[keyPath: slot] = .loading(song: song, request: request, views: views - 1)
    }
}

/// A centred message for an empty or failed tab.
struct PanelMessage: View {
    var systemImage: String?
    let text: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 36))
                    .foregroundStyle(BoomColor.textSecondary)
            }
            Text(text)
                .font(BoomFont.itemTitle)
                .foregroundStyle(BoomColor.textSecondary)
                .multilineTextAlignment(.center)
            if let retry {
                Button(DeviceText.title("Try again"), action: retry)
                    .font(BoomFont.button)
                    .foregroundStyle(BoomColor.background)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 36)
                    .background(BoomColor.textPrimary, in: Capsule())
                    .frame(minHeight: BoomMetrics.minimumTarget)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
