import Foundation

/// One button of the island.
public enum IslandCommand: String, Codable, Sendable, CaseIterable {
    case play, pause, previous, next, like, shuffle, repeatMode, equalizer, nextPreset
}

/// How the island's buttons reach the player. The app installs the handler at launch; in the widget extension's
/// own process there is none, and the buttons do nothing there.
@MainActor
public enum IslandHook {
    public static var handler: (@MainActor @Sendable (IslandCommand) async -> Void)?
}

#if os(iOS)
import AppIntents

extension IslandCommand: AppEnum {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Player control"
    public static let caseDisplayRepresentations: [IslandCommand: DisplayRepresentation] = [
        .play: "Play",
        .pause: "Pause",
        .previous: "Previous song",
        .next: "Next song",
        .like: "Like",
        .shuffle: "Shuffle",
        .repeatMode: "Repeat",
        .equalizer: "Equaliser",
        .nextPreset: "Next preset",
    ]
}

/// A tap on one of the island's buttons. As a Live Activity and audio intent it runs in the app's process, without
/// opening the app.
public struct IslandIntent: LiveActivityIntent, AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Player control"
    public static let isDiscoverable = false

    @Parameter(title: "Control")
    public var command: IslandCommand

    public init() {}

    public init(_ command: IslandCommand) {
        self.command = command
    }

    public func perform() async throws -> some IntentResult {
        if let handler = await IslandHook.handler { await handler(command) }
        return .result()
    }
}

/// Lets the app and the widget extension include this library's intent in their own App Intents metadata.
public struct BoomIslandIntents: AppIntentsPackage {}
#endif
