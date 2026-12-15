import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The island: pure black, so it reads as the notch itself growing. Collapsed it is the notch exactly; open it hangs
/// from the top of the screen with the player inside.
struct IslandView: View {
    let state: IslandState
    let model: NotchModel
    let services: AppServices
    let openApp: @MainActor () -> Void
    let close: @MainActor () -> Void

    static let earRadius: CGFloat = 12
    static let bottomRadius: CGFloat = 30

    var body: some View {
        let open = state.isOpen
        let size = state.panelSize
        let notch = state.notch
        ZStack(alignment: .top) {
            NotchShape(earRadius: open ? Self.earRadius : 0, bottomRadius: open ? Self.bottomRadius : LightWindow.bottomRadius)
                .fill(.black)
                .frame(width: open ? size.width : notch.width, height: open ? size.height : notch.height)
                .offset(x: open ? 0 : notch.midX - size.width / 2)
            if open {
                IslandContent(model: model, player: services.player, notchHeight: notch.height, openApp: openApp)
                    .padding(.horizontal, Self.earRadius + 18)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top))
                            .animation(.easeOut(duration: 0.24).delay(0.1)),
                        removal: .opacity.animation(.easeIn(duration: 0.08))))
                    .accessibilityAction(.escape) { close() }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .watchesOnScreen()
    }
}

private struct IslandContent: View {
    let model: NotchModel
    let player: PlayerStore
    let notchHeight: CGFloat
    let openApp: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight + 8)
            if let song = player.current {
                playing(song)
                Spacer(minLength: 0)
            } else {
                nothing
            }
        }
        .buttonStyle(IslandButtonStyle())
        .foregroundStyle(.white)
        .tint(.white.opacity(0.85))
    }

    private func playing(_ song: Song) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                CoverGlow(artwork: song.artwork, model: model)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(song.artistLine)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 10)
                LiveBars(model: model)
            }
            ScrubberRow(player: player)
                .padding(.top, 12)
            HStack(spacing: 0) {
                LikeButton(player: player)
                Spacer()
                TransportControls(player: player, glyph: 19, spacing: 14)
                Spacer()
                VolumeControl(player: player, width: 64)
                Button(action: openApp) {
                    Image(systemName: "arrow.up.forward.app").font(.system(size: 14))
                }
                .padding(.leading, 6)
                .accessibilityLabel("Open BoomBoom")
            }
            .padding(.top, 6)
            if let next = player.upNext.first?.song {
                Text("Next: \(next.title)\(next.artistLine.isEmpty ? "" : " · \(next.artistLine)")")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            }
        }
    }

    private var nothing: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note")
                .font(.system(size: 22))
                .foregroundStyle(BoomColor.accent)
                .accessibilityHidden(true)
            Text("Not Playing")
                .font(.system(size: 14, weight: .semibold))
            Button(action: openApp) {
                Text("Open BoomBoom")
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 12)
            }
            .buttonStyle(.glass)
            .tint(BoomColor.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 16)
    }
}

/// The cover, with its own colours glowing behind it, a little brighter and wider on each beat.
private struct CoverGlow: View {
    let artwork: Artwork
    let model: NotchModel

    var body: some View {
        let frame = model.frame
        let colors = model.palette.colors.map(Color.init)
        ArtworkView(artwork, width: 64, cornerRadius: 12)
            .background {
                RoundedRectangle(cornerRadius: 18)
                    .fill(AngularGradient(colors: colors + colors.prefix(1), center: .center))
                    .blur(radius: 14)
                    .opacity(0.3 + 0.25 * frame.energy + 0.35 * frame.beat)
                    .scaleEffect(1 + 0.08 * frame.beat)
                    .animation(.easeInOut(duration: 1.2), value: model.palette)
            }
    }
}

/// A small live spectrum in the cover's colours.
private struct LiveBars: View {
    let model: NotchModel

    var body: some View {
        let bars = model.frame.bars
        LinearGradient(colors: model.palette.colors.map(Color.init), startPoint: .leading, endPoint: .trailing)
            .animation(.easeInOut(duration: 1.2), value: model.palette)
            .mask {
                HStack(spacing: 3) {
                    ForEach(bars.indices, id: \.self) { index in
                        Capsule().frame(width: 3.5, height: max(3.5, 26 * bars[index]))
                    }
                }
            }
            .frame(width: CGFloat(bars.count) * 6.5, height: 26)
            .accessibilityHidden(true)
    }
}

/// White glyphs on black that dim when pressed or unavailable, with a target the size of a fingertip.
private struct IslandButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IslandButton(configuration: configuration)
    }

    private struct IslandButton: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .frame(minWidth: 30, minHeight: 30)
                .contentShape(Circle())
                .background(Circle().fill(.white.opacity(configuration.isPressed ? 0.2 : isHovered ? 0.1 : 0)))
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .opacity(isEnabled ? 1 : 0.35)
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}
