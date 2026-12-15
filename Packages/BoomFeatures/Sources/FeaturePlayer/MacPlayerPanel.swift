#if os(macOS)
import BoomDesign
import BoomPlayer
import SwiftUI

/// The content of the Mac window's side panel (its inspector): a segmented switch between Up Next, Lyrics and
/// Related over the chosen one. Reads `AppServices` and `boomNavigator` from the environment.
public struct MacPlayerPanel: View {
    @Binding private var panel: NowPlayingPanel?

    /// - Parameter panel: The tab shown. The window shows the panel while it is not nil.
    public init(panel: Binding<NowPlayingPanel?>) {
        _panel = panel
    }

    public var body: some View {
        // Kept while the panel closes, so the closing panel does not flash another tab.
        let tab = panel ?? .upNext
        VStack(spacing: 0) {
            Picker("Show", selection: Binding(get: { tab }, set: { panel = $0 })) {
                ForEach(NowPlayingPanel.allCases, id: \.self) { item in
                    Text(item.name).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .help("Up Next, Lyrics or Related")

            Group {
                switch tab {
                case .upNext: UpNextView()
                case .lyrics: LyricsPanel()
                case .related: RelatedPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                    Color.black
                }
            }
        }
        .environment(macPlayerExtras)
        .environment(\.colorScheme, .dark)
        .tint(BoomColor.accent)
    }
}

extension NowPlayingPanel {
    /// The tab's name in a Mac menu or switch.
    var name: String {
        switch self {
        case .upNext: "Up Next"
        case .lyrics: "Lyrics"
        case .related: "Related"
        }
    }
}
#endif
