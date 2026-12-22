import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// How a row of the Downloads screen answers a tap.
enum DownloadRowMode {
    case normal(onTap: () -> Void)
    /// Select mode: the row shows a checkmark circle and a tap picks it.
    case selecting(isSelected: Bool, onToggle: () -> Void)
}

/// One downloaded album or playlist: cover, title, what it is with "40 songs · 212 MB", and a ring while it arrives.
struct DownloadCollectionRow: View {
    let collection: DownloadCollection
    let mode: DownloadRowMode

    @Environment(AppServices.self) private var services

    var body: some View {
        Button(action: tap) {
            HStack(spacing: BoomMetrics.rowSpacing) {
                if case .selecting(let isSelected, _) = mode {
                    SelectionMark(isSelected: isSelected)
                }
                DownloadedCollectionCover(collection: collection, width: BoomMetrics.rowCover)
                VStack(alignment: .leading, spacing: 2) {
                    Text(collection.title)
                        .font(BoomFont.itemTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                        .lineLimit(1)
                    Text("\(kindLine) • \(detail)")
                        .font(BoomFont.itemSubtitle.monospacedDigit())
                        .foregroundStyle(BoomColor.textSecondary)
                        .lineLimit(1)
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                Spacer(minLength: 0)
                switch services.downloads.collectionState(collection.id) {
                case .downloading(let fraction):
                    DownloadRing(fraction: fraction, lineWidth: 2.5).frame(width: 18, height: 18)
                case .failed(let message):
                    DownloadBadge(.failed(message), size: 18)
                case .waiting, .downloaded, nil:
                    EmptyView()
                }
                if case .normal = mode {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(BoomColor.textTertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(isSelected || !isNormal ? "Selects it" : "Opens")
        .accessibilityIdentifier("downloads.collection")
        .frame(minHeight: BoomMetrics.rowCover + 8)
        .hoverHighlight(inset: -8)
    }

    private var kindLine: String {
        collection.kind == .album ? "Album" : "Playlist"
    }

    private var detail: String {
        let store = services.downloads
        switch CollectionDownloadLook.of(collection.id, store: store, collector: DownloadCollector.shared) {
        case .arriving(let done, let total):
            return store.isWaitingForWiFi
                ? "\(done) of \(total) · waiting for \(DeviceText.freeNetwork)" : "\(done) of \(total) downloaded"
        case .partlyFailed(let done, let total):
            return "\(done) of \(total) · \(total - done) couldn't be downloaded"
        case .downloaded, .notDownloaded, .collecting:
            let total = store.songs(of: collection.id).count
            return "\(DownloadsMath.songs(total)) · \(DownloadSize.text(store.bytes(of: collection.id)))"
        }
    }

    private var isNormal: Bool {
        if case .normal = mode { return true }
        return false
    }

    private var isSelected: Bool {
        if case .selecting(let isSelected, _) = mode { return isSelected }
        return false
    }

    private func tap() {
        switch mode {
        case .normal(let onTap): onTap()
        case .selecting(_, let onToggle): onToggle()
        }
    }
}

/// The round checkmark at the front of a row in select mode.
struct SelectionMark: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(isSelected ? BoomColor.accent : BoomColor.textTertiary)
            .frame(width: 28)
            .accessibilityHidden(true)
    }
}

/// A page that could not load: the message and Retry, and, when there are downloads, a way to them (they play
/// without a connection).
struct PageErrorView: View {
    let message: String
    let retry: (() -> Void)?

    @Environment(AppServices.self) private var services

    init(_ message: String, retry: (() -> Void)? = nil) {
        self.message = message
        self.retry = retry
    }

    var body: some View {
        VStack(spacing: 0) {
            ErrorView(message, retry: retry)
            if !services.downloads.downloaded.isEmpty {
                NavigationLink(value: BrowseRoute.downloads) {
                    Label(DeviceText.title("Play your downloads"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(FilledPillButtonStyle())
                .accessibilityIdentifier("error.downloads")
                .padding(.top, -16)
            }
        }
    }
}

/// The notice for downloads held back because the phone is on mobile data and that is not allowed, with the button
/// that allows it (a page that has the switch itself leaves the button out).
struct WiFiWaitingBanner: View {
    var offersMobileData = true

    @Environment(AppServices.self) private var services
    @State private var isAsking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Waiting for \(DeviceText.freeNetwork)", systemImage: "wifi")
                .font(BoomFont.itemTitle)
                .foregroundStyle(BoomColor.textPrimary)
            Text("The \(DeviceText.device) is \(DeviceText.onMeteredNetwork), and downloads use "
                + "\(DeviceText.freeNetwork) only. They start again as soon as you are on \(DeviceText.freeNetwork).")
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if offersMobileData {
                Button(DeviceText.title("Use \(DeviceText.meteredNetwork)")) { isAsking = true }
                    .buttonStyle(OutlinePillButtonStyle(isCompact: true))
                    .accessibilityIdentifier("downloads.mobileData")
                    .confirmationDialog(
                        "Download \(DeviceText.overMeteredNetwork)?", isPresented: $isAsking, titleVisibility: .visible
                    ) {
                        Button(DeviceText.title("Use \(DeviceText.meteredNetwork)")) { services.downloads.isMobileDataAllowed = true }
                    } message: {
                        Text("A song is about 4 to 10 MB. This stays on until you turn it off in Settings.")
                    }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BoomColor.surface, in: RoundedRectangle(cornerRadius: BoomMetrics.cardRadius))
        .accessibilityIdentifier("downloads.wifi")
    }
}
