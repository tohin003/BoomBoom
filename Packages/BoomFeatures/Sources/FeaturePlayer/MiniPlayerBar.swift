#if os(iOS)
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The song in the tab bar's accessory: cover, title, artist, play/pause and next, or only cover, title and play/pause
/// once the bar has shrunk. Tapping it opens the full player; swiping it sideways skips.
public struct MiniPlayerBar: View {
    private let onExpand: () -> Void

    @Environment(AppServices.self) private var services
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.displayScale) private var displayScale
    /// How far the song is pushed sideways. Springs back by itself when the finger lifts or the system takes the
    /// touch away.
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.35, bounce: 0.15)))
    private var swipe: CGFloat = 0
    /// Counts the skips, for the tap felt with each.
    @State private var skips = 0

    public init(onExpand: @escaping () -> Void) {
        self.onExpand = onExpand
    }

    public var body: some View {
        let player = services.player
        let isInline = placement == .inline
        HStack(spacing: 4) {
            if let song = player.current {
                HStack(spacing: 10) {
                    ArtworkView(song.artwork, width: isInline ? 26 : 32, cornerRadius: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        MarqueeText(text: song.title, font: .system(.subheadline, weight: .semibold), speed: 26)
                        if !isInline {
                            Text(song.artistLine)
                                .font(.system(.caption))
                                .foregroundStyle(BoomColor.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    // The bar keeps its height at every text size: beyond this the two lines no longer fit in it.
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
                .offset(x: swipe)
                .opacity(1 - min(abs(swipe) / 220, 0.6))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onExpand)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(song.title), \(song.artistLine)")
                .accessibilityHint("Opens the player")
                .accessibilityIdentifier("miniplayer.song")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Next song") { player.next() }
                .accessibilityAction(named: "Previous song") { player.previous() }

                MiniPlayButton(player: player)
                if !isInline {
                    IconButton(systemName: "forward.fill", label: "Next", size: 18) {
                        skips += 1
                        player.next()
                    }
                    .disabled(!player.hasNext)
                    .opacity(player.hasNext ? 1 : 0.4)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .gesture(swipeGesture(player))
        .sensoryFeedback(.impact(weight: .light), trigger: skips)
        // The player this opens into finds the cover and its colours there.
        .task(id: player.current?.artwork) {
            await CoverColors.shared.load(player.current?.artwork)
            let pixels = Int(CoverCarousel.drawnWidth * displayScale)
            if let cover = player.current?.artwork.url(pixelWidth: pixels), !Task.isCancelled {
                _ = try? await ImagePipeline.shared.image(for: cover)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniplayer")
    }

    private func swipeGesture(_ player: PlayerStore) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($swipe) { value, swipe, _ in
                let dx = value.translation.width, dy = value.translation.height
                if abs(dx) > abs(dy) { swipe = dx * 0.9 }
            }
            .onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                if dy < -40, abs(dy) > abs(dx) {
                    onExpand()
                } else if dx < -70 || value.predictedEndTranslation.width < -180 {
                    if player.hasNext {
                        skips += 1
                        player.next()
                    }
                } else if dx > 70 || value.predictedEndTranslation.width > 180 {
                    skips += 1
                    player.previous()
                }
            }
    }
}

private struct MiniPlayButton: View {
    let player: PlayerStore
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            player.togglePlayPause()
        } label: {
            PlayGlyph(player: player, size: 20)
                .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .modifier(PlayButtonWords(player: player))
    }
}
#endif
