import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Up Next: the whole queue, the playing entry marked, drag handles to reorder, swipe to remove, and at its end the
/// Autoplay switch, above the songs it will add. It opens on what comes next; what played before is scrolled away above.
struct UpNextView: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        let player = services.player
        VStack(spacing: 0) {
            #if os(macOS)
            header(player)
            #endif
            if player.queue.isEmpty {
                PanelMessage(text: DeviceText.title("Songs you play will show up here."))
            } else {
                QueueList(services: services, entries: player.queue, currentID: player.currentEntryID)
            }
        }
    }

    #if os(macOS)
    private func header(_ player: PlayerStore) -> some View {
        HStack(spacing: 12) {
            Text(player.playingFrom)
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !player.upNext.isEmpty {
                Button("Clear") { withAnimation { player.clearUpNext() } }
                    .controlSize(.small)
                    .accessibilityLabel("Clear up next")
                    .help("Clear Up Next")
            }
        }
        // A Mac list sets its rows 8 points further in.
        .padding(.horizontal, BoomMetrics.margin + 8)
        .frame(height: 36)
    }
    #endif
}

/// The last row of the queue: whether songs go on once it ends.
private struct AutoplayRow: View {
    let player: PlayerStore

    var body: some View {
        Toggle(isOn: Binding(get: { player.isAutoplayEnabled }, set: { player.isAutoplayEnabled = $0 })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Autoplay")
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(BoomColor.textPrimary)
                Text("Similar songs play when the queue ends")
                    .font(BoomFont.itemSubtitle)
                    .foregroundStyle(BoomColor.textSecondary)
            }
        }
        .tint(BoomColor.accent)
        #if os(macOS)
        .toggleStyle(SwitchRowToggleStyle())
        .controlSize(.small)
        #endif
        .frame(minHeight: BoomMetrics.rowCover)
    }
}

