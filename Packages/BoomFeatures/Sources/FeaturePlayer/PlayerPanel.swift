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
            await request.result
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

/// The pulled-up panel over the player with "Up next", "Lyrics" and "Related".
struct PanelHost: View {
    @Environment(OverlayModel.self) private var model
    @State private var drag: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            if let tab = model.panel {
                Color.black.opacity(0.35 * (1 - min(drag / 400, 1)))
                    .ignoresSafeArea()
                    .onTapGesture { model.setPanel(nil) }
                    .transition(.opacity)
                PanelSheet(tab: tab, onHeaderDrag: headerDrag)
                    .offset(y: max(drag, 0))
                    .transition(.move(edge: .bottom))
            }
        }
        .onChange(of: model.panel) { _, panel in
            if panel != nil { drag = 0 }
        }
    }

    private var headerDrag: AnyGesture<Void> {
        AnyGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { value in
                    let dy = value.translation.height
                    drag = dy >= 0 ? dy : -pow(-dy, 0.6)
                }
                .onEnded { value in
                    if value.translation.height > 120 || value.predictedEndTranslation.height > 320 {
                        model.setPanel(nil)
                    } else {
                        withAnimation(.spring(duration: 0.35, bounce: 0.2)) { drag = 0 }
                    }
                }
                .map { _ in () })
    }
}

private struct PanelSheet: View {
    let tab: NowPlayingPanel
    let onHeaderDrag: AnyGesture<Void>

    @Environment(OverlayModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                Capsule()
                    .fill(Color.white.opacity(0.3))
                    .frame(width: 36, height: 5)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
                PanelNowPlayingRow()
                    .padding(.horizontal, BoomMetrics.margin)
                    .padding(.vertical, 6)
                tabs
            }
            .contentShape(Rectangle())
            .gesture(onHeaderDrag)

            Rectangle().fill(BoomColor.separator).frame(height: 1)

            Group {
                switch tab {
                case .upNext: UpNextView()
                case .lyrics: LyricsPanel()
                case .related: RelatedPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16, style: .continuous)
                .fill(BoomColor.surface)
                .ignoresSafeArea(edges: .bottom)
                .shadow(color: .black.opacity(0.4), radius: 20, y: -4)
        }
        .padding(.top, 8)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(NowPlayingPanel.allCases, id: \.self) { item in
                Button {
                    model.setPanel(item)
                } label: {
                    Text(item.title)
                        .font(.system(.footnote, weight: .bold))
                        .kerning(0.6)
                        .foregroundStyle(item == tab ? BoomColor.textPrimary : BoomColor.textTertiary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if item == tab {
                                Capsule()
                                    .fill(BoomColor.accent)
                                    .frame(width: 44, height: 3)
                                    .matchedGeometryEffect(id: "underline", in: underline)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item == tab ? .isSelected : [])
            }
        }
        .padding(.horizontal, BoomMetrics.margin)
    }

    @Namespace private var underline
}

/// The song and a play button at the top of the panel, so the player stays in reach while the panel covers it.
private struct PanelNowPlayingRow: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        let player = services.player
        HStack(spacing: 12) {
            ArtworkView(player.current?.artwork ?? .empty, width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "")
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(BoomColor.textPrimary)
                    .lineLimit(1)
                Text(player.current?.artistLine ?? "")
                    .font(BoomFont.itemSubtitle)
                    .foregroundStyle(BoomColor.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            IconButton(
                systemName: player.isPlayingOrAboutTo ? "pause.fill" : "play.fill",
                label: player.isPlayingOrAboutTo ? "Pause" : "Play", size: 22
            ) { player.togglePlayPause() }
                .contentTransition(.symbolEffect(.replace))
            IconButton(systemName: "forward.end.fill", label: "Next", size: 20) { player.next() }
                .disabled(!player.hasNext)
                .opacity(player.hasNext ? 1 : 0.4)
        }
    }
}

/// A centred message for an empty or failed tab.
struct PanelMessage: View {
    let systemImage: String
    let text: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 36))
                .foregroundStyle(BoomColor.textTertiary)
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
