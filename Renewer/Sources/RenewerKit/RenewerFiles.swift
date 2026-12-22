import Foundation
import RenewerCore

/// The renewer's files and its lock, touched in order on a queue of their own: a build keeps the disk busy, and the
/// main thread, which draws the app's windows, never waits for it.
final class RenewerFiles: Sendable {
    struct Dates: Sendable {
        var state: InstallState?
        var xcodeProfile: ProfileSummary?
    }

    /// `record` is there whenever another app may have written it since: always, unless this one already had the lock.
    struct Standing: Sendable {
        var isHeldElsewhere: Bool
        var record: RenewerRecord?
    }

    private let configuration: AppConfiguration
    private let log: FileLog
    private let lock: InstanceLock
    private let queue = DispatchQueue(label: "io.github.tohin003.BoomBoomRenewer.files", qos: .utility)

    init(configuration: AppConfiguration, log: FileLog) {
        self.configuration = configuration
        self.log = log
        self.lock = InstanceLock(configuration.paths)
    }

    func dates() async -> Dates {
        await onQueue { [configuration] in
            let state = InstallState.load(from: configuration.paths.stateFile)
            let profile = state?.profileExpires == nil
                ? ProvisioningProfiles.newest(for: configuration.bundleId, in: configuration.paths.profileFolders)
                : nil
            return Dates(state: state, xcodeProfile: profile)
        }
    }

    /// Takes the lock when there is work for it, gives it back when there is none, and says where that leaves things.
    func settle(holding wanted: Bool) async -> Standing {
        await onQueue { [configuration, lock] in
            let hadIt = lock.isHeld
            var elsewhere = false
            if wanted {
                elsewhere = !lock.acquire()
            } else {
                lock.release()
                elsewhere = lock.isHeldElsewhere
            }
            return Standing(
                isHeldElsewhere: elsewhere,
                record: hadIt ? nil : RenewerRecord.load(from: configuration.paths.recordFile))
        }
    }

    func save(_ record: RenewerRecord) {
        queue.async { [configuration, log] in
            do {
                try OwnerOnlyFile.write(record.encoded(), to: configuration.paths.recordFile)
            } catch {
                log.write("Couldn't save renewer.json: \(error.localizedDescription)")
            }
        }
    }

    private func onQueue<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
