#if os(macOS)
import BoomDesign
import BoomPlayer
import SwiftUI

/// The Mac window's side panel: a segmented switch between Lyrics, Up Next and Related over the chosen one, on the
/// system's glass. Reads `AppServices` and `boomNavigator` from the environment. It draws its own glass: put it in the
/// window as it is, without a background of its own.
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
            .padding(.bottom, 8)
            .help("Lyrics, Up Next or Related")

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
        .background {
            // Up beside the toolbar, which keeps its buttons to its left, to the same margin as at the other edges.
            Color.clear
                .glassEffect(
                    .regular, in: ConcentricRectangle(corners: .concentric(minimum: .fixed(16)), isUniform: true))
                .padding(.top, 8)
                .ignoresSafeArea(edges: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Side panel")
    }
}
#endif
