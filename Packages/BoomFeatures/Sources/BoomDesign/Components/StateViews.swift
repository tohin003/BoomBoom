import SwiftUI

/// Placeholders shaped like the content that is on its way, with a soft shimmer.
public struct LoadingView: View {
    /// The shape of the page being loaded.
    public enum Style: Sendable {
        /// Shelves of cards and rows (Home, Explore, a page of shelves).
        case shelves
        /// A plain list of rows (filtered search, a library tab).
        case list
        /// A big cover, title lines and a tracklist (album, playlist): one under the other, on the Mac side by side.
        case collection
        /// A wide banner, a name and shelves (artist).
        case artist
    }

    private let style: Style

    public init(_ style: Style = .shelves) {
        self.style = style
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: BoomMetrics.shelfSpacing) {
            switch style {
            case .shelves:
                SkeletonColumns()
                SkeletonCarousel()
                SkeletonCarousel()
            case .list:
                SkeletonRows(count: 9)
            case .collection:
                #if os(macOS)
                SkeletonCollection()
                #else
                VStack(spacing: 14) {
                    SkeletonBox(width: 240, height: 240, radius: BoomMetrics.cardRadius)
                    SkeletonBox(width: 200, height: 22)
                    SkeletonBox(width: 140, height: 14)
                    HStack(spacing: 12) {
                        ForEach(0..<2, id: \.self) { _ in SkeletonBox(height: 48, radius: 24) }
                    }
                    .frame(maxWidth: 400)
                    .padding(.horizontal, BoomMetrics.margin)
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                SkeletonRows(count: 6, covers: false)
                #endif
            case .artist:
                VStack(alignment: .leading, spacing: 12) {
                    SkeletonBox(height: 260, radius: 0)
                    SkeletonBox(width: 120, height: 14).padding(.horizontal, BoomMetrics.margin)
                    HStack(spacing: 10) {
                        SkeletonBox(width: 110, height: 36, radius: 18)
                        SkeletonBox(width: 110, height: 36, radius: 18)
                    }
                    .padding(.horizontal, BoomMetrics.margin)
                }
                SkeletonRows(count: 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .shimmering()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

/// A grey block in a skeleton.
public struct SkeletonBox: View {
    private let width: CGFloat?
    private let height: CGFloat
    private let radius: CGFloat

    public init(width: CGFloat? = nil, height: CGFloat, radius: CGFloat = 4) {
        self.width = width
        self.height = height
        self.radius = radius
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(BoomColor.surfaceRaised)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
    }
}

#if os(macOS)
/// An album or playlist in the Mac's window, with the measures of `CollectionHeader` and `TrackTable`, so that nothing moves
/// when the page arrives.
private struct SkeletonCollection: View {
    @State private var isWide = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 28) {
                SkeletonBox(width: 232, height: 232, radius: BoomMetrics.cardRadius)
                VStack(alignment: .leading, spacing: 0) {
                    SkeletonBox(width: 220, height: 24).padding(.bottom, 14)
                    SkeletonBox(width: 110, height: 12).padding(.bottom, 10)
                    SkeletonBox(width: 170, height: 12).padding(.bottom, 16)
                    SkeletonBox(height: 12).frame(maxWidth: 420).padding(.bottom, 10)
                    HStack(spacing: 14) {
                        SkeletonBox(height: 28, radius: 14).frame(maxWidth: 114)
                        SkeletonBox(height: 28, radius: 14).frame(maxWidth: 114)
                        ForEach(0..<3, id: \.self) { _ in
                            SkeletonBox(width: BoomMetrics.iconButton, height: BoomMetrics.iconButton, radius: BoomMetrics.iconButton / 2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The page itself stands 8 points higher than a loading one (`LoadStateView`).
            .padding(.top, 12)
            .padding(.bottom, 20 + (isWide ? 28 : 0))
            ForEach(0..<8, id: \.self) { index in
                HStack(spacing: 12) {
                    SkeletonBox(width: isWide ? 32 : 40, height: isWide ? 32 : 40)
                    SkeletonBox(width: [180, 140, 210, 160][index % 4], height: 12)
                }
                .frame(height: isWide ? 40 : 48)
            }
        }
        .padding(.horizontal, BoomMetrics.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 700 } action: { isWide = $0 }
    }
}
#endif

struct SkeletonRows: View {
    var count: Int
    var covers = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                HStack(spacing: BoomMetrics.rowSpacing) {
                    if covers {
                        SkeletonBox(width: BoomMetrics.rowCover, height: BoomMetrics.rowCover)
                    } else {
                        SkeletonBox(width: 28, height: 14)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBox(width: [180, 140, 210, 160][index % 4], height: 14)
                        SkeletonBox(width: [120, 160, 100, 140][index % 4], height: 12)
                    }
                }
                .frame(height: BoomMetrics.rowHeight)
            }
        }
        .padding(.horizontal, BoomMetrics.margin)
    }
}

struct SkeletonCarousel: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SkeletonBox(width: 170, height: 22)
                .padding(.horizontal, BoomMetrics.margin)
            HStack(spacing: 12) {
                ForEach(0..<3, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBox(
                            width: BoomMetrics.cardCover, height: BoomMetrics.cardCover, radius: BoomMetrics.cardRadius)
                        SkeletonBox(width: 120, height: 13)
                        SkeletonBox(width: 90, height: 11)
                    }
                }
            }
            .padding(.horizontal, BoomMetrics.margin)
            #if os(macOS)
            // Any width the page offers, asking for none: three covers set a loading page's least width.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            #else
            .frame(maxWidth: .infinity, alignment: .leading)
            #endif
            .clipped()
        }
    }
}

struct SkeletonColumns: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SkeletonBox(width: 150, height: 22).padding(.horizontal, BoomMetrics.margin)
            SkeletonRows(count: 4)
        }
    }
}

extension View {
    /// A light band sweeping across, for skeletons.
    public func shimmering() -> some View {
        modifier(Shimmer())
    }
}

private struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { proxy in
                        LinearGradient(
                            colors: [.clear, Color.white.opacity(0.07), .clear],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: proxy.size.width * 0.6)
                        .offset(x: phase * proxy.size.width * 1.4)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

/// A page that could not load: what went wrong, what to do about it, and Retry.
public struct ErrorView: View {
    private let message: String
    private let retry: (() -> Void)?

    public init(_ message: String = "Couldn't load this page.", retry: (() -> Void)? = nil) {
        self.message = message
        self.retry = retry
    }

    /// The message's first sentence is the heading, the rest goes under it.
    private var parts: (title: String, advice: String?) {
        guard let end = message.range(of: ". ") else {
            return (message.hasSuffix(".") ? String(message.dropLast()) : message, nil)
        }
        return (String(message[..<end.lowerBound]), String(message[end.upperBound...]))
    }

    public var body: some View {
        ContentUnavailableView {
            Label(parts.title, systemImage: "wifi.exclamationmark")
        } description: {
            if let advice = parts.advice { Text(advice) }
        } actions: {
            if let retry {
                Button("Retry", action: retry)
                    .buttonStyle(OutlinePillButtonStyle())
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

/// A quiet message for an empty list ("No results", "Nothing here yet").
public struct MessageView: View {
    private let title: String
    private let message: String?
    private let systemImage: String

    public init(_ title: String, message: String? = nil, systemImage: String = "music.note.list") {
        self.title = title
        self.message = message
        self.systemImage = systemImage
    }

    public var body: some View {
        // A heading: title case on the Mac, as written on the iPhone.
        ContentUnavailableView(
            DeviceText.title(title), systemImage: systemImage, description: message.map { Text($0) })
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
    }
}
