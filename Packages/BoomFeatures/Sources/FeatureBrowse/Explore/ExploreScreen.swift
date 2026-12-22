import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// Explore: New releases, Charts and Moods & genres, then Explore's own shelves.
struct ExploreScreen: View {
    @Environment(AppServices.self) private var services
    @Environment(\.tabReselect) private var reselect
    @State private var model = BrowsePageModel(source: .explore)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    entries
                        .padding(.horizontal, BoomMetrics.margin)
                        #if os(iOS)
                        .id("top")
                        #endif
                    content
                }
                .padding(.bottom, 24)
                .pageTitle("Explore")
                #if os(macOS)
                .id("top")
                #endif
            }
            .refreshable { await model.refresh(api: services.api) }
            .onChange(of: reselect) {
                withAnimation { proxy.scrollTo("top", anchor: .top) }
            }
        }
        .background(BoomColor.background.ignoresSafeArea())
        .tabRootBar("Explore")
        .task { model.loadIfNeeded(api: services.api) }
    }

    /// Rows down the iPhone's page, tiles side by side across a Mac window.
    private var entries: some View {
        #if os(macOS)
        HStack(spacing: 12) { links }
        #else
        VStack(spacing: 0) { links }
        #endif
    }

    @ViewBuilder
    private var links: some View {
        ExploreLink(
            title: DeviceText.title("New releases"), systemImage: "sparkles",
            route: .page(BrowseEndpoint(browseId: "FEmusic_new_releases")))
        ExploreLink(title: "Charts", systemImage: "chart.line.uptrend.xyaxis", route: .charts)
        ExploreLink(title: DeviceText.title("Moods & genres"), systemImage: "face.smiling", route: .moods, isLast: true)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            LoadingView(.shelves).padding(.top, BoomMetrics.shelfSpacing)
        case .failed(let message):
            PageErrorView(message) { model.retry(api: services.api) }
        case .loaded(let content):
            switch content.shelves {
            case .switching:
                LoadingView(.shelves).padding(.top, BoomMetrics.shelfSpacing)
            case .shown(let list):
                ForEach(list.content) { shelf in
                    ShelfView(shelf).padding(.top, BoomMetrics.shelfSpacing)
                }
            }
        }
    }
}

/// One of Explore's three entries.
private struct ExploreLink: View {
    let title: String
    let systemImage: String
    let route: BrowseRoute
    var isLast = false

    @ScaledMetric(relativeTo: .title3) private var glyphWidth: CGFloat = 32

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: BoomMetrics.rowSpacing) {
                Image(systemName: systemImage)
                    .font(.system(.title3, weight: .medium))
                    .foregroundStyle(BoomColor.accent)
                    .frame(width: glyphWidth)
                    .accessibilityHidden(true)
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(BoomColor.textPrimary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(BoomColor.textTertiary)
                    .accessibilityHidden(true)
            }
            #if os(macOS)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(BoomColor.chip, in: RoundedRectangle(cornerRadius: BoomMetrics.cardRadius, style: .continuous))
            #else
            .padding(.vertical, 8)
            .frame(minHeight: 52)
            .overlay(alignment: .bottom) {
                if !isLast {
                    Hairline().padding(.leading, glyphWidth + BoomMetrics.rowSpacing)
                }
            }
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
    }

    private var titleFont: Font {
        #if os(macOS)
        .system(.headline)
        #else
        .system(.title3)
        #endif
    }
}

/// The mood and genre tiles, in titled groups.
struct MoodsScreen: View {
    @Environment(AppServices.self) private var services
    @State private var model = MoodsModel()

    var body: some View {
        LoadStateView(state: model.state, retry: { model.retry(api: services.api) }) { groups in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    MoodGroups(groups: groups)
                }
                .padding(.bottom, 24)
                .pageTitle(DeviceText.title("Moods & genres"))
            }
            .refreshable { await model.refresh(api: services.api) }
        }
        .inlineTitle()
        .task { model.loadIfNeeded(api: services.api) }
    }
}

/// The tiles themselves, group after group: the Moods & genres page, and the iPhone's Search before typing.
struct MoodGroups: View {
    let groups: [ChipGroup]

    #if os(macOS)
    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 12)]
    #else
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible())]
    #endif

    var body: some View {
        ForEach(groups) { group in
            ShelfHeader(title: group.title)
                .padding(.top, group.id == groups.first?.id ? 8 : BoomMetrics.shelfSpacing)
                .padding(.bottom, 14)
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(group.chips) { chip in
                    MoodTile(chip: chip)
                }
            }
            .padding(.horizontal, BoomMetrics.margin)
        }
    }
}
