import BoomDesign
import BoomModels
import BoomPlayer
import FeatureBrowse
import FeaturePlayer
import SwiftUI
import UIKit

/// The whole app on screen: the browsing frame with the mini player on its tab bar, what the router lays over it (the
/// full player, the account sheet), and the sheets any screen can ask for (equaliser, sign-in, save to playlist).
struct RootView: View {
    let model: AppModel

    @State private var router = ShellRouter(start: Diagnostics.launchStart)
    @State private var sheet: BoomSheet?
    /// What has the cover's place in the player; the cover itself each time the player opens.
    @State private var playerPanel = PhoneDiagnostics.launchPanel
    /// The player grows out of the mini player and shrinks back into it.
    @Namespace private var playerZoom
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        BrowseShell(router: router) {
            MiniPlayerBar(onExpand: { router.show(.player) })
                .matchedTransitionSource(id: ShellRouter.Cover.player, in: playerZoom)
        }
        .overlay(alignment: .top) { UpdateCard(updates: model.updates) }
        .presentsSheets($sheet, model: model, router: router)
        .fullScreenCover(isPresented: router.isShowing(.player), onDismiss: { playerPanel = nil }) {
            CoverSheets(model: model, router: router) { PlayerScreen(panel: $playerPanel) }
                .navigationTransition(.zoom(sourceID: ShellRouter.Cover.player, in: playerZoom))
        }
        .sheet(isPresented: router.isShowing(.account)) {
            CoverSheets(model: model, router: router) { AccountScreen() }
        }
        // The hidden tab reaches the network, which the made-up account must not.
        .background(WindowReader { window in
            if PhoneDiagnostics.madeUpServices == nil { model.start(in: window) }
        })
        .task { if Diagnostics.looksForUpdates { model.updates.start() } }
        .task {
            await PhoneDiagnostics.run(
                services: model.shownServices, router: router, panel: $playerPanel, openEqualizer: { sheet = .equalizer })
        }
        .task {
            // Diagnostic launches can open a screen without a finger: -BoomShow player | equalizer.
            guard let show = UserDefaults.standard.string(forKey: "BoomShow") else { return }
            try? await Task.sleep(for: Diagnostics.showDelay)
            switch show {
            case "player": router.show(.player)
            case "equalizer": sheet = .equalizer
            case "signin": sheet = .signIn(profile: model.browser.activeProfileID)
            default: break
            }
        }
        .onChange(of: scenePhase) { _, phase in
            BoomTrace.note("app \(phase == .active ? "active" : phase == .background ? "in the background" : "inactive")")
        }
    }
}

/// The sheets any screen can ask for. Only one shows at a time, so one value says which.
private enum BoomSheet: Identifiable {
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

/// What lies over the frame, with sheets of its own: a sheet can only come up from the view in front.
private struct CoverSheets<Content: View>: View {
    let model: AppModel
    let router: ShellRouter
    @ViewBuilder let content: Content
    @State private var sheet: BoomSheet?

    var body: some View {
        content
            .showsDownloadNotices()
            .presentsSheets($sheet, model: model, router: router)
    }
}

private extension View {
    /// Gives the pages the app's services and a navigator, and shows the sheets that navigator asks for.
    func presentsSheets(_ sheet: Binding<BoomSheet?>, model: AppModel, router: ShellRouter) -> some View {
        modifier(SheetPresenter(sheet: sheet, model: model, router: router))
    }
}

private struct SheetPresenter: ViewModifier {
    @Binding var sheet: BoomSheet?
    let model: AppModel
    let router: ShellRouter

    func body(content: Content) -> some View {
        content
            .environment(model.shownServices)
            .environment(model.updates)
            .environment(\.boomNavigator, navigator)
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .equalizer:
                    EqualizerScreen()
                        .environment(model.shownServices)
                        .presentationDragIndicator(.visible)
                case .signIn(let profile):
                    SignInSheet(browser: model.browser, session: model.shownServices.session, profile: profile)
                case .saveToPlaylist(let songs):
                    SaveToPlaylistSheet(songs: songs)
                        .environment(model.shownServices)
                        .environment(\.boomNavigator, navigator)
                }
            }
    }

    private var navigator: BoomNavigator {
        let session = model.shownServices.session
        return BoomNavigator(
            open: { router.open($0) },
            openEqualizer: { sheet = .equalizer },
            addToPlaylist: { songs in
                sheet = session.isSignedIn ? .saveToPlaylist(songs) : .signIn(profile: model.browser.activeProfileID)
            },
            signIn: { sheet = .signIn(profile: model.browser.activeProfileID) },
            addAccount: {
                guard let profile = session.beginAddingAccount() else { return }
                sheet = .signIn(profile: profile)
            })
    }
}

private extension AppModel {
    /// What the screens show: the listener's own, or the made-up account's.
    var shownServices: AppServices { PhoneDiagnostics.madeUpServices ?? services }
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
