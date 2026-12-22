#if os(macOS)
import BoomDesign
import BoomPlayer
import SwiftUI

/// The Mac window's side panel: a segmented switch between Lyrics, Up Next and Related over the chosen one, on a dark
/// blur that the colours of the page under it shine through. The window keeps it, empty, while it is closed. Reads
/// `AppServices` and `boomNavigator` from the environment. It draws its own ground: put it in the window as it is.
public struct MacPlayerPanel: View {
    @Binding private var panel: NowPlayingPanel?
    @Environment(\.sidePanelHasArrived) private var hasArrived
    /// Lyrics, Up Next or Related: made once the panel has slid in, which would lose its first pictures to them, and
    /// gone once it is closed.
    @State private var showsContent = false
    /// The tab a closing panel keeps showing.
    @State private var last = NowPlayingPanel.upNext

    /// - Parameter panel: The tab shown. The window shows the panel while it is not nil.
    public init(panel: Binding<NowPlayingPanel?>) {
        _panel = panel
    }

    public var body: some View {
        let tab = panel ?? last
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
                if showsContent {
                    Group {
                        switch tab {
                        case .upNext: UpNextView()
                        case .lyrics: LyricsPanel()
                        case .related: RelatedPanel()
                        }
                    }
                    .transition(.opacity)
                } else {
                    Color.clear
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
        .onChange(of: panel, initial: true) { if let panel { last = panel } }
        .onChange(of: hasArrived, initial: true) { _, arrived in
            if arrived {
                withAnimation(.easeOut(duration: 0.2)) { showsContent = true }
            } else if panel == nil {
                showsContent = false
            }
        }
        .environment(macPlayerExtras)
        .environment(\.colorScheme, .dark)
        .tint(BoomColor.accent)
        .background {
            // Up beside the toolbar, which keeps its buttons to its left.
            Rectangle().fill(.regularMaterial)
                .overlay(alignment: .leading) { Color.white.opacity(0.12).frame(width: 1) }
                .ignoresSafeArea()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Side panel")
    }
}
#endif
