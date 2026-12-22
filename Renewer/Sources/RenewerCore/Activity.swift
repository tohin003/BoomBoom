import Foundation

/// How far a renewal has come, read from renew.sh's own lines.
public enum RenewalStep: Equatable, Sendable {
    case findingPhone
    case preparing
    case building
    case installing
}

/// What this app's renewer is doing: one value, moved only by `after`.
public enum RenewerActivity: Equatable, Sendable {
    case idle
    /// Another app holds the renewer's lock (BoomBoom Renewer beside BoomBoom), so this one keeps its hands off.
    case elsewhere
    case renewing(RenewalStep)

    public enum Event: Equatable, Sendable {
        case started
        case reached(RenewalStep)
        case ended
        case lockHeldElsewhere
        case lockFree
    }

    public var isRenewing: Bool {
        if case .renewing = self { return true }
        return false
    }

    /// The allowed moves; any other event leaves things as they are. A renewal starts only from `.idle`, and finds out
    /// that another app got the lock first only before its script runs: from then on this app holds it.
    public func after(_ event: Event) -> RenewerActivity {
        switch (self, event) {
        case (.idle, .started): return .renewing(.findingPhone)
        case (.renewing, .reached(let step)): return .renewing(step)
        case (.renewing, .ended): return .idle
        case (.idle, .lockHeldElsewhere), (.renewing(.findingPhone), .lockHeldElsewhere): return .elsewhere
        case (.elsewhere, .lockFree): return .idle
        default: return self
        }
    }
}
