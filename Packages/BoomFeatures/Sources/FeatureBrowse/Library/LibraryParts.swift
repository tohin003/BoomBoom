import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

extension View {
    /// The hairline between two rows: from `start` (where the words begin) to the margin. The last row of a list has none.
    func hairline(from start: CGFloat, isShown: Bool = true) -> some View {
        overlay(alignment: .bottom) {
            if isShown {
                BoomColor.separator
                    .frame(height: 0.5)
                    .padding(.leading, start)
                    .padding(.trailing, BoomMetrics.margin)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The hairline under a row with a cover.
    func rowHairline(isShown: Bool = true, isVideo: Bool = false) -> some View {
        let cover = isVideo ? BoomMetrics.rowCover * 16 / 9 : BoomMetrics.rowCover
        return hairline(from: BoomMetrics.margin + cover + BoomMetrics.rowSpacing, isShown: isShown)
    }
}

/// What a screen of personal data says while nobody is signed in.
struct SignedOutView: View {
    let title: String
    let message: String

    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: 40))
                    .foregroundStyle(BoomColor.textTertiary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.title3, weight: .semibold))
                    .foregroundStyle(BoomColor.textPrimary)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(BoomFont.itemSubtitle)
                    .foregroundStyle(BoomColor.textSecondary)
                    .multilineTextAlignment(.center)
            }
            Button(DeviceText.title("Sign in")) { navigator.signIn() }
                .buttonStyle(FilledPillButtonStyle())
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

/// The two rows pinned above the playlists: "New playlist" and "Liked music".
struct PinnedRow: View {
    enum Kind {
        case newPlaylist
        case likedMusic
    }

    let kind: Kind
    let action: () -> Void

    @Environment(\.boomRowInset) private var inset
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: BoomMetrics.rowSpacing) {
                cover
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(BoomFont.itemTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    Text(subtitle)
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(BoomColor.textSecondary)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(kind == .newPlaylist ? "Opens a form" : "Opens")
        .padding(.horizontal, inset)
        .frame(minHeight: BoomMetrics.rowCover + 8)
        .hoverHighlight(inset: max(0, inset - 8))
    }

    private var title: String {
        kind == .newPlaylist ? "New playlist" : DeviceText.title("Liked music")
    }

    private var subtitle: String {
        kind == .newPlaylist ? "Name it, then add songs" : "Songs you've liked"
    }

    @ViewBuilder
    private var cover: some View {
        let shape = RoundedRectangle(cornerRadius: BoomMetrics.coverRadius)
        switch kind {
        case .newPlaylist:
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(BoomColor.textPrimary)
                .frame(width: BoomMetrics.rowCover, height: BoomMetrics.rowCover)
                .background(BoomColor.surfaceRaised, in: shape)
        case .likedMusic:
            Image(systemName: "hand.thumbsup.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(BoomColor.onAccent)
                .frame(width: BoomMetrics.rowCover, height: BoomMetrics.rowCover)
                .background(
                    LinearGradient(
                        colors: [BoomColor.accent, BoomColor.accentDeep], startPoint: .topLeading,
                        endPoint: .bottomTrailing),
                    in: shape)
        }
    }
}

private extension PlaylistItem {
    /// The second line among other playlists, where "Playlist" says nothing: whose it is and how long.
    var libraryLine: String {
        let line = MusicItem.playlist(self).subtitle, kind = "Playlist • "
        return line.hasPrefix(kind) ? String(line.dropFirst(kind.count)) : line
    }
}

/// A playlist of the listener's own as a row: the menu adds Edit and Delete to the usual entries.
struct OwnPlaylistRow: View {
    let playlist: PlaylistItem
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @Environment(\.boomRowInset) private var inset
    @Environment(\.dynamicTypeSize) private var typeSize

    private var item: MusicItem { .playlist(playlist) }

    var body: some View {
        HStack(spacing: BoomMetrics.rowSpacing) {
            Button {
                ItemActions(services: services, navigator: navigator).tap(item)
            } label: {
                HStack(spacing: BoomMetrics.rowSpacing) {
                    ArtworkView(playlist.artwork, width: BoomMetrics.rowCover)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.title)
                            .font(BoomFont.itemTitle)
                            .foregroundStyle(BoomColor.textPrimary)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        Text(playlist.libraryLine)
                            .font(BoomFont.itemSubtitle)
                            .foregroundStyle(BoomColor.textSecondary)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens")

            Menu {
                OwnPlaylistMenu(playlist: playlist, onEdit: onEdit, onDelete: onDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(BoomColor.textSecondary)
                    .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More actions for \(playlist.title)")
            .padding(.trailing, -10)
        }
        .padding(.horizontal, inset)
        .frame(minHeight: BoomMetrics.rowCover + 8)
        .hoverHighlight(inset: max(0, inset - 8))
        .contextMenu {
            OwnPlaylistMenu(playlist: playlist, onEdit: onEdit, onDelete: onDelete)
        }
    }
}

/// A playlist of the listener's own as a card in the grid.
struct OwnPlaylistCard: View {
    let playlist: PlaylistItem
    let width: CGFloat
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    private var item: MusicItem { .playlist(playlist) }

    var body: some View {
        Button {
            ItemActions(services: services, navigator: navigator).tap(item)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ArtworkView(playlist.artwork, width: width, cornerRadius: BoomMetrics.cardRadius)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.title)
                        .font(BoomFont.cardTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(playlist.libraryLine)
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(BoomColor.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: width, alignment: .leading)
            }
            .frame(width: width, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens")
        .contextMenu {
            OwnPlaylistMenu(playlist: playlist, onEdit: onEdit, onDelete: onDelete)
        }
    }
}

/// The usual item menu, then Edit and Delete.
struct OwnPlaylistMenu: View {
    let playlist: PlaylistItem
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        ItemMenu(.playlist(playlist))
        Section {
            Button("Edit", systemImage: "pencil", action: onEdit)
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}
