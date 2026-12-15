import BoomModels
import SwiftUI

/// A side-scrolling row of filter pills. The selected pill is white with black text.
///
///     ChipBar(page.chips, selection: selected, title: \.title) { chip in model.select(chip) }
public struct ChipBar<Item: Hashable>: View {
    private let items: [Item]
    private let selection: Item?
    private let title: (Item) -> String
    private let onSelect: (Item) -> Void

    public init(
        _ items: [Item], selection: Item?, title: @escaping (Item) -> String, onSelect: @escaping (Item) -> Void
    ) {
        self.items = items
        self.selection = selection
        self.title = title
        self.onSelect = onSelect
    }

    public var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    ChipPill(title(item), isSelected: item == selection) { onSelect(item) }
                }
            }
            .padding(.horizontal, BoomMetrics.margin)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        #if os(macOS)
        .modifier(EdgeFade())
        .pagedByArrows()
        #endif
    }
}

#if os(macOS)
/// On the Mac, the row fades out at an end with more pills beyond it, so a pill cut by the window's edge reads as a
/// row that scrolls on (the arrows show only under the pointer).
private struct EdgeFade: ViewModifier {
    private struct Ends: Equatable {
        var before = false
        var after = false
    }

    @State private var ends = Ends()

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Ends.self) { geometry in
                let offset = geometry.contentOffset.x
                let maximum = geometry.contentSize.width + geometry.contentInsets.trailing - geometry.containerSize.width
                return Ends(before: offset > -geometry.contentInsets.leading + 1, after: offset < maximum - 1)
            } action: { _, new in
                ends = new
            }
            .overlay {
                // The page's own colour over the ends, rather than a mask: cheaper, and the same on a plain page.
                HStack(spacing: 0) {
                    LinearGradient(colors: [BoomColor.background, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 56)
                        .opacity(ends.before ? 1 : 0)
                    Spacer(minLength: 0)
                    LinearGradient(colors: [.clear, BoomColor.background], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 56)
                        .opacity(ends.after ? 1 : 0)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}
#endif

/// One filter pill.
public struct ChipPill: View {
    private let title: String
    private let isSelected: Bool
    private let action: () -> Void

    public init(_ title: String, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .font(BoomFont.button)
                .lineLimit(1)
                .foregroundStyle(isSelected ? Color.black : BoomColor.textPrimary)
                .padding(.horizontal, 14)
                .frame(minHeight: BoomMetrics.chipHeight)
                .background(
                    isSelected ? BoomColor.chipSelected : BoomColor.chip,
                    in: RoundedRectangle(cornerRadius: 8))
                .frame(minHeight: BoomMetrics.minimumTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("chip")
    }
}
