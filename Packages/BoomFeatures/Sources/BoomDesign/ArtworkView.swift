import BoomModels
import SwiftUI
#if canImport(UIKit)
import UIKit

/// A decoded picture: `UIImage` on the iPhone, `NSImage` on the Mac.
public typealias PlatformImage = UIImage
#else
import AppKit

/// A decoded picture: `UIImage` on the iPhone, `NSImage` on the Mac.
public typealias PlatformImage = NSImage
#endif

public extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

/// Fetches and keeps pictures: in memory for scrolling, on disk between launches.
public actor ImagePipeline {
    public static let shared = ImagePipeline()

    // NSCache does its own locking, so the cache may be read without hopping onto the actor.
    private nonisolated(unsafe) let memory: NSCache<NSURL, PlatformImage> = {
        let cache = NSCache<NSURL, PlatformImage>()
        cache.totalCostLimit = 96 << 20
        return cache
    }()
    private let session: URLSession
    private var inFlight: [URL: Task<PlatformImage, Error>] = [:]

    public init() {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 512 << 20, directory: nil)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    /// A picture already in memory, without waiting.
    public nonisolated func cached(_ url: URL) -> PlatformImage? {
        memory.object(forKey: url as NSURL)
    }

    public func image(for url: URL) async throws -> PlatformImage {
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        if let running = inFlight[url] { return try await running.value }
        let task = Task<PlatformImage, Error> { [session] in
            let (data, _) = try await session.data(from: url)
            guard let decoded = await Self.decoded(data) else { throw URLError(.cannotDecodeContentData) }
            return decoded
        }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        let image = try await task.value
        #if canImport(UIKit)
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        #else
        let cost = image.representations.map { $0.pixelsWide * $0.pixelsHigh * 4 }.max() ?? 0
        #endif
        memory.setObject(image, forKey: url as NSURL, cost: cost)
        return image
    }

    /// The picture ready to draw, its pixels already unpacked: a picture that still has to be unpacked does so on the
    /// main thread, in the frame that first shows it, which is the middle of a scroll. Not on the actor either, so one
    /// large picture does not hold up the others.
    private nonisolated static func decoded(_ data: Data) async -> PlatformImage? {
        #if canImport(UIKit)
        guard let image = PlatformImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
        #else
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return PlatformImage(data: data) }
        return PlatformImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        #endif
    }

    /// The picture's overall colour, darkened so white text reads on it. For the player's background.
    public nonisolated func backdropColor(of image: PlatformImage) -> Color {
        #if canImport(UIKit)
        guard let cgImage = image.cgImage else { return BoomColor.surface }
        #else
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return BoomColor.surface }
        #endif
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return BoomColor.surface }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let red = Double(pixel[0]) / 255, green = Double(pixel[1]) / 255, blue = Double(pixel[2]) / 255
        // Keep the hue, cap the brightness.
        let brightest = max(red, green, blue, 0.001)
        let scale = min(1, 0.42 / brightest)
        return Color(.sRGB, red: red * scale, green: green * scale, blue: blue * scale, opacity: 1)
    }
}

/// A cover, a video still or an artist's picture, loaded at the size it is drawn.
public struct ArtworkView: View {
    private let artwork: Artwork
    private let width: CGFloat
    private let height: CGFloat
    private let cornerRadius: CGFloat
    private let isCircle: Bool

    @Environment(\.displayScale) private var displayScale
    @Environment(\.artworkIsNear) private var isNear
    @State private var image: PlatformImage?
    /// The cover `image` is of.
    @State private var imageOf: Artwork?

    /// - Parameters:
    ///   - width: Points. The picture is fetched at this width times the screen's scale.
    ///   - height: Points; the same as `width` when left out.
    ///   - isCircle: Artists are round.
    public init(
        _ artwork: Artwork, width: CGFloat, height: CGFloat? = nil,
        cornerRadius: CGFloat = BoomMetrics.coverRadius, isCircle: Bool = false
    ) {
        self.artwork = artwork
        self.width = width
        self.height = height ?? width
        self.cornerRadius = cornerRadius
        self.isCircle = isCircle
    }

    private var url: URL? {
        artwork.url(pixelWidth: Int((max(width, height * artwork.aspectRatio) * displayScale).rounded(.up)))
    }

    public var body: some View {
        ZStack {
            BoomColor.surfaceRaised
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Image(systemName: isCircle ? "person.fill" : "music.note")
                    .font(.system(size: min(width, height) * 0.36))
                    .foregroundStyle(BoomColor.textTertiary)
            }
        }
        .frame(width: width, height: height)
        .clipShape(isCircle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: cornerRadius)))
        .accessibilityHidden(true)
        .task(id: isNear ? url : nil) {
            guard isNear, let url else {
                image = nil
                return
            }
            if let hit = ImagePipeline.shared.cached(url) {
                (image, imageOf) = (hit, artwork)
                return
            }
            if image != nil, imageOf == artwork {
                // The same cover at another size: the one there stays meanwhile, and while an edge is dragged none of
                // the sizes on the way is fetched.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            } else {
                image = nil
            }
            if let loaded = try? await ImagePipeline.shared.image(for: url), !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.15)) { image = loaded }
                imageOf = artwork
            }
        }
    }
}

extension EnvironmentValues {
    /// False while the covers' shelf is still far from the visible part of its page (`loadsArtworkWhenNear`): they
    /// are neither fetched nor kept until it comes near.
    @Entry public var artworkIsNear = true
}

extension View {
    /// The covers inside wait until this comes within two screens' height of what its scroll view shows, then load and
    /// stay. For a page made whole (the Mac's pages, the iPhone's Home): a shelf far below the screen would otherwise
    /// fetch and keep its covers whether or not anyone scrolls to it.
    public func loadsArtworkWhenNear() -> some View {
        modifier(NearArtwork())
    }
}

private struct NearArtwork: ViewModifier {
    /// Once near, for good: a cover already fetched is not dropped as its shelf scrolls away.
    @State private var isNear = false

    func body(content: Content) -> some View {
        content
            .environment(\.artworkIsNear, isNear)
            .onGeometryChange(for: Bool.self) { proxy in
                guard let visible = proxy.bounds(of: .scrollView) else { return true }
                let frame = proxy.frame(in: .scrollView)
                return frame.minY < visible.height * 3 && frame.maxY > -visible.height
            } action: { near in
                if near { isNear = true }
            }
    }
}