/// A row of the queue. Kept small: hundreds of these scroll by.
private struct QueueRow: View {
    let song: Song
    let isCurrent: Bool
    let isPast: Bool
    let player: PlayerStore

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: BoomMetrics.rowSpacing) {
            ArtworkView(song.artwork, width: BoomMetrics.rowCover)
                .overlay {
                    if isCurrent {
                        Color.black.opacity(0.55)
                            .clipShape(.rect(cornerRadius: BoomMetrics.coverRadius))
                        CurrentBars(player: player)
                            .frame(width: 18, height: 16)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(isCurrent ? BoomColor.accent : BoomColor.textPrimary)
                    .lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                HStack(spacing: 5) {
                    Text(song.artistLine)
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(BoomColor.textSecondary)
                        .lineLimit(1)
                    SongMarks(song.videoId, size: 12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
            if let duration = song.duration {
                Text(boomTime(duration))
                    .font(BoomFont.time)
                    .foregroundStyle(BoomColor.textSecondary)
            }
            #endif
        }
        .opacity(isPast && !isCurrent ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(isCurrent ? "Playing now" : "Plays this song")
        .accessibilityIdentifier("queue.row")
    }
}

private struct CurrentBars: View {
    let player: PlayerStore

    var body: some View {
        NowPlayingBars(isAnimating: player.status == .playing, color: BoomColor.accent)
            .accessibilityHidden(true)
    }
}

#if os(iOS)
/// The queue as a UIKit list: real drag handles, swipe actions, and smooth with hundreds of entries.
private struct QueueList: UIViewRepresentable {
    let services: AppServices
    let entries: [QueueEntry]
    let currentID: UUID?

    func makeCoordinator() -> Coordinator { Coordinator(services: services) }

    func makeUIView(context: Context) -> UICollectionView {
        context.coordinator.makeView()
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.services = services
        context.coordinator.apply(entries: entries, currentID: currentID)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        var services: AppServices
        private var player: PlayerStore { services.player }
        private var dataSource: UICollectionViewDiffableDataSource<Int, Item>?
        private weak var collectionView: UICollectionView?
        private var rows: [UUID: Row] = [:]
        private var stage = Stage.empty

        private enum Item: Hashable {
            case entry(UUID)
            /// The last row.
            case autoplay
        }

        private enum Stage {
            /// Nothing shown yet: the first rows appear without animation.
            case empty
            /// Rows given; the list still has to open past the playing entry once it is among them.
            case waitingForCurrent
            case settled
        }

        /// Opens past the playing entry in the layout that makes its first rows: scrolled after that one, the list
        /// would make a screenful of rows twice, the second time while the cover is already moving.
        private final class QueueView: UICollectionView {
            var willLayOut: (() -> Void)?

            override func layoutSubviews() {
                if bounds.height > 0 { willLayOut?() }
                super.layoutSubviews()
            }
        }

        private struct Row: Equatable {
            var song: Song
            var isCurrent: Bool
            var isPast: Bool
        }

        init(services: AppServices) {
            self.services = services
        }

        /// As the rest of the player's.
        private static let margin: CGFloat = 24

        func makeView() -> UICollectionView {
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.backgroundColor = .clear
            configuration.separatorConfiguration.color = UIColor(BoomColor.separator)
            configuration.itemSeparatorHandler = { [weak self] indexPath, separators in
                var separators = separators
                // Starts at the text, and nothing under the last row.
                separators.topSeparatorVisibility = .hidden
                separators.bottomSeparatorInsets.leading = Self.margin + BoomMetrics.rowCover + BoomMetrics.rowSpacing
                separators.bottomSeparatorInsets.trailing = Self.margin
                if self?.dataSource?.itemIdentifier(for: indexPath) == .autoplay {
                    separators.bottomSeparatorVisibility = .hidden
                }
                return separators
            }
            configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.swipeActions(at: indexPath)
            }
            let layout = UICollectionViewCompositionalLayout.list(using: configuration)
            let view = QueueView(frame: .zero, collectionViewLayout: layout)
            view.willLayOut = { [weak self] in self?.openPastCurrent() }
            view.backgroundColor = .clear
            view.delegate = self
            view.contentInset.bottom = 24
            collectionView = view

            let registration = UICollectionView.CellRegistration<UICollectionViewListCell, Item> {
                [weak self] cell, _, item in
                guard let self else { return }
                let services = self.services
                cell.backgroundConfiguration = .clear()
                // The drag handle ends where the rest of the player does.
                cell.directionalLayoutMargins.trailing = Self.margin
                guard case .entry(let id) = item, let row = self.rows[id] else {
                    cell.contentConfiguration = UIHostingConfiguration { AutoplayRow(player: services.player) }
                        .margins(.horizontal, Self.margin)
                        .margins(.vertical, 8)
                    cell.accessories = []
                    return
                }
                cell.contentConfiguration = UIHostingConfiguration {
                    // A cell does not inherit the environment: the marks read the stores from it.
                    QueueRow(song: row.song, isCurrent: row.isCurrent, isPast: row.isPast, player: services.player)
                        .environment(services)
                }
                .margins(.horizontal, Self.margin)
                .margins(.vertical, 6)
                cell.accessories = [
                    .reorder(
                        displayed: .always,
                        options: .init(
                            isHidden: false, reservedLayoutWidth: .standard,
                            tintColor: UIColor.white.withAlphaComponent(0.45), showsVerticalSeparator: false)),
                ]
            }
            let dataSource = UICollectionViewDiffableDataSource<Int, Item>(collectionView: view) {
                collectionView, indexPath, item in
                collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
            }
            dataSource.reorderingHandlers.canReorderItem = { $0 != .autoplay }
            dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
                self?.didReorder(transaction)
            }
            self.dataSource = dataSource
            return view
        }

        func apply(entries: [QueueEntry], currentID: UUID?) {
            guard let dataSource else { return }
            let currentIndex = entries.firstIndex { $0.id == currentID }
            var next: [UUID: Row] = [:]
            next.reserveCapacity(entries.count)
            for (index, entry) in entries.enumerated() {
                next[entry.id] = Row(
                    song: entry.song, isCurrent: entry.id == currentID,
                    isPast: currentIndex.map { index < $0 } ?? false)
            }
            let ids = entries.map(\.id)
            let changed = ids.filter { id in rows[id].map { $0 != next[id] } ?? false }
            let isFirst = stage == .empty
            if isFirst { stage = .waitingForCurrent }
            rows = next

            var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids.map(Item.entry) + [.autoplay])
            snapshot.reconfigureItems(changed.map(Item.entry))
            dataSource.apply(snapshot, animatingDifferences: !isFirst)
            if stage == .waitingForCurrent { collectionView?.setNeedsLayout() }
        }

        /// The playing song stands above the list already: the first row is the one after it.
        private func openPastCurrent() {
            guard stage == .waitingForCurrent, let view = collectionView,
                  let currentIndex = dataSource?.snapshot().itemIdentifiers.firstIndex(where: { item in
                      if case .entry(let id) = item { rows[id]?.isCurrent == true } else { false }
                  })
            else { return }
            stage = .settled
            guard currentIndex + 1 < view.numberOfItems(inSection: 0) else { return }
            view.scrollToItem(at: IndexPath(item: currentIndex + 1, section: 0), at: .top, animated: false)
        }

        private func didReorder(_ transaction: NSDiffableDataSourceTransaction<Int, Item>) {
            var from: Int?
            var to: Int?
            for change in transaction.difference {
                switch change {
                case .remove(let offset, _, _): from = offset
                case .insert(let offset, _, _): to = offset
                }
            }
            guard let from, let to, from != to else { return }
            player.moveQueue(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }

        /// The queue's entry in a row; nil for the Autoplay row.
        private func entry(at indexPath: IndexPath) -> UUID? {
            guard case .entry(let id)? = dataSource?.itemIdentifier(for: indexPath) else { return nil }
            return id
        }

        /// A dragged song stays above the Autoplay row.
        func collectionView(
            _ collectionView: UICollectionView, targetIndexPathForMoveOfItemFromOriginalIndexPath original: IndexPath,
            atCurrentIndexPath current: IndexPath, toProposedIndexPath proposed: IndexPath
        ) -> IndexPath {
            IndexPath(item: min(proposed.item, max(rows.count - 1, 0)), section: 0)
        }

        func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
            entry(at: indexPath) != nil
        }

        private func swipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
            guard let id = entry(at: indexPath), rows[id]?.isCurrent == false else {
                return nil
            }
            let remove = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, done in
                self?.player.removeFromQueue([id])
                done(true)
            }
            remove.image = UIImage(systemName: "minus.circle")
            remove.backgroundColor = UIColor(BoomColor.destructive)
            return UISwipeActionsConfiguration(actions: [remove])
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard let id = entry(at: indexPath), rows[id]?.isCurrent == false else { return }
            player.jump(to: id)
        }

        func collectionView(
            _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let indexPath = indexPaths.first, let id = entry(at: indexPath),
                  let row = rows[id], !row.isCurrent
            else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: "Play now", image: UIImage(systemName: "play")) { _ in
                        self?.player.jump(to: id)
                    },
                    UIAction(title: "Play next", image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in
                        guard let self, let target = self.player.currentIndex,
                              let source = self.player.queue.firstIndex(where: { $0.id == id }) else { return }
                        self.player.moveQueue(fromOffsets: IndexSet(integer: source), toOffset: target + 1)
                    },
                    UIAction(
                        title: "Remove from queue", image: UIImage(systemName: "minus.circle"), attributes: .destructive
                    ) { _ in
                        self?.player.removeFromQueue([id])
                    },
                ])
            }
        }
    }
}
#elseif os(macOS)
/// The queue as a Mac list: drag a row to reorder it, double click (or Return) plays it, a right click offers the
/// iPhone's menu, Delete removes the selected song. The list makes rows only as they scroll into view.
private struct QueueList: View {
    let services: AppServices
    let entries: [QueueEntry]
    let currentID: UUID?

