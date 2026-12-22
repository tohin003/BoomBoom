// swift-tools-version: 6.2
// BoomBoom Renewer: a Mac menu-bar item that shows how long the iPhone app's free 7-day signing has left and renews
// it through ../scripts/renew.sh. Its own package. The Mac app uses its library (RenewerKit) for the same thing in its
// menu bar panel; the iPhone app and Tools/ never see it.
//   swift build --package-path Renewer -c release --product BoomBoomRenewer
//   swift test --package-path Renewer
// Then Renewer/install.sh puts it in place. See Renewer/README.md.
import PackageDescription

let package = Package(
    name: "BoomBoomRenewer",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "BoomBoomRenewer", targets: ["BoomBoomRenewer"]),
        // What BoomBoom's own menu bar panel (Packages/BoomMac, Mac/) renews with.
        .library(name: "RenewerKit", targets: ["RenewerKit", "RenewerCore"]),
    ],
    targets: [
        // Everything that decides or parses, as plain values: days left, the decision to renew, devicectl's device
        // list, renew.sh's output and exit codes, the state file, profiles' dates, the log's redaction. No UI.
        .target(name: "RenewerCore"),
        // The renewer at work, for whichever app shows it: scheduling, subprocesses, notifications, files, the lock.
        .target(name: "RenewerKit", dependencies: ["RenewerCore"]),
        // The menu-bar app (SwiftUI MenuBarExtra, LSUIElement).
        .executableTarget(name: "BoomBoomRenewer", dependencies: ["RenewerCore", "RenewerKit"]),
        .testTarget(name: "RenewerCoreTests", dependencies: ["RenewerCore"]),
        .testTarget(name: "RenewerKitTests", dependencies: ["RenewerCore", "RenewerKit"]),
    ],
    swiftLanguageModes: [.v6]
)
