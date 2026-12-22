// swift-tools-version: 6.2
// BoomMac: the Mac-only pieces the Mac app switches on.
//   FeatureNotch  the light around the MacBook's notch, the island that drops out of it, the menu bar player and
//                 their settings rows
//   NotchDemo     a silent stand-in app that runs the notch on a synthetic beat and generated covers:
//                 swift run --package-path Packages/BoomMac NotchDemo --backdrop --log
// The panel's iPhone app section is drawn from RenewerKit, the renewer that Renewer/'s own app runs too.
// Only the BoomDesign product of BoomFeatures is used: its other targets are iPhone screens.
import PackageDescription

let package = Package(
    name: "BoomMac",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "FeatureNotch", targets: ["FeatureNotch"]),
        .executable(name: "NotchDemo", targets: ["NotchDemo"]),
    ],
    dependencies: [
        .package(path: "../BoomCore"),
        .package(path: "../BoomEngine"),
        .package(path: "../BoomFeatures"),
        .package(path: "../../Renewer"),
    ],
    targets: [
        .target(
            name: "FeatureNotch",
            dependencies: [
                .product(name: "BoomModels", package: "BoomCore"),
                .product(name: "BoomPlayer", package: "BoomEngine"),
                .product(name: "BoomDesign", package: "BoomFeatures"),
                .product(name: "RenewerKit", package: "Renewer"),
            ]
        ),
        .executableTarget(
            name: "NotchDemo",
            dependencies: [
                "FeatureNotch",
                .product(name: "BoomModels", package: "BoomCore"),
                .product(name: "BoomPlayer", package: "BoomEngine"),
                .product(name: "BoomDesign", package: "BoomFeatures"),
            ]
        ),
        .testTarget(
            name: "FeatureNotchTests",
            dependencies: [
                "FeatureNotch",
                .product(name: "BoomDesign", package: "BoomFeatures"),
                .product(name: "RenewerKit", package: "Renewer"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
