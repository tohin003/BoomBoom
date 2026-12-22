import BoomDesign
import BoomModels
import BoomPlayer
import FeatureBrowse
import FeaturePlayer
import SwiftUI
import UIKit

/// For looking at the iPhone app's screens without a finger (the arguments shared with the Mac are in `Diagnostics`):
///   -BoomMadeUpAccount 1      the previews' made-up account and data: signed in, no network, nothing of the listener's
///   -BoomPanel upNext|lyrics|related   the player opens with that in the cover's place
///   -BoomSteps <step>@<s>,... at that moment:
///       play                  plays a made-up album from its second song (only with the made-up account)
///       play:<long|video>     plays that album with its second song made a very long title or a video
///       player:<pause|resume|next|loading|failed>   the player's own actions, or what it shows while a song is on
///                             its way or cannot be played
///       seek:<s>              goes to that second of the song
///       panel:<upNext|lyrics|related|none>  puts that in the cover's place, or the cover back
///       tab:<name>            taps that tab in the tab bar: home, explore, library, search
///       open:<album|artist|playlist>:<id>   opens that page as a link in a page or the player does
///       card:<album|playlist>:<id>   the next "open" of that page is as if from its card, which shows cover and title
///       pop                   goes back a page, as the back button does
///       cover:<player|account|none>         opens or closes what lies over the pages
///       sound:<open|graphic|parametric|preset>   opens the equaliser over the pages, changes its mode, or takes the
///                             next preset
///       scroll:<0...1>        scrolls the page in front to that part of its length; prints where it stopped and what
///                             the bars leave free
///       draw:<path>           writes what is in front to that PNG: the Mac stand-in's window cannot be captured from
///                             outside while a sheet is up
///   -BoomPrintTo <path>       what is printed goes to that file: the simulator hands an app's own output over late
/// Each prints "BOOM step ...". How much work a movement is: `-BoomMotionTest` (`PhoneMotionTest`).
@MainActor
enum PhoneDiagnostics {
    /// The made-up account's services, for `-BoomMadeUpAccount`.
    static let madeUpServices: AppServices? = UserDefaults.standard.bool(forKey: "BoomMadeUpAccount")
        ? AppServices.preview(api: PreviewMusicAPI(), account: PreviewMusicAPI.previewAccount) : nil

    static var launchPanel: NowPlayingPanel? {
        UserDefaults.standard.string(forKey: "BoomPanel").flatMap(NowPlayingPanel.init(rawValue:))
    }

    static func run(
        services: AppServices, router: ShellRouter, panel: Binding<NowPlayingPanel?>, openEqualizer: @escaping () -> Void
    ) async {
        let steps = steps(from: "BoomSteps").map { (at: $0.at, words: $0.words, isMeasured: false) }
            + PhoneMotionTest.steps.map { (at: $0.at, words: $0.words, isMeasured: true) }
        guard !steps.isEmpty || madeUpServices != nil else { return }
        // Each line at once, also into a file.
        if let path = UserDefaults.standard.string(forKey: "BoomPrintTo") { freopen(path, "a", stdout) }
        setvbuf(stdout, nil, _IOLBF, 0)
        if let madeUpServices { await PreviewListening.seed(madeUpServices) }
        let started = ContinuousClock.now
        for step in steps.sorted(by: { $0.at < $1.at }) {
            try? await Task.sleep(until: started + .seconds(step.at))
            guard !Task.isCancelled else { return }
            if step.isMeasured {
                await PhoneMotionTest.run(step.words, page: frontPage()) {
                    await take(step.words, services: services, router: router, panel: panel, openEqualizer: openEqualizer)
                }
            } else {
                let said = await take(step.words, services: services, router: router, panel: panel, openEqualizer: openEqualizer)
                print("BOOM step \(step.words.joined(separator: ":")): \(said)")
            }
        }
    }

    /// The `<step>@<s>,...` of a launch argument.
    static func steps(from argument: String) -> [(at: Double, words: [String])] {
        (UserDefaults.standard.string(forKey: argument) ?? "").split(separator: ",").compactMap { spec in
            spec.lastIndex(of: "@").flatMap { mark in
                Double(spec[spec.index(after: mark)...]).map { (at: $0, words: spec[..<mark].split(separator: ":").map(String.init)) }
            }
        }
    }

