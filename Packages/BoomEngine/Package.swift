// swift-tools-version: 6.2
// BoomEngine: everything between YouTube's player and the listener's ears. Owned by the lead.
//   CBoomAudio  the real-time side in portable C: a lock-free ring buffer, the render routine, and the equaliser,
//               amplifier, limiter, meters and spectrum (BoomDSP)
//   BoomAudio   demuxers (fragmented MP4, WebM), decoding, the AVAudioEngine graph
//   BoomPlayer  what the screens talk to: queue and playback state, equaliser settings, the sign-in session
//   BoomIsland  the Live Activity's value and buttons: light enough for the widget extension, which links only this
import PackageDescription

let package = Package(
    name: "BoomEngine",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "BoomAudio", targets: ["BoomAudio"]),
        .library(name: "BoomPlayer", targets: ["BoomPlayer"]),
        .library(name: "BoomIsland", targets: ["BoomIsland"]),
    ],
    dependencies: [
        .package(path: "../BoomCore"),
    ],
    targets: [
        .target(name: "CBoomAudio"),
        .target(name: "BoomAudio", dependencies: ["CBoomAudio"]),
        .target(name: "BoomIsland"),
        .target(
            name: "BoomPlayer",
            dependencies: [
                "BoomAudio",
                "BoomIsland",
                .product(name: "BoomModels", package: "BoomCore"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "BoomAudioTests",
            dependencies: ["BoomAudio", "CBoomAudio"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "BoomPlayerTests",
            dependencies: ["BoomPlayer", "BoomIsland", "BoomAudio", .product(name: "BoomModels", package: "BoomCore")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
