#if os(macOS)
import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// What the Mac's bar, side panel and Now Playing fetched for the playing song (lyrics, related music). One for the
/// whole app, so the panel and Now Playing never fetch the same lyrics twice.
@MainActor let macPlayerExtras = PlayerExtras()

/// A glyph button on the Mac's glass: a soft highlight under the pointer and a darker one while pressed, the way the
/// system's toolbar buttons answer.
struct MacGlyphButtonStyle: ButtonStyle {
    var diameter: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View {
        MacGlyphButtonBody(configuration: configuration, diameter: diameter)
    }
}

private struct MacGlyphButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let diameter: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .frame(minWidth: diameter, minHeight: diameter)
            .background {
                Capsule()
                    .fill(Color.white.opacity(configuration.isPressed ? 0.2 : isHovering && isEnabled ? 0.1 : 0))
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(isEnabled ? 1 : 0.35)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(configuration.isPressed ? nil : .snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// A glyph for the Mac's bar: a plain SF Symbol at the bar's size, accent when `isOn`, at half strength otherwise if
/// `isFaintWhenOff`.
struct MacGlyph: View {
    let systemName: String
    var size: CGFloat = 14
    var weight: Font.Weight = .medium
    var isOn = false
    var isFaintWhenOff = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(isOn ? BoomColor.accent : BoomColor.textPrimary.opacity(isFaintWhenOff ? 0.5 : 1))
            .contentTransition(.symbolEffect(.replace))
    }
}

/// A glyph button with its tooltip and VoiceOver label in one.
struct MacBarButton: View {
    let systemName: String
    let label: String
    var help: String?
    var size: CGFloat = 14
    var isOn = false
    var isFaintWhenOff = false
    var diameter: CGFloat = 30
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MacGlyph(systemName: systemName, size: size, isOn: isOn, isFaintWhenOff: isFaintWhenOff)
        }
        .buttonStyle(MacGlyphButtonStyle(diameter: diameter))
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(help ?? label)
    }
}

/// The player's play/pause button: a spinner in its place while the song loads or buffers, "retry" once it failed.
struct MacPlayButton: View {
    let player: PlayerStore
    var size: CGFloat = 22
    var diameter: CGFloat = 36

    var body: some View {
        Button {
            player.togglePlayPause()
        } label: {
            PlayGlyph(player: player, size: size)
        }
        .buttonStyle(MacGlyphButtonStyle(diameter: diameter))
        .disabled(player.current == nil)
        .modifier(PlayButtonWords(player: player))
    }
}

/// The player's own volume: a speaker that mutes and unmutes, and beside it a slider. Without room for the slider
/// (`showsSlider` false), the speaker opens one in a popover instead.
struct MacVolumeControl: View {
    let player: PlayerStore
    var showsSlider = true
    var sliderWidth: CGFloat = 92
    var glyphSize: CGFloat = 13
    var diameter: CGFloat = 30

    @State private var showsPopover = false

    var body: some View {
        HStack(spacing: 2) {
            Button {
                if showsSlider { player.toggleMute() } else { showsPopover.toggle() }
            } label: {
                speaker
            }
            .buttonStyle(MacGlyphButtonStyle(diameter: diameter))
            .accessibilityLabel(showsSlider ? (player.volume == 0 ? "Unmute" : "Mute") : "Volume")
            .accessibilityValue(percent)
            .help(showsSlider ? (player.volume == 0 ? "Unmute" : "Mute") : "Volume")
            .popover(isPresented: $showsPopover, arrowEdge: .top) {
                HStack(spacing: 8) {
                    Button { player.toggleMute() } label: { speaker }
                        .buttonStyle(MacGlyphButtonStyle())
                        .accessibilityLabel(player.volume == 0 ? "Unmute" : "Mute")
                        .help(player.volume == 0 ? "Unmute" : "Mute")
                    slider.frame(width: 150)
                }
                .padding(10)
            }
            if showsSlider {
                slider.frame(width: sliderWidth)
            }
        }
    }

