import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// "My Top 100": the songs the listener plays most, ranked, and kept on the phone by themselves. Everything on it is
/// on the phone, so it opens with no connection and signed out.
struct TopSongsScreen: View {
    @Environment(AppServices.self) private var services

    private var listening: ListeningStore { services.listening }

    var body: some View {
        page
            .background(BoomColor.background.ignoresSafeArea())
            #if os(iOS)
            .navigationTitle(ListeningShelves.topTitle)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem(placement: .barTrailing) { options }
            }
            .onAppear { services.topSharing?.lookSoon() }
    }

    #if os(macOS)
    private var page: some View {
        let top = listening.top
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if top.isEmpty {
                    nothing
                } else {
                    header(top)
                    TrackTable(
                        top.map(\.song), lead: .rank,
                        detail: TrackDetail(kind: .plays, width: 56, texts: top.map { TopSongsText.plays($0.plays) }),
                        source: ListeningShelves.topSource,
                        action: TrackMenuAction(
                            title: "Remove from Top 100", systemImage: "minus.circle",
                            applies: { !services.downloads.isStandalone($0.videoId) },
                            perform: { songs in for song in songs { listening.keepOut(song.videoId) } }))
                    footer
                }
            }
            .pageTitle(ListeningShelves.topTitle)
            .padding(.bottom, 24)
        }
    }
    #else
    private var page: some View {
        let top = listening.top
        return List {
            if top.isEmpty {
                nothing.plainListRow()
            } else {
                header(top).plainListRow()
                ForEach(Array(top.enumerated()), id: \.element.id) { index, listen in
                    KeptSongRow(
                        song: listen.song, rank: index + 1, fact: TopSongsText.plays(listen.plays),
                        state: arriving(listen.id), mode: .normal(onTap: { play(top.map(\.song), from: index) }),
                        name: "top100")
                        .songListRow()
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            // A song the listener downloaded themselves stays in the list whatever is kept out.
                            if !services.downloads.isStandalone(listen.id) {
                                // Not `downloads.remove`: the next play would bring the song back. Kept out, it stays out.
                                Button("Remove from Top 100", systemImage: "minus.circle", role: .destructive) {
                                    listening.keepOut(listen.id)
                                }
                                // The app tints its controls white, as white as the label.
                                .tint(BoomColor.destructive)
                            }
                        }
                }
                footer.plainListRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
    }

    /// Only a song on its way shows a sign: which ones wait for a turn, the line at the top counts.
    private func arriving(_ id: String) -> DownloadItem.State? {
        let state = services.downloads.state(of: id)
        return state == .waiting ? nil : state
    }
    #endif

    private var nothing: some View {
        MessageView(
            "Nothing here yet", message: "Play some songs and your top 100 builds itself.", systemImage: "chart.bar")
    }

    private func play(_ songs: [Song], from index: Int, shuffled: Bool? = nil) {
        services.player.play(songs: songs, startAt: index, source: ListeningShelves.topSource, shuffled: shuffled)
    }

    private func header(_ top: [Listen]) -> some View {
        let keeps = listening.keepsTopDownloaded
        let progress = TopProgress.of(top, store: services.downloads)
        let isWaiting = keeps && services.downloads.isWaitingForWiFi
        return VStack(alignment: .leading, spacing: 14) {
            if let line = progress.progressLine(keeps: keeps) {
                HStack(spacing: 8) {
                    if keeps, services.downloads.pendingCount > 0, !isWaiting {
                        ProgressView().controlSize(.mini)
                    }
                    Text(line)
                        .font(BoomFont.itemSubtitle.monospacedDigit())
                        .foregroundStyle(BoomColor.textSecondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("top100.progress")
            }
            ListPlayButtons(name: "top100") { shuffled in
                let songs = top.map(\.song)
                play(songs, from: shuffled ? songs.indices.randomElement() ?? 0 : 0, shuffled: shuffled)
            }
            if isWaiting { WiFiWaitingBanner(offersMobileData: false) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BoomMetrics.margin)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private var footer: some View {
        Text(TopSongsText.footer(
            keeps: listening.keepsTopDownloaded, leavesOutBengali: listening.leavesOutBengali,
            sharing: services.topSharing?.status))
            .font(BoomFont.caption)
            .foregroundStyle(BoomColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, BoomMetrics.margin)
            .padding(.vertical, 20)
            .accessibilityIdentifier("top100.footer")
    }

    private var options: some View {
        Menu("Options", systemImage: "ellipsis") {
            Toggle("Keep on this \(DeviceText.device)", isOn: Binding(
                get: { listening.keepsTopDownloaded }, set: { listening.keepsTopDownloaded = $0 }))
                .accessibilityIdentifier("top100.keep")
            if services.topSharing != nil {
                Toggle(isOn: Binding(get: { listening.sharesTop }, set: { listening.sharesTop = $0 })) {
                    Text("Same list on all my devices")
                    Text("Makes a private playlist in your own YouTube Music account")
                }
                    .accessibilityIdentifier("top100.share")
            }
            // The same setting as in Settings: it applies to every download.
            Toggle("Download everything \(DeviceText.overMeteredNetwork)", isOn: Binding(
                get: { services.downloads.isMobileDataAllowed }, set: { services.downloads.isMobileDataAllowed = $0 }))
                .accessibilityIdentifier("top100.mobileData")
        }
        .toolbarMenu()
        .help("Options")
        .accessibilityIdentifier("top100.options")
    }
}