    @State private var selection: UUID?
    @State private var hasScrolled = false

    var body: some View {
        let player = services.player
        let currentIndex = entries.firstIndex { $0.id == currentID }
        ScrollViewReader { proxy in
            List(selection: $selection) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    QueueRow(
                        song: entry.song, isCurrent: entry.id == currentID,
                        isPast: currentIndex.map { index < $0 } ?? false, player: player)
                        .hoverHighlight(inset: -8)
                        .listRowInsets(EdgeInsets(top: 4, leading: BoomMetrics.margin, bottom: 4, trailing: BoomMetrics.margin))
                        .listRowSeparatorTint(BoomColor.separator)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in BoomMetrics.rowCover + BoomMetrics.rowSpacing }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                        .listRowSeparator(.hidden, edges: .top)
                }
                .onMove { player.moveQueue(fromOffsets: $0, toOffset: $1) }
                AutoplayRow(player: player)
                    .listRowInsets(EdgeInsets(top: 8, leading: BoomMetrics.margin, bottom: 8, trailing: BoomMetrics.margin))
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: UUID.self) { ids in
                if ids.count == 1, let id = ids.first, id != currentID {
                    Button(DeviceText.title("Play now"), systemImage: "play") { player.jump(to: id) }
                    Button(DeviceText.title("Play next"), systemImage: "text.line.first.and.arrowtriangle.forward") {
                        guard let target = player.currentIndex,
                              let source = player.queue.firstIndex(where: { $0.id == id }) else { return }
                        player.moveQueue(fromOffsets: IndexSet(integer: source), toOffset: target + 1)
                    }
                    Button(DeviceText.title("Remove from queue"), systemImage: "minus.circle", role: .destructive) {
                        player.removeFromQueue([id])
                    }
                }
            } primaryAction: { ids in
                if ids.count == 1, let id = ids.first, id != currentID { player.jump(to: id) }
            }
            .onDeleteCommand {
                if let selection, selection != currentID { player.removeFromQueue([selection]) }
            }
            // Once, when the playing entry is first among the rows: the list opens on it.
            .task(id: currentID == nil) {
                guard let currentID, !hasScrolled else { return }
                hasScrolled = true
                proxy.scrollTo(currentID, anchor: .top)
            }
        }
    }
}
#endif