    private var speaker: some View {
        Image(systemName: player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill",
              variableValue: Double(player.volume))
            .font(.system(size: glyphSize, weight: .medium))
            .foregroundStyle(player.volume == 0 ? BoomColor.textSecondary : BoomColor.textPrimary)
            .frame(width: glyphSize * 1.7, alignment: .center)
            .contentTransition(.symbolEffect(.replace))
    }

    private var slider: some View {
        Slider(value: Binding(get: { Double(player.volume) }, set: {
            SliderMark.crossed(from: Double(player.volume), to: $0, in: 0...1)?.play()
            player.volume = Float($0)
        }), in: 0...1)
            .controlSize(.small)
            .tint(.white)
            .accessibilityLabel("Volume")
            .help("Volume \(percent)")
    }

    private var percent: String { "\(Int((player.volume * 100).rounded())) percent" }
}

/// The sleep timer's moon, with the time left beside it once a timer runs.
struct MacSleepTimerMenu: View {
    let player: PlayerStore

    var body: some View {
        let isSet = player.sleepTimer != nil
        Menu {
            SleepTimerMenuItems(player: player)
        } label: {
            HStack(spacing: 3) {
                MacGlyph(systemName: isSet ? "moon.zzz.fill" : "moon.zzz", isOn: isSet)
                switch player.sleepTimer {
                case .at(let date):
                    Text(timerInterval: Date.now...max(date, Date.now), countsDown: true, showsHours: false)
                        .font(BoomFont.time)
                        .foregroundStyle(BoomColor.accent)
                case .endOfSong:
                    Text("End").font(BoomFont.time).foregroundStyle(BoomColor.accent)
                case nil:
                    EmptyView()
                }
            }
            .padding(.horizontal, isSet ? 6 : 0)
        }
        .menuStyle(.button)
        .buttonStyle(MacGlyphButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(isSet ? "Sleep timer on" : "Sleep timer")
        .help(isSet ? "Sleep timer on" : "Sleep timer")
    }
}

/// The player's "more" menu behind an ellipsis, with what the bar has no room for (the equaliser and the sleep timer are
/// always in it). The ellipsis has the accent while a sleep timer runs.
struct MacMoreMenu: View {
    let player: PlayerStore
    let fit: MacBarFit
    @Binding var panel: NowPlayingPanel?

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        let isTimerSet = player.sleepTimer != nil
        Menu {
            if !fit.showsShuffleAndRepeat {
                Button(player.isShuffled ? "Turn shuffle off" : "Shuffle", systemImage: "shuffle") { player.toggleShuffle() }
                Button(player.repeatMode.label, systemImage: player.repeatMode.glyph) { player.cycleRepeatMode() }
            }
            if !fit.showsLyrics {
                Button("Lyrics", systemImage: "quote.bubble") { panel = .lyrics }
            }
            if !fit.showsLike, player.current != nil {
                let isLiked = player.likeStatus == .like
                Button(isLiked ? "Remove like" : "Like", systemImage: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup") {
                    guard services.session.isSignedIn else { return navigator.signIn() }
                    player.setLike(isLiked ? .indifferent : .like)
                }
            }
            PlayerMoreMenuItems()
        } label: {
            MacGlyph(systemName: "ellipsis", size: 16, isOn: isTimerSet)
        }
        .menuStyle(.button)
        .buttonStyle(MacGlyphButtonStyle(diameter: 34))
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(isTimerSet ? "More, sleep timer on" : "More")
        .help(isTimerSet ? "More (sleep timer on)" : "More")
    }
}

extension RepeatMode {
    var glyph: String { self == .once ? "repeat.1" : "repeat" }

    var label: String {
        switch self {
        case .off: "Repeat off"
        case .forever: "Repeat this song"
        case .once: "Repeat once"
        }
    }
}
#endif
