import AppKit
import Foundation
import RenewerCore
import RenewerKit

/// `BoomBoomRenewer` starts the menu-bar item (the LaunchAgent runs it at login).
/// `BoomBoomRenewer --check` prints what it sees and would do, and exits.
/// `--repo PATH` names BoomBoom's repository (otherwise the app's Info.plist does; install.sh writes it).
@main
@MainActor
enum Entry {
    /// Held until the process ends: a second copy finds it held and quits.
    private static var lock: InstanceLock?

    static func main() {
        let arguments = CommandLine.arguments
        let configuration = AppConfiguration.resolve(
            arguments: arguments, environment: ProcessInfo.processInfo.environment, bundle: .main)
        if arguments.contains("--check") {
            Task {
                let status = await CheckCommand.run(configuration)
                exit(status)
            }
            dispatchMain()
        }
        let lock = InstanceLock(configuration.paths)
        self.lock = lock
        guard lock.acquire() else {
            FileLog(url: configuration.paths.logFile).writeNow("Another copy is already running, so this one quit.")
            exit(0)
        }
        RenewerApp.main()
    }
}
