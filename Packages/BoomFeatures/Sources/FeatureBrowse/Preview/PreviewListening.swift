import BoomModels
import BoomPlayer
import Foundation

/// Gives a preview's `services` something listened to, so the "Recently played" and "Most listened" shelves, "My Top
/// 100" and the marks have something to show. For the demo apps; the real app counts real plays.
///
/// Launch arguments (read through UserDefaults): `-listen none` leaves the listening empty; `-keeptop 0` turns off
/// keeping the top songs on the phone.
public enum PreviewListening {
    /// Songs from three albums: about three dozen heard once, the first fourteen played 14, 13, ... 1 times, and a few
    /// of them put in one of the listener's own playlists.
    @MainActor
    public static func seed(_ services: AppServices) async {
        let defaults = UserDefaults.standard
        services.listening.keepsTopDownloaded = defaults.string(forKey: "keeptop") != "0"
        guard defaults.string(forKey: "listen") != "none" else { return }
        var songs: [Song] = []
        for id in ["MPREb_afterhoursatlas", "MPREb_kodachromeweather", "MPREb_smallhours", "MPREb_tinroofpsalms", "MPREb_fieldnotesforlovers"] {
            songs += (try? await services.api.album(id: id).tracks) ?? []
        }
        guard songs.count > 20 else { return }
        services.listening.seed(songs)
        let start = Date().addingTimeInterval(-3600)
        var tick = 0.0
        for round in 1...14 {
            for (index, song) in songs.prefix(14).enumerated() where 14 - index >= round {
                tick += 1
                services.listening.record(song, at: start.addingTimeInterval(tick))
            }
        }
        // The previews' playlists cannot be edited, so what the app would read from the account is told to the index.
        services.playlists.noteAdded([songs[1], songs[3], songs[5], songs[20], songs[22]].map(\.videoId), to: "PLpreview")
    }
}
