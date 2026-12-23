# BoomBoom

**The best sound your device can make, as loud as you want it, without loss or distortion, and without ads.**

A native music player for Mac, iPhone and Android with a sound engine of its own: an equaliser (ten bands or parametric),
an amplifier, and stages made for headphones and for the device's own speakers. It plays YouTube Music, in the background
too. On the iPhone it is installed from Xcode with a free Apple ID (never from the App Store) and re-signed every 7 days by
a small Mac menu-bar item.

**To install it on your own iPhone, follow [INSTALL.md](INSTALL.md):** five small steps, no programming. The line it
gives you fetches the newest release: `bash -c "$(curl -fsSL https://getboomboom.vercel.app/iphone.sh)"`

**For a Mac** with Apple silicon and macOS 26 or newer, download `BoomBoom.dmg` from
[getboomboom.vercel.app](https://getboomboom.vercel.app/#mac), open it and drag BoomBoom onto Applications. BoomBoom has no
paid Apple developer account, so macOS refuses the first start: choose **Done**, then **System Settings › Privacy &
Security › Open Anyway**. That is needed once for each download.

BoomBoom is a personal project and is not affiliated with YouTube or Google. It plays YouTube Music without ads and
in the background, which YouTube's terms do not allow; use it for your own listening and at your own risk.

## How it works

Behind the screens runs a hidden browser tab on `music.youtube.com`, signed in with the listener's own Google account
if they choose to sign in.

| Part | What it does |
|---|---|
| **Hidden tab** (`BoomPlayer/Web`) | One `WKWebView`. A script injected at document start (`Resources/boom-tap.js`) removes the ad instructions from the player's answers, keeps the page silent, narrows the formats to the best audio on offer, and copies the audio the page's own player appends to the browser's media pipeline over to the app. |
| **Capture broker** (`BoomPlayer/Capture/StreamBroker.swift`) | Tells the page's player which song to load, demuxes what arrives, and keeps moving the paused player's playhead so a whole song arrives in seconds. Fetches the playing song first, then the next, then a few more. Finished songs are kept on disk. |
| **Audio engine** (`BoomAudio`, `CBoomAudio`) | WebM/Opus and fragmented-MP4/AAC demuxers, Apple's decoders, and the real-time side in portable C: a lock-free ring buffer, the render routine, and the sound processor (`BoomDSP`): level → ten bands or up to sixteen points, bass, treble → deep bass, air → width, crossfeed, spatial → speaker separation → balance, level → an amplifier that rides five parts of the spectrum → a look-ahead true-peak limiter, with meters and a spectrum for the screen. Everything runs at 48 kHz in 64-bit arithmetic with no resampling, inside the render callback. Nothing goes past full scale, with the limiter's switch on or off; with the equaliser and Full Sound off, the samples pass through bit for bit, 21 ms later. **Speaker separation** works only on the loudspeakers built into the device, which stand so close together that each ear hears both: it takes the far one's part away at each ear (a filter for the device's angle, on the difference of the sides only, made by `Tools/HRIR/make_separation.py` from head recordings), so what both sides share is not touched. In a loud song it gives way for moments rather than make the song quieter. Android runs the same C without the points, the amplifier and Full Sound (5 ms). |
| **Data client** (`BoomCore/InnerTube`) | Search, suggestions, Home, Explore, albums, artists, playlists, the library and likes, from YouTube Music's own web API, using the hidden tab's cookies. |
| **Screens** (`BoomFeatures`) | SwiftUI: the frame and browsing screens (`FeatureBrowse`), the player, queue, lyrics and equaliser (`FeaturePlayer`), shared pieces (`BoomDesign`). |
| **App** (`App/`) | Wires the packages together. |

Audio quality: the script leaves the page's player exactly one audio format to choose, the best stereo one its
answer offers (about 130-150 kbps Opus on a normal account, 256 kbps with Premium), so it can never fall back to a
low-bitrate stream. The player's details line shows what is really being played, measured from the captured bytes.

`AGENTS.md` has the layout, ownership and rules for anyone (or any agent) working in the repository.

