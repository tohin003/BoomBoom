import BoomPlayer
import SwiftUI

/// The small sign that a song is already in one of the listener's own playlists. Sits where `DownloadBadge` sits, in the
/// same size and grey. Nothing when the song is not in a playlist.
public struct PlaylistBadge: View {
    private let isSaved: Bool
    private let baseSize: CGFloat
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1

    public init(_ isSaved: Bool, size: CGFloat = 13) {
        self.isSaved = isSaved
        baseSize = size
    }

    private var size: CGFloat { baseSize * min(scale, 1.6) }

    public var body: some View {
        if isSaved {
            Image(systemName: "text.badge.checkmark")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(BoomColor.textSecondary)
                .frame(width: size + 1, height: size + 1)
                .accessibilityElement()
                .accessibilityLabel("In a playlist")
                .accessibilityIdentifier("playlist.badge")
        }
    }
}

/// Both marks of a song, side by side: where it stands in the downloads, and whether it is in one of the listener's
/// playlists. Put it directly in a stack: it adds its marks as the stack's own children, so a song with neither takes
/// no room.
public struct SongMarks: View {
    private let videoId: String
    private let size: CGFloat

    @Environment(AppServices.self) private var services

    public init(_ videoId: String, size: CGFloat = 13) {
        self.videoId = videoId
        self.size = size
    }

    public var body: some View {
        DownloadBadge(services.downloads.state(of: videoId), size: size)
        PlaylistBadge(services.playlists.isSaved(videoId), size: size)
    }
}
