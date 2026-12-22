# BoomBoom: notes for everyone working in this repository

BoomBoom is a native iPhone music app for one person's own iPhone 17 (iOS 26 and later, signed with a free Apple ID,
never sent to the App Store). It looks and works like a YouTube Music-style player with a **yellow** theme and its
own name and icon. Behind the screens runs a hidden, ad-blocking browser tab on `music.youtube.com`:

- **Data** (search, suggestions, home, albums, artists, playlists, library, likes) comes from YouTube Music's own web
  API ("InnerTube"), called from Swift with the hidden tab's cookies, so the listener's Google sign-in applies.
- **Audio** is fetched by the real YouTube player inside the hidden tab (ad-free). The audio bytes are captured as
  the player hands them to the browser's media pipeline and are decoded and played **natively** (AVAudioEngine), which
  is what makes the equaliser, the amplifier, background playback and Lock Screen / Dynamic Island controls possible.

Quality and accuracy come first. No YouTube or YouTube Music logos, names or artwork anywhere in the app.

## Layout and who owns what

| Path | What | Owner |
|---|---|---|
| `Packages/BoomCore/Sources/BoomModels` | The shared models and the `MusicAPI` protocol. **Frozen contract.** | lead |
| `Packages/BoomCore/Sources/InnerTube` | The YouTube Music data client (`InnerTubeClient: MusicAPI`) | data worker |
| `Packages/BoomEngine` | Hidden browser, audio capture, demuxer, decoder, audio engine, equaliser, player state | lead |
| `Packages/BoomEngine/Sources/BoomPlayer` | What screens talk to: `AppServices`, `PlayerStore`, `EqualizerStore`, `SessionStore`. **Frozen contract.** | lead |
| `Packages/BoomFeatures/Sources/BoomDesign/{Theme,ArtworkView,Navigator}.swift` | Tokens, the cover view, the navigator. **Frozen contract.** | lead |
| `Packages/BoomFeatures/Sources/BoomDesign/Components` | Shared rows, cards, shelves, pills, menus | browse UI worker |
| `Packages/BoomFeatures/Sources/FeatureBrowse`, `Gallery/Browse` | The app's frame and the browsing screens; their demo app | browse UI worker |
| `Packages/BoomFeatures/Sources/FeaturePlayer`, `Gallery/Player` | Mini player, full player, equaliser; their demo app | player UI worker |
| `App/` | The app target: a thin shell that wires the packages together | lead |
| `Mac/` | The Mac app target `BoomBoomMac`: its shell (`Mac/Sources`), launch arguments (`MacDiagnostics.swift`), `install.sh` | lead |
| `Packages/BoomFeatures/Sources/FeatureBrowse/Shell/BrowseWindow.swift`, `FeaturePlayer/Mac*.swift`, `FeaturePlayer/PlayerCommands.swift` | The Mac window, its player bar, side panel, Now Playing and Controls menu | lead |
| `Packages/BoomMac` | The Mac-only notch light, notch island and menu bar player (`FeatureNotch`), and their demo | lead |
| `Tools/IconGen`, `App/Resources/Assets.xcassets` | Icon and colour assets | icon worker |
| `Renewer/`, `scripts/renew.sh` | The Mac menu-bar item that renews the 7-day signing | renewer worker |
| `project.yml`, every `Package.swift`, `Config/` | Project structure | lead |

## Rules

1. **Stay in your own paths.** Other workers edit this checkout at the same time. Do not edit, move or reformat
   files outside the paths your task names. If a contract (`BoomModels`, a `Package.swift`) needs changing, do not
   change it: say exactly what you need in your final report.
2. **No git commits, no pushes, no `git init`.** The lead handles version control.
3. **Swift 6 language mode, strict concurrency, iOS 26 / macOS 26 SDK APIs** (Xcode 27, Swift 6.4). No third-party
   dependencies without the lead's say-so. No force unwraps or `try!` on data that comes from the network.
4. **Verify before you report.** Build what you wrote and run its tests. Say plainly what you ran and what you could
   not verify. A wrong "done" costs more than an honest "not verified".
