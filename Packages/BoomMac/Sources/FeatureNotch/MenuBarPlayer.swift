import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
import RenewerKit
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
    @Environment(\.openSettings) private var openSettings
    @AppStorage(NotchSettings.lightingKey) private var isLightingOn = NotchSettings.defaultLighting
    private let openApp: @MainActor () -> Void
    private let openEqualizer: (@MainActor () -> Void)?
    private let renewer: RenewerModel?

    /// `renewer` renews the iPhone app; nil in a copy of BoomBoom that cannot, which then says nothing about it.
    public init(
        openApp: @escaping @MainActor () -> Void, openEqualizer: (@MainActor () -> Void)? = nil,
        renewer: RenewerModel? = nil
    ) {
        self.openApp = openApp
        self.openEqualizer = openEqualizer
        self.renewer = renewer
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
                    .tint(.secondary)
                GlassEffectContainer {
                    HStack {
                        Spacer()
                        TransportControls(player: player, glyph: 16, spacing: 14)
                            .buttonStyle(.glass)
                            .controlSize(.large)
                        Spacer()
                    }
                }
                VolumeControl(player: player)
                    .tint(.secondary)
                upNext
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Not Playing")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            if let renewer {
                RenewalSection(renewer: renewer)
                    .labelStyle(MenuRowLabelStyle())
                Divider()
            }
            VStack(alignment: .leading, spacing: 2) {
                MenuRow(title: "Open BoomBoom", systemImage: "arrow.up.forward.app", action: openApp)
                Toggle(isOn: $isLightingOn) {
                    Label(NotchPresence.shared.lightingTitle, systemImage: "light.max")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(BoomColor.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                // Both open a window of BoomBoom's, which has to come in front of the app being used.
                if let openEqualizer {
                    MenuRow(title: "Equaliser", systemImage: "slider.vertical.3") {
                        openEqualizer()
                        NSApp.activate()
                    }
                }
                MenuRow(title: "Settings…", systemImage: "gearshape") {
                    openSettings()
                    NSApp.activate()
                }
                MenuRow(title: "Quit BoomBoom", systemImage: "power") { NSApp.terminate(nil) }
            }
            .labelStyle(MenuRowLabelStyle())
        }
        .padding(14)
        .frame(width: 300)
        .watchesOnScreen()
    }

    /// The next three songs of the queue; a click plays that one now.
    @ViewBuilder private var upNext: some View {
        let player = services.player
        let next = player.queue.dropFirst((player.currentIndex ?? player.queue.count) + 1).prefix(3)
        if !next.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Text("Up Next")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .accessibilityAddTraits(.isHeader)
                ForEach(next) { entry in
                    UpNextRow(song: entry.song) { player.jump(to: entry.id) }
                }
            }
        }
    }
}

private struct UpNextRow: View {
    let song: Song
    let action: @MainActor () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ArtworkView(song.artwork, width: 32, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 0) {
                    Text(song.title)
                        .lineLimit(1)
                    Text(song.artistLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(isHovered ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// A row like a menu item: the full width, highlighted under the pointer.
struct MenuRow: View {
    let title: String
    let systemImage: String
    let action: @MainActor () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(isHovered && isEnabled ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// A menu row's icon in a column of one width, so the rows' titles line up whatever the symbol's own width.
struct MenuRowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon
                .frame(width: 18)
            configuration.title
        }
    }
}
