import BoomDesign
import BoomModels
import BoomPlayer
import FeatureBrowse
import FeaturePlayer
import SwiftUI
import UIKit

/// The whole app on screen: the browsing frame, the mini player above its tab bar, the full player over everything,
/// and the sheets any screen can ask for (equaliser, sign-in, save to playlist).
struct RootView: View {
    let model: AppModel

    /// The sheets any screen can ask for. Only one shows at a time, so one value says which.
    private enum Sheet: Identifiable {
        case equalizer
        /// Google's sign-in, into this browser profile: the active one, or a new one for another account.
        case signIn(profile: String)
        case saveToPlaylist([Song])

        var id: String {
            switch self {
            case .equalizer: "equalizer"
            case .signIn(let profile): "signIn:" + profile
            case .saveToPlaylist(let songs): "save:" + songs.map(\.videoId).joined(separator: ",")
            }
        }
    }

    @State private var isPlayerOpen = false
    @State private var sheet: Sheet?
    /// A page asked for from outside the frame (the full player's "Go to album"): the relay inside the frame opens it.
    @State private var pageToOpen: BrowseEndpoint?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            BrowseShell(start: Diagnostics.launchStart, willOpen: { isPlayerOpen = false }) {
                MiniPlayerBar(onExpand: { isPlayerOpen = true })
                    .background(PageRelay(page: $pageToOpen))
            }
            NowPlayingOverlay(isExpanded: $isPlayerOpen)
        }
        .background(WindowReader { window in model.start(in: window) })
        .environment(model.services)
        .environment(\.boomNavigator, navigator)
        .task {
            // Diagnostic launches can open a screen without a finger: -BoomShow player | equalizer.
            guard let show = UserDefaults.standard.string(forKey: "BoomShow") else { return }
            try? await Task.sleep(for: Diagnostics.showDelay)
            switch show {
            case "player": isPlayerOpen = true
            case "equalizer": sheet = .equalizer
            case "signin": sheet = .signIn(profile: model.browser.activeProfileID)
            default: break
            }
        }
        .onChange(of: scenePhase) { _, phase in
            BoomTrace.note("app \(phase == .active ? "active" : phase == .background ? "in the background" : "inactive")")
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .equalizer:
                EqualizerScreen()
                    .environment(model.services)
                    .presentationDragIndicator(.visible)
            case .signIn(let profile):
                SignInSheet(browser: model.browser, session: model.services.session, profile: profile)
            case .saveToPlaylist(let songs):
                SaveToPlaylistSheet(songs: songs)
                    .environment(model.services)
                    .environment(\.boomNavigator, navigator)
            }
        }
    }

    private var navigator: BoomNavigator {
        BoomNavigator(
            open: { endpoint in
                isPlayerOpen = false
                pageToOpen = endpoint
            },
            openEqualizer: { sheet = .equalizer },
            addToPlaylist: { songs in
                sheet = model.services.session.isSignedIn
                    ? .saveToPlaylist(songs) : .signIn(profile: model.browser.activeProfileID)
            },
            signIn: { sheet = .signIn(profile: model.browser.activeProfileID) },
            addAccount: {
                guard let profile = model.services.session.beginAddingAccount() else { return }
                sheet = .signIn(profile: profile)
            })
    }
}

/// Sits inside the frame, where the navigator pushes onto the current tab, and opens pages asked for from outside.
private struct PageRelay: View {
    @Binding var page: BrowseEndpoint?
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        Color.clear
            .onChange(of: page) { _, wanted in
                guard let wanted else { return }
                page = nil
                navigator.open(wanted)
            }
    }
}

/// Finds the window the app is drawn in.
private struct WindowReader: UIViewRepresentable {
    let onWindow: (UIWindow) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = ProbeView()
        view.onWindow = onWindow
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    private final class ProbeView: UIView {
        var onWindow: ((UIWindow) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
