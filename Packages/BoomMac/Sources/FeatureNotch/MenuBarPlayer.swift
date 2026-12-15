import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// A small player for the menu bar: the content of a `MenuBarExtra` in `.window` style. Reads `AppServices` from
/// the environment.
///
///     MenuBarExtra("BoomBoom", systemImage: "music.note") {
///         MenuBarPlayer(openApp: { … }).environment(services)
///     }
///     .menuBarExtraStyle(.window)
public struct MenuBarPlayer: View {
    @Environment(AppServices.self) private var services
    @AppStorage(NotchSettings.lightingKey) private var isLightingOn = NotchSettings.defaultLighting
    private let openApp: @MainActor () -> Void

    public init(openApp: @escaping @MainActor () -> Void) {
        self.openApp = openApp
    }

    public var body: some View {
        let player = services.player
        VStack(alignment: .leading, spacing: 12) {
            if let song = player.current {
                HStack(spacing: 12) {
                    ArtworkView(song.artwork, width: 56, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(song.artistLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 4)
                    LikeButton(player: player, glyph: 15)
                        .buttonStyle(.plain)
                }
                ScrubberRow(player: player)
                    .tint(BoomColor.accent)
                GlassEffectContainer {
                    HStack {
                        Spacer()
                        TransportControls(player: player, glyph: 16, spacing: 14, prominentPlay: true)
                            .buttonStyle(.glass)
                            .controlSize(.large)
                        Spacer()
                    }
                }
                VolumeControl(player: player)
                    .tint(BoomColor.accent)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .font(.title2)
                        .foregroundStyle(BoomColor.accent)
                        .accessibilityHidden(true)
                    Text("Not Playing")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            VStack(alignment: .leading, spacing: 2) {
                MenuRow(title: "Open BoomBoom", systemImage: "arrow.up.forward.app", action: openApp)
                // Only while a screen has a notch: without one the switch would change nothing.
                if NotchPresence.shared.hasNotch {
                    Toggle(isOn: $isLightingOn) {
                        Label("Notch lighting", systemImage: "light.max")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(BoomColor.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                MenuRow(title: "Quit BoomBoom", systemImage: "power") { NSApp.terminate(nil) }
            }
            .labelStyle(MenuRowLabelStyle())
        }
        .padding(14)
        .frame(width: 300)
        .watchesOnScreen()
    }
}

/// A row like a menu item: the full width, highlighted under the pointer.
private struct MenuRow: View {
    let title: String
    let systemImage: String
    let action: @MainActor () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(isHovered ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// A menu row's icon in a column of one width, so the rows' titles line up whatever the symbol's own width.
private struct MenuRowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
                .frame(width: 18)
            configuration.title
        }
    }
}
