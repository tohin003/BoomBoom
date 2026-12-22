import Foundation

/// renew.sh's output as the renewer keeps it: renew.sh's own lines ("renew.sh: ..."), the lines that name an error,
/// and the last lines. xcodebuild prints thousands of lines; they are never kept whole.
public struct RenewOutput: Equatable, Sendable {
    public private(set) var scriptLines: [String] = []
    public private(set) var errorLines: [String] = []
    public private(set) var tail: [String] = []

    public static let errorLimit = 40
    public static let tailLimit = 60

    public init() {}

    public init(lines: [String]) {
        for line in lines { add(line) }
    }

    public mutating func add(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if line.hasPrefix(RenewScript.prefix) {
            scriptLines.append(line)
            return
        }
        if RenewOutput.namesError(line), errorLines.count < RenewOutput.errorLimit { errorLines.append(line) }
        tail.append(line)
        if tail.count > RenewOutput.tailLimit { tail.removeFirst(tail.count - RenewOutput.tailLimit) }
    }

    static func namesError(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("error") || lower.contains("failed")
    }

    /// Every kept line, renew.sh's first.
    public var everything: String { (scriptLines + errorLines + tail).joined(separator: "\n") }
}

/// What a run of renew.sh came to.
public enum RenewOutcome: Equatable, Sendable {
    /// Built, installed, and (when renew.sh printed it) the new end date.
    case renewed(expires: Date?)
    /// Another renewal was already running.
    case busy
    case noIPhone
    case noXcode
    /// No Xcode project: the saved copy of the sources is missing (nothing installed yet) or has no project.yml.
    case noProject
    /// The copy of the working tree for `--from-tree` couldn't be made.
    case snapshotFailed
    case signingFailed
    case buildFailed
    case installFailed(locked: Bool)
    case noAppOrDate
    case usage
    case timedOut
    case couldNotStart
    case failed(code: Int32)

    public var succeeded: Bool {
        if case .renewed = self { return true }
        return false
    }

    /// Whether a failed automatic renewal is worth one notification: not for another renewal running, which only
    /// means "later".
    public var worthANotice: Bool {
        switch self {
        case .renewed, .busy: return false
        default: return true
        }
    }
}

/// renew.sh's contract: its exit codes (see the script's header) and the words of its own lines. Every kind of
/// failure has its own code, so nothing has to be guessed from xcodebuild's output.
public enum RenewScript {
    public static let prefix = "renew.sh: "

    public static let done: Int32 = 0
    public static let missingAppOrDate: Int32 = 1
    public static let usage: Int32 = 64
    public static let noProject: Int32 = 66
    public static let noIPhone: Int32 = 69
    public static let noXcode: Int32 = 71
    public static let snapshotFailed: Int32 = 73
    public static let signingFailed: Int32 = 74
    public static let busy: Int32 = 75
    public static let buildFailed: Int32 = 76
    public static let installFailed: Int32 = 77
    public static let timeLimit: Int32 = 78

    public static func outcome(
        status: Int32, output: RenewOutput, timedOut: Bool = false, couldNotStart: Bool = false,
        timeZone: TimeZone = .current
    ) -> RenewOutcome {
        if couldNotStart { return .couldNotStart }
        if timedOut { return .timedOut }
        switch status {
        case done:
            let date = output.scriptLines.reversed().lazy.compactMap { expiry(in: $0, timeZone: timeZone) }.first
            return .renewed(expires: date)
        case missingAppOrDate: return .noAppOrDate
        case usage: return .usage
        case noProject: return .noProject
        case noIPhone: return .noIPhone
        case noXcode: return .noXcode
        case snapshotFailed: return .snapshotFailed
        case signingFailed: return .signingFailed
        case busy: return .busy
        case buildFailed: return .buildFailed
        case installFailed:
            let all = output.everything.lowercased()
            return .installFailed(locked: all.contains("locked") || all.contains("passcode"))
        case timeLimit: return .timedOut
        default: return .failed(code: status)
        }
    }

    /// The step a line of renew.sh's says it has come to, or nil for a line that says nothing about that.
    public static func step(in line: String) -> RenewalStep? {
        guard line.hasPrefix(prefix) else { return nil }
        let words = line.dropFirst(prefix.count)
        if words.hasPrefix("renewing snapshot") { return .preparing }
        if words.hasPrefix("building for iOS") { return .building }
        if words.hasPrefix("installing on") { return .installing }
        return nil
    }

    /// The end date in renew.sh's last line:
    /// "renew.sh: installed. This build expires Fri 06 Nov 2026, 02:07 (in 5.0 days). Run ...".
    /// The state file is the first source; this is the fallback when it couldn't be written.
    public static func expiry(in line: String, timeZone: TimeZone = .current) -> Date? {
        guard let marker = line.range(of: "This build expires ") else { return nil }
        let rest = line[marker.upperBound...]
        guard let open = rest.range(of: " (") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE dd MMM yyyy, HH:mm"
        return formatter.date(from: String(rest[..<open.lowerBound]))
    }
}