    private static func take(
        _ words: [String], services: AppServices, router: ShellRouter, panel: Binding<NowPlayingPanel?>,
        openEqualizer: @escaping () -> Void
    ) async -> String {
        switch (words.first, words.count) {
        case ("play", 1...2):
            guard let album = try? await madeUpServices?.api.album(id: "MPREb_afterhoursatlas") else { return "no made-up account" }
            var tracks = album.tracks
            if words.last == "long" { tracks[1].title = "Everything We Said at the Edge of the Northern Sea (Extended Night Version)" }
            if words.last == "video" { tracks[1].kind = .video }
            services.player.play(songs: tracks, startAt: 1, source: nil)
        case ("player", 2):
            let player = services.player
            switch words[1] {
            case "pause": player.pause()
            case "resume": player.resume()
            case "next": player.next()
            case "loading": player.engine(SimulatedEngine(), didChange: .loading)
            case "failed": player.engine(SimulatedEngine(), didChange: .failed("This song can't be played right now."))
            default: return "not understood"
            }
        case ("seek", 2):
            services.player.seek(to: Double(words[1]) ?? 0)
        case ("panel", 2):
            withAnimation(.spring(duration: 0.42, bounce: 0.08)) { panel.wrappedValue = NowPlayingPanel(rawValue: words[1]) }
        case ("tab", 2):
            guard let place = BrowseTab(rawValue: words[1]).flatMap(BrowseTab.allCases.firstIndex(of:)) else { return "no such tab" }
            return tapTab(place)
        case ("open", 3):
            router.open(BrowseEndpoint(browseId: words[2], pageType: .init(rawValue: words[1]) ?? .generic))
        case ("card", 3):
            let api = services.api
            if words[1] == "album" {
                TappedCard.last = (try? await api.album(id: words[2])).map { .album($0.album) }
            } else {
                TappedCard.last = (try? await api.playlist(id: words[2])).map { .playlist($0.playlist) }
            }
        case ("pop", 1):
            guard let stack = views(UIView.self, in: window ?? UIView()).lazy.compactMap({ $0.next as? UINavigationController })
                .first(where: { $0.viewControllers.count > 1 && $0.view.window != nil }) else { return "no page to leave" }
            stack.popViewController(animated: true)
        case ("sound", 2):
            let equalizer = services.equalizer
            switch words[1] {
            case "open": openEqualizer()
            case "preset":
                let place = equalizer.presets.firstIndex { $0.id == equalizer.selectedPresetID } ?? 0
                withAnimation(.snappy(duration: 0.35)) { equalizer.select(equalizer.presets[(place + 1) % equalizer.presets.count]) }
            default:
                guard let mode = EqualizerMode(rawValue: words[1]) else { return "not understood" }
                withAnimation(.snappy(duration: 0.3)) { equalizer.setMode(mode) }
            }
        case ("cover", 2):
            switch words[1] {
            case "player": router.show(.player)
            case "account": router.show(.account)
            default:
                router.isShowing(.player).wrappedValue = false
                router.isShowing(.account).wrappedValue = false
            }
        case ("scroll", 2):
            guard let part = Double(words[1]) else { return "not understood" }
            return await scroll(to: part)
        case ("draw", 2):
            guard let front = topController(window?.rootViewController)?.view else { return "no window" }
            let image = UIGraphicsImageRenderer(bounds: front.bounds).pngData { _ in
                front.drawHierarchy(in: front.bounds, afterScreenUpdates: true)
            }
            return (try? image.write(to: URL(filePath: words[1]))) == nil ? "not written" : "drawn"
        default: return "not understood"
        }
        return "done"
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
    }

    /// Asks and tells the tab bar controller's delegate, as the controller does for a finger: that is how SwiftUI
    /// hears of a tap, on the selected tab too.
    private static func tapTab(_ place: Int) -> String {
        guard let controller = tabs(window?.rootViewController), controller.tabs.indices.contains(place),
              let delegate = controller.delegate
        else { return "no tab bar" }
        let tab = controller.tabs[place], previous = controller.selectedTab
        guard delegate.tabBarController?(controller, shouldSelectTab: tab) != false else { return "refused" }
        controller.selectedTab = tab
        delegate.tabBarController?(controller, didSelectTab: tab, previousTab: previous)
        return "tapped"
    }

    private static func tabs(_ controller: UIViewController?) -> UITabBarController? {
        controller as? UITabBarController ?? controller?.children.lazy.compactMap(tabs).first
    }

    private static func scroll(to part: Double) async -> String {
        var said = "nothing to scroll"
        // A lazy page grows as it is drawn: again until its end stays put.
        for _ in 0..<6 {
            guard let page = frontPage() else { return said }
            let inset = page.adjustedContentInset
            let end = page.contentSize.height + inset.bottom - page.bounds.height
            page.setContentOffset(CGPoint(x: page.contentOffset.x, y: -inset.top + (end + inset.top) * part), animated: true)
            try? await Task.sleep(for: .milliseconds(450))
            said = "at \(Int(page.contentOffset.y)) of \(Int(end)), \(Int(inset.top)) free above, \(Int(inset.bottom)) below"
        }
        return said
    }

    /// The longest page that can be scrolled in what is in front.
    private static func frontPage() -> UIScrollView? {
        guard let window else { return nil }
        let front = topController(window.rootViewController)?.viewIfLoaded ?? window
        return views(UIScrollView.self, in: front)
            .filter {
                $0.window != nil && !isHidden($0) && $0.bounds.height > 300
                    && $0.contentSize.height + $0.adjustedContentInset.top + $0.adjustedContentInset.bottom > $0.bounds.height
            }
            .max { $0.contentSize.height < $1.contentSize.height }
    }

    private static func topController(_ controller: UIViewController?) -> UIViewController? {
        controller?.presentedViewController.map { topController($0) } ?? controller
    }

    private static func isHidden(_ view: UIView) -> Bool {
        view.isHidden || view.alpha < 0.01 || view.superview.map(isHidden) == true
    }

    private static func views<Kind: UIView>(_ kind: Kind.Type, in view: UIView) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }
}
