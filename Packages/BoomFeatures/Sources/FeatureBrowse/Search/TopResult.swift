import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The search's best match as one large row: the picture, name and kind open it (a song plays), the yellow button
/// plays it, and the ellipsis has the rest.
struct TopResultRow: View {
    let item: MusicItem

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var likeOverride: LikeStatus?

    private var actions: ItemActions { ItemActions(services: services, navigator: navigator) }

    private var isCurrent: Bool {
        item.song.map { $0.videoId == services.player.current?.videoId } ?? false
    }

    var body: some View {
        // At the accessibility text sizes the buttons go under the name: beside it they left it a few letters.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            Button {
                actions.tap(item)
            } label: {
                HStack(spacing: 14) {
                    ArtworkView(
                        item.artwork, width: item.isVideo ? 128 : 80, height: 80,
                        cornerRadius: BoomMetrics.cardRadius, isCircle: item.isArtist)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.title)
                                .font(.system(.title3, weight: .semibold))
                                .foregroundStyle(isCurrent ? BoomColor.accent : BoomColor.textPrimary)
                                .lineLimit(2)
                            if item.isExplicit { ExplicitBadge() }
                        }
                        Text(item.subtitle)
                            .font(BoomFont.itemSubtitle)
                            .foregroundStyle(BoomColor.textSecondary)
                            .lineLimit(2)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityHint(item.song == nil ? "Opens" : "Plays")
            HStack(spacing: 4) {
                AccentPlayButton(size: BoomMetrics.iconButton, label: "Play \(item.title)") { actions.play(item) }
                Menu {
                    menu
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(BoomColor.textSecondary)
                        .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More actions for \(item.title)")
            }
            // The dots end at the margin, not the space around them that takes the tap.
            .padding(.trailing, -(BoomMetrics.minimumTarget - 20) / 2)
        }
        .padding(.horizontal, BoomMetrics.margin)
        .contextMenu { menu }
    }

    @ViewBuilder
    private var menu: some View {
        if item.song == nil {
            Button("Shuffle", systemImage: "shuffle") { actions.play(item, shuffled: true) }
        }
        ItemMenu(item, likeOverride: $likeOverride)
    }
}
