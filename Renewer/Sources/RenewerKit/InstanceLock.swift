import Foundation
import RenewerCore
import Synchronization

/// One renewer at a time: whoever renews holds an exclusive lock on renewer.lock (the system lets go when the process
/// ends, even after a crash). Two renewers would build in the same snapshot at once. BoomBoom Renewer holds it for
/// its whole life, so a second copy finds it held and quits; BoomBoom holds it only while it has something to renew.
public final class InstanceLock: Sendable {
    private let paths: RenewerPaths
    private let held = Mutex<Int32?>(nil)

    public init(_ paths: RenewerPaths) {
        self.paths = paths
    }

    /// True when this lock is held, now or already.
    public func acquire() -> Bool {
        held.withLock { held in
            if held != nil { return true }
            try? OwnerOnlyFile.makeFolder(paths.supportFolder)
            // Closed in the tools it starts: one that outlives this app would keep the lock.
            let descriptor = open(paths.lockFile.path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { return true }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                close(descriptor)
                return false
            }
            held = descriptor
            return true
        }
    }

    public func release() {
        held.withLock { held in
            if let descriptor = held { close(descriptor) }
            held = nil
        }
    }

    public var isHeld: Bool { held.withLock { $0 != nil } }

    /// Whether another holder has it, found out without keeping it or making the file.
    public var isHeldElsewhere: Bool {
        held.withLock { held in
            if held != nil { return false }
            let descriptor = open(paths.lockFile.path(percentEncoded: false), O_RDWR | O_CLOEXEC)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            return flock(descriptor, LOCK_EX | LOCK_NB) != 0
        }
    }
}
