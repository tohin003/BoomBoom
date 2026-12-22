import BoomModels
import BoomPlayer
import InnerTube
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Everything that lives as long as the app does: the hidden YouTube Music tab, the data client that borrows its
/// sign-in, and the player.
@MainActor
@Observable
final class AppModel {
    let browser: HiddenBrowser
    let runtime: BoomRuntime
    var services: AppServices { runtime.services }

    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var diagnostics: Diagnostics?

    init() {
        let browser = HiddenBrowser()
        let api = InnerTubeClient(sessionProvider: BrowserSessionProvider(browser: browser))
        self.browser = browser
        // Application Support, as the downloads' own list; unlike the downloads it is backed up.
        #if os(iOS)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #else
        // The Mac app is not sandboxed: Application Support is shared by every app, so it keeps a folder of its own.
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "BoomBoom", directoryHint: .isDirectory)
        #endif
        runtime = BoomRuntime(
            api: api, browser: browser, listeningURL: support.appending(path: "Listening.json"),
            playlistsURL: support.appending(path: "Playlists.json"))
    }

    #if os(iOS)
    /// Called once the app's window exists: the hidden tab only runs properly inside a window.
    func start(in window: UIWindow) {
        browser.attach(to: window)
        start()
    }
    #endif

    /// Loads the hidden tab and starts the work that lasts as long as the app, once. The tab's web view must be in a
    /// window first: on the iPhone the app's own, on the Mac a window of its own that nobody sees.
    func start() {
        guard !didStart else { return }
        didStart = true
        browser.start()
        diagnostics = Diagnostics(runtime: runtime)
        seedListening()
        indexPlaylists()
        shareTop()
        #if os(iOS)
        // The 7-day signing is the iPhone's: the Mac app is signed ad hoc and never expires.
        Task { await BuildExpiryReminder.sync() }
        #endif
    }

    /// On the first day the top list starts from the account's history: each time the listener is signed in and
    /// nothing has been counted yet, it is fetched once in the background. A failure waits for the next sign-in or launch.
    private func seedListening() {
        let services = services
        Task {
            for await signedIn in Observations({ services.session.isSignedIn }) where signedIn {
                guard services.listening.listens.isEmpty, let history = try? await services.api.history() else { continue }
                services.listening.seed(history.shelves.flatMap(\.items).compactMap { item in
                    if case .song(let song) = item { song } else { nil }
                })
                await services.topSharing?.look()
            }
        }
    }

    /// Keeps "My Top 100" the same on all of the listener's devices: from now on, and each time the app comes to the front.
    private func shareTop() {
        guard let sharing = services.topSharing else { return }
        sharing.start()
        #if os(iOS)
        let cameToFront = UIApplication.didBecomeActiveNotification
        #else
        let cameToFront = NSApplication.didBecomeActiveNotification
        #endif
        Task {
            for await _ in NotificationCenter.default.notifications(named: cameToFront).map({ _ in }) { sharing.lookSoon() }
        }
    }

    /// Keeps the record of which playlists hold which songs current, in the background: read once the listener is
    /// signed in at launch, and forgotten and read again whenever the active account changes.
    private func indexPlaylists() {
        let services = services
        Task {
            var revision = services.session.revision
            for await (now, signedIn) in Observations({ (services.session.revision, services.session.isSignedIn) }) {
                if now != revision {
                    revision = now
                    services.playlists.clear()
                }
                // Not awaited, so a switch during a read clears at once; the index drops the older read's answer.
                if signedIn { Task { await services.playlists.refresh() } }
            }
        }
    }
}

/// Gives the data client the hidden tab's identity: its cookies (the Google sign-in) and the web app's own
/// version and visitor id. Until the tab has loaded for the first time, those come from the start page.
struct BrowserSessionProvider: InnerTubeSessionProviding {
    let browser: HiddenBrowser
    private let fallback = BootstrapSessionProvider(
        language: Locale.current.language.languageCode?.identifier ?? "en",
        region: Locale.current.region?.identifier ?? "US")

    init(browser: HiddenBrowser) {
        self.browser = browser
    }

    func currentSession() async throws -> InnerTubeSession {
        let snapshot = await browser.sessionSnapshot()
        var clientVersion = snapshot.clientVersion
        var visitorData = snapshot.visitorData
        if clientVersion == nil {
            let base = try? await fallback.currentSession()
            clientVersion = base?.clientVersion
            visitorData = visitorData ?? base?.visitorData
        }
        return InnerTubeSession(
            clientVersion: clientVersion ?? BootstrapSessionProvider.fallbackClientVersion,
            visitorData: visitorData,
            language: snapshot.language ?? Locale.current.language.languageCode?.identifier ?? "en",
            region: snapshot.region ?? Locale.current.region?.identifier ?? "US",
            userAgent: snapshot.userAgent,
            cookies: snapshot.cookies,
            authUser: snapshot.authUser ?? "0",
            onBehalfOfUser: snapshot.onBehalfOfUser)
    }
}
