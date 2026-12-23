import Foundation

/// Facts about this installed copy of the app.
public enum BuildInfo {
    /// "1.0".
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    /// "12".
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
    }

    /// Whether an app identifier is a test copy's (AGENTS.md rule 9). Not "app", a copy built without one's own
    /// Config/Local.xcconfig, and not the one install.sh makes from someone's team: "t" and its ten letters and digits.
    public static func isTestCopy(_ identifier: String) -> Bool {
        identifier.hasPrefix("io.github.boomboom.")
            && identifier.wholeMatch(of: /io\.github\.boomboom\.(app|t[0-9a-z]{10})(\.mac)?/) == nil
    }
}