`Android/` holds the Android version: the same page script and the same sound processor (the C in
`CBoomAudio`, compiled in place), a Rust engine core, Kotlin stores and data client, and Jetpack Compose screens.
The hidden tab is an Android WebView. It is shared as an APK file: **download `BoomBoom.apk` from the
[releases page](https://github.com/tohin003/BoomBoom/releases) and install it by following
[Android/INSTALL.md](Android/INSTALL.md)**. `Android/AGENTS.md` describes its parts and how to build it.

## Building and testing

Needs Xcode 27. XcodeGen (`/opt/homebrew/bin/xcodegen`) is needed only when `project.yml` changes (the generated
`BoomBoom.xcodeproj` is kept in the repository), and ffmpeg only for regenerating the test tones. Signing values
(your team and an app identifier of your own) go in `Config/Local.xcconfig`, which `install.sh` writes.
`BOOM_OWNER_DEFAULTS = YES` there gives a new install the defaults the app's owner chose for themselves: My Top 100 kept
on the device from the start, on the iPhone over mobile data too, and without songs that look Bengali. Without it nothing
downloads by itself, and every song counts. An install from before version 1.1 keeps what it has. My Top 100 belongs to the
Google account: for everybody it is the same list on up to six devices, through a private playlist the app makes in that
account, until "Same list on all my devices" is turned off.

```sh
# The engine: demuxers, decoding, pipeline, equaliser, player logic (on the Mac, no simulator)
swift test --package-path Packages/BoomEngine

# The same, plus two tests against the real service: a whole-song capture at full quality, and the complete
# player (play, pause, jump, hand-over to the next song) rendered silently through the whole engine
BOOM_LIVE=1 swift test --package-path Packages/BoomEngine --filter LiveCaptureTests

# The data client: recorded answers, request shapes; with BOOM_LIVE=1 also every public endpoint for real
swift test --package-path Packages/BoomCore
BOOM_LIVE=1 swift test --package-path Packages/BoomCore

# The screens' self-checks (search timing, library, the player's tabs, the Mac window's sidebar), on the Mac
swift test --package-path Packages/BoomFeatures

# The app, for a simulator
xcodegen generate
xcodebuild -project BoomBoom.xcodeproj -scheme BoomBoom -destination 'platform=iOS Simulator,name=iPhone 17' build
```

On a Mac with 8 GB of memory run one simulator at a time and keep parallel builds few.

Launch arguments for checking the engine without touching the screen: `-BoomPlay <videoId>` plays a song at launch,
`-BoomTrace 1` prints a line a second, `-BoomSilent 1` runs the whole audio chain without sound, `-BoomShow
player|equalizer|signin` opens that screen after a few seconds. `-BoomSoundTest 1` (with `-BoomPlay`) plays the same
stretch of a song under a dozen sound settings and prints how loud each comes out; `-BoomEval64 <base64 JavaScript>`
asks the hidden tab a question (`window.__boom.report()` says what its player is doing); `-BoomDump 1` keeps the first
megabyte of the newest captured stream as `boom-dump.bin` in Documents. `-BoomSteps <step>@<seconds>,...` uses the app
without a finger, `-BoomMotionTest <step>@<seconds>,...` says how much work each picture of a movement is, and
`-BoomPrintTo <file>` keeps what is printed (`App/Sources/PhoneDiagnostics.swift` lists the steps). The app also keeps a
short engine log in its Documents folder (`boom-trace.log`; Settings › Share diagnostic log): times, video ids, formats
and states only.

## Installing on the iPhone and keeping it signed

A free Apple ID signs an app for 7 days.

```sh
# First install, and any time you want what is in the working tree on the phone (iPhone connected and unlocked)
scripts/renew.sh --from-tree

# The menu-bar item that shows the days left and renews by itself
swift build --package-path Renewer -c release --product BoomBoomRenewer
Renewer/install.sh
```

`renew.sh --from-tree` copies the working tree to a snapshot in `~/Library/Application Support/BoomBoomRenewer/` and
builds and installs from there; the menu-bar item later rebuilds that same snapshot, so half-finished edits never
reach the phone. See `Renewer/README.md`.

The Mac app's menu bar panel does the same under **iPhone app**: when the build expires, Renew now, and Renew
automatically, which is off until you turn it on there and works while BoomBoom is open. It is there only in the app
`Mac/install.sh` installed, which remembers the repository's folder: run it again after moving the folder. One of the
two renews at a time; while the menu-bar item runs, the panel says so and leaves it the work.

## The Mac app

The same packages in a native Mac window (target `BoomBoomMac`, folder `Mac/`, macOS 26), laid out like the Music
app: a sidebar with search and the library, one stack of pages, a player bar floating over their foot, a side panel
for Up Next, Lyrics and Related, a full-window Now Playing, a Controls menu (Space, ⌘→, ⌘←, ⌘↑, ⌘↓, ⌥⌘E), the
equaliser in a window of its own, and Settings (⌘,). Closing the window leaves the music playing; the Dock icon
brings it back, and the Dock icon's menu has the song with Play/Pause, Next and Previous. A soft light along the top of
the screen, from corner to corner, follows the song's beats, voice and loudness in the cover's colours, also on a Mac
without a notch. On a MacBook with one, a click on the notch drops a small player out of it (`Packages/BoomMac`,
settings under Notch in Settings). A player sits in the menu bar too.

It is signed ad hoc, so it never expires and needs no Apple ID, and it is not sandboxed.
It keeps its data in `~/Library/Application Support/BoomBoom/` and `BoomDownloads/` there, its song cache in
`~/Library/Caches/BoomTracks/` (the app from `Mac/package.sh`: the same names with " App" added), and its settings under the app
identifier from `Config/Local.xcconfig` with `.mac` added.

```sh
# Build and install into /Applications (a copy running from there is asked to quit first)
Mac/install.sh

# The app for other people: build/release/BoomBoom.dmg, with the identifier io.github.boomboom.app.mac whatever
# Config/Local.xcconfig says, and without the iPhone renewal. Prints version, build, size and SHA-256
Mac/package.sh

# Build only, to try something
xcodebuild -project BoomBoom.xcodeproj -scheme BoomBoomMac -destination 'platform=macOS' build
```

Launch arguments, given to the app's executable (`BoomBoom.app/Contents/MacOS/BoomBoom`): the iPhone's `-BoomPlay`,
`-BoomPlayList`, `-BoomTrace`, `-BoomSilent`, `-BoomStart` and `-BoomShow` (which on the Mac also takes `upnext`,
`lyrics`, `related`, `settings`, `about`, `newplaylist`, `editplaylist` and `save`, and `-BoomStart` also
`history`), and the Mac's own, which drive the app without
the pointer or the keyboard: `-BoomWindowSize <W>x<H>|max`, `-BoomResize <W>x<H>@<seconds>,...`, `-BoomWindowIDs 1`
(window numbers for `screencapture -l`), `-BoomHideAfter`, `-BoomReopenAfter`, `-BoomKeys`, `-BoomType`,
`-BoomMenus 1`, `-BoomControls <item>@<seconds>,...`, `-BoomNotch 1`, `-BoomIsland <open>@<close>`,
`-BoomNotchClick <notch|outside|escape|pause>@<seconds>,...`, `-BoomMenuBar <open>@<close>`, `-BoomDockMenu`,
`-BoomOpenPage`, `-BoomClose <window|nowplaying>@<seconds>`, `-BoomStalls 1` (how slowly the main thread answers,
each second), `-BoomVideoAssumeVisible 1` (a covered window counts as seen), `-BoomHandsOff 1` (clicks go through
the app's windows), `-BoomVideoCounterpart <songId>=<videoId>[@<songStart>:<videoStart>:<length>,...]` (a made-up
linked video), `-BoomVideoSteps <step>@<seconds>,...` (a scripted run of full Now Playing's video), and for pictures
from inside the app (windows on another Space, sheets)
`-BoomDraw <folder>@<seconds>,...`, `-BoomScroll <fraction>@<seconds>,...` and `-BoomPreviewHistory <seconds>`.
`-BoomSteps <step>@<seconds>,...` opens pages, panels and songs; `-BoomScrollTest` and `-BoomMotionTest
<movement>@<seconds>,...` say how evenly scrolling and the window's movements go, picture by picture.
`Mac/Sources/MacDiagnostics.swift` says what each does. Test launches never use the real app's
identifier or data: `AGENTS.md` says how.

## Things to know

- This app depends on how YouTube Music's web player behaves. It leans on web standards (Media Source Extensions,
  fetch) and one long-lived player call rather than on the page's internals, but a change on YouTube's side can
  still break playback until the script is adjusted.
- Using YouTube this way (ad-free, in the background, captured audio) is against YouTube's terms of service. It is
  built for one person's own listening, on their own device and account.
- No YouTube or YouTube Music names, logos or artwork are used in the app itself.
- The ad rules (`BoomPlayer/Resources/ad-rules.json`) must never match the media requests themselves
  (`googlevideo.com/videoplayback`). A rule that blocked requests marked `ctier=A`, taken for an ad marker, blocked
  every stream of a Premium account: the songs stayed on "loading". Ads are removed from the player's answers by the
  script; the rules only refuse ad and tracking hosts.
- A signed-in page brings back the last song of its own session a few seconds after it loads, which takes the
  player away from a song asked for in that moment. The capture broker sees the page turn and asks again at once.