5. **Builds:** give `xcodebuild` your own `-derivedDataPath build/dd-<your-task>.noindex` so parallel builds do not collide. The ending keeps macOS from listing every built BoomBoom.app among the owner's applications (it did: 95 of them).
   Simulators: use only the simulator your task names (each worker has its own, so screenshots do not show another
   worker's app); if none is named, "iPhone 17". Never install on or launch anything on the physical iPhone.
   No simulator is kept on this Mac (all were removed on 14 November 2026 to free 20 GB): make the one you need
   first, `xcrun simctl create "iPhone 17" "iPhone 17"`, and delete it when the work is done. On a simulator that
   is busy playing a song, a synthetic tap on a switch or a system dialog is often ignored (an idle app takes every
   one): repeat a tap that changed nothing, as `BrowseUITests.flip` does, before calling it a fault.
6. **Never write secrets, cookies, tokens or the person's e-mail address** into files, logs or reports.
7. Comments say what the code is for, in plain words. No comment noise.
8. **"Up next" recommendations stay as given.** Apart from leaving out unavailable songs and songs already queued,
   the songs the service returns for "Up next" (a radio, more of it, autoplay after a list, a queue started from the
   service's own endpoint) keep the service's order, shuffle on or off. Only the listener's own actions change Up next
   after that. The owner asked for this on 7 December 2026.

9. **Test launches of the Mac app never touch the owner's data.** The owner uses the Mac app on this Mac with their
   own account; test plays once landed in their history. Build test copies under their own app identifier and
   folder, `xcodebuild ... -derivedDataPath build/dd-<task>.noindex BOOM_BUNDLE_ID=io.github.boomboom.<task>`, and launch
   them with a home folder of their own and no sound:
   `CFFIXED_USER_HOME="$PWD/build/home-<task>" build/dd-<task>.noindex/Build/Products/Debug/BoomBoom.app/Contents/MacOS/BoomBoom -BoomSilent 1 …`
   (the home folder moves Application Support, WebKit and caches, not preferences: hence the identifier). Before and
   after, compare `defaults export io.github.tohin003.BoomBoom.mac - | md5` (never print the export) and the
   modification times in `~/Library/Application Support/BoomBoom/`; if they change, stop and say so. Drive the app
   with launch arguments, not the pointer or keyboard; capture only its own windows (`screencapture -x -o -l`); keep
   runs short (the notch light shows on the real screen) and leave nothing running. Never launch a build with the
   real identifier, such as the one `Mac/install.sh` makes. At the end, `defaults delete io.github.boomboom.<task>.mac`
   and delete the copy. One that crashed leaves a message on the owner's screen, and its "Reopen" starts the copy without
   the test home: `Launch` in `Mac/Sources/BoomBoomMacApp.swift` ends it then, as long as it has such an identifier.
10. **State is explicit.** A lifecycle or mode is one value (an enum, or one optional) that says which state the thing
   is in, changed in one place that shows the allowed moves: never several booleans, optionals or counters of which
   only some combinations make sense. Whatever waits on a request names what it is for (the song, the queue), so a
   late answer cannot touch a newer state. Keep the moves pure and check them with a test or a self-check.
11. **Movements keep the screen's rate.** What changes in a movement (the sidebar's edge, the side panel, Now Playing) is
   read only by the small view that moves, never in the body of `MacRootView` or `BrowseWindow`: their search field takes
   functions, which SwiftUI cannot compare, so each run of such a body hands every page a new environment and makes all its
   covers again (100 ms). A binding made in a body counts as read there. Covers take their size from the window, never from a
   width that is being animated. On the iPhone a page that slides in shows what the tapped card knew, and is filled at rest.
   Before and after a change to any of this, compare `-BoomMotionTest` on the same load (`MacMotionTest`, `PhoneMotionTest`).

## Signing

Each person signs with their own Personal Team and an app identifier of their own, both in
`Config/Local.xcconfig` (written by `install.sh`, not in git; `Config/Base.xcconfig` holds no one's values).
