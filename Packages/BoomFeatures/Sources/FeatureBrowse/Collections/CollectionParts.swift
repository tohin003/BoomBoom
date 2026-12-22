import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// How far a page has scrolled, kept apart from the page's state so only the views that move with it redraw.
@MainActor
@Observable
final class ScrollTracker {
    var offset: CGFloat = 0
    /// The page's own big title has scrolled away (`TrackedTitle`).
    var isTitleShown = false
}

/// The soft, blurred copy of a cover behind an album's or playlist's header, fading into the background and
/// sliding up with the page.
struct CollectionBackdrop: View {
    let artwork: Artwork
    let tracker: ScrollTracker
    var height: CGFloat = 470
    #if os(macOS)
    @State private var width: CGFloat = 0
    #endif

    var body: some View {
        // The cover is drawn small (sharing the header cover's download) and blown up: a blur hides the pixels.
        ArtworkView(artwork, width: 240, cornerRadius: 0)
            .blur(radius: 26, opaque: true)
            .scaleEffect(scale)
            .frame(maxWidth: .infinity)
            #if os(macOS)
            // Up to its height, in whatever room the page has, asking for none: a fixed height set the least height
            // of the page, and as the window's first page in a shorter window its layout never settled (AppKit
            // aborted the app).
            .frame(minHeight: 0, maxHeight: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            #else
            .frame(height: height)
            #endif
            .clipped()
            .opacity(strength)
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: BoomColor.background.opacity(shade), location: 0),
                        .init(color: BoomColor.background.opacity(0.55), location: 0.55),
                        .init(color: BoomColor.background, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            #if os(macOS)
            .risesFromNotchStrip()
            #endif
            .offset(y: -max(0, tracker.offset))
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // As much colour as leaves the grey words readable (4.5 : 1) on a white cover. The Mac's stand higher in the picture.
    #if os(macOS)
    private let strength = 0.6, shade = 0.35
    #else
    private let strength = 0.7, shade = 0.15
    #endif

    /// Large enough to reach every edge.
    private var scale: CGFloat {
        #if os(macOS)
        max(2.6, width / 240 * 1.1)
        #else
        height / 240 * 1.1
        #endif
    }
}

/// An album's, playlist's or artist's two main actions, side by side and equally wide.
struct PlayShuffleButtons: View {
    let play: (_ shuffled: Bool) -> Void

    /// Behind other windows the Mac takes the yellow out of the button, and black words with it could not be read.
    @Environment(\.appearsActive) private var isWindowActive
    #if os(macOS)
    @State private var isNarrow = false
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            // One pair, stacked in a narrow window: `ViewThatFits` keeps a second pair of glass buttons to measure, and
            // with it rows of songs that came into view held up their frame (20 to 50 ms).
            let layout = isNarrow ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
            layout { buttons }
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: Bool.self) { $0.size.width < 210 } action: { isNarrow = $0 }
            #else
            // At the largest text sizes the two no longer fit beside each other.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { buttons }
                VStack(spacing: 10) { buttons }
            }
            #endif
        }
        .font(.system(.body, weight: .semibold))
        .controlSize(.large)
    }

    @ViewBuilder
    private var buttons: some View {
        Button { play(false) } label: {
            label("Play", "play.fill").foregroundStyle(isWindowActive ? BoomColor.onAccent : BoomColor.textPrimary)
        }
        .buttonStyle(.glassProminent)
        .tint(BoomColor.accent)
        Button { play(true) } label: {
            label("Shuffle", "shuffle").foregroundStyle(BoomColor.textPrimary)
        }
        .buttonStyle(.glass)
        // The white tint of a stack's first page would fill it, words and all, in the Mac's front window.
        .tint(nil)
    }

    private func label(_ title: String, _ symbol: String) -> some View {
        // Not a `Label`: in a list its symbol and word stand as far apart as a row's.
        HStack(spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(title).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

#if os(macOS)
/// The top of an album or playlist in the Mac's wide window: the cover beside the title, the lines and the actions.
struct CollectionHeader<Lines: View, Actions: View>: View {
    let artwork: Artwork
    let title: String
    var isExplicit = false
    var description: String?
    @ViewBuilder let lines: () -> Lines
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .bottom, spacing: 28) {
            ArtworkView(artwork, width: 232, cornerRadius: BoomMetrics.cardRadius)
                .shadow(color: .black.opacity(0.45), radius: 20, y: 10)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(.largeTitle, weight: .bold))
                        .foregroundStyle(BoomColor.textPrimary)
                        .lineLimit(3)
                        .accessibilityAddTraits(.isHeader)
                    if isExplicit { ExplicitBadge() }
                }
                .padding(.bottom, 6)
                VStack(alignment: .leading, spacing: 4) {
                    lines()
                }
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
                if let description, !description.isEmpty {
                    ExpandableText(description, collapsedLines: 2)
                        .frame(maxWidth: 640, alignment: .leading)
                        .padding(.top, 10)
                }
                actions()
                    .padding(.top, description?.isEmpty == false ? 4 : 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, BoomMetrics.margin)
        .padding(.top, 20)
        .padding(.bottom, 20)
    }
}

/// The row of buttons under a Mac header's title: Play and Shuffle, then the round ones.
struct CollectionActions<Others: View>: View {
    let play: (_ shuffled: Bool) -> Void
    @ViewBuilder let others: () -> Others

    var body: some View {
        HStack(spacing: 14) {
            PlayShuffleButtons(play: play)
                .frame(maxWidth: 240)
            others()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A round "more" button that opens an item's menu.
struct CircleMenuButton: View {
    let item: MusicItem

    var body: some View {
        Menu {
            ItemMenu(item)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: BoomMetrics.iconButton * 9 / 22, weight: .semibold))
                .foregroundStyle(BoomColor.textPrimary)
                .frame(width: BoomMetrics.iconButton, height: BoomMetrics.iconButton)
                .background(Color.white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(PressButtonStyle())
        .accessibilityLabel("More actions")
    }
}
#endif
