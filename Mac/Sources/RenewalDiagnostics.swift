import Foundation
import RenewerCore
import RenewerKit

/// For checking the menu bar panel's iPhone app section without an iPhone, a build or the owner's files:
///   -BoomRenewal <setting>=<value>,...  shows the section on a made-up renewer, in a new temporary folder with a renew.sh and
///                                    an iPhone of its own, both written here, so the real script cannot be reached:
///                                      expires=<hours>  how long the installed build has left (negative: since when it
///                                                       has expired); left out, nothing was ever installed
///                                      ends=<how>       ok, or unreachable (no iPhone), signing (Xcode not signed in)
///                                      takes=<seconds>  how long a renewal takes, 20 by default
///                                      press=<seconds>  presses Renew now at that moment
///                                      other=1          the other renewer app is running
///   -BoomRenewAutomatically YES|NO   is the panel's own switch, for this launch
enum RenewalDiagnostics {
    static let scripted: RenewerModel? = UserDefaults.standard.string(forKey: "BoomRenewal").flatMap { model($0) }
    /// The other app's lock, for `other=1`.
    private static var otherLock: InstanceLock?

    private static func model(_ spec: String) -> RenewerModel? {
        var settings: [String: String] = [:]
        for part in spec.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { settings[pair[0]] = pair[1] }
        }
        let folder = URL.temporaryDirectory.appending(path: "boom-renewal-\(UUID().uuidString)", directoryHint: .isDirectory)
        let paths = RenewerPaths(
            supportFolder: folder.appending(path: "support", directoryHint: .isDirectory),
            logFile: folder.appending(path: "renewer.log"), profileFolders: [])
        var configuration = AppConfiguration(repository: folder, paths: paths)
        configuration.xcrun = folder.appending(path: "xcrun")
        configuration.postsNotices = false
        let ends = settings["ends"] ?? "ok"
        do {
            try write(ends == "unreachable" ? noIPhone : oneIPhone, to: configuration.xcrun)
            try write(
                renewScript(takes: Double(settings["takes"] ?? "") ?? 20, signs: ends != "signing"),
                to: folder.appending(path: "scripts/renew.sh"))
            if let hours = Double(settings["expires"] ?? "") {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let state = InstallState(snapshot: "0123456789ab", profileExpires: Date().addingTimeInterval(hours * 3_600))
                try OwnerOnlyFile.write(encoder.encode(state), to: paths.stateFile)
            }
        } catch {
            print("BOOM renewal: \(error.localizedDescription)")
            return nil
        }
        if settings["other"] == "1" {
            let lock = InstanceLock(paths)
            print("BOOM renewal: the other app has the lock: \(lock.acquire())")
            otherLock = lock
        }
        let model = RenewerModel(configuration: configuration, host: .boomBoom(.standard))
        if let press = Double(settings["press"] ?? "") {
            Task {
                try? await Task.sleep(for: .seconds(press))
                print("BOOM renewal: Renew now, possible=\(model.canRenewNow)")
                model.renewNow()
            }
        }
        Task {
            var last: PanelWords?
            while true {
                let words = model.panelWords
                if words != last { print("BOOM renewal: \(words.state) | \(words.note ?? "-")") }
                last = words
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        return model
    }

    private static func write(_ script: String, to url: URL) throws {
        try OwnerOnlyFile.write(Data("#!/bin/bash\n\(script)\n".utf8), to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path(percentEncoded: false))
    }

    private static let noIPhone = #"echo '{"result":{"devices":[]}}'"#
    private static let oneIPhone = #"""
        echo '{"result":{"devices":[{"identifier":"MADE-UP","hardwareProperties":{"platform":"iOS","deviceType":"iPhone"},"connectionProperties":{"pairingState":"paired","transportType":"localNetwork"}}]}}'
        """#

    /// Says what the real one says and records what it records, and in between only sleeps.
    private static func renewScript(takes: Double, signs: Bool) -> String {
        """
        say() { echo "renew.sh: $*"; }
        say "renewing snapshot 0123456789ab."
        sleep \(takes * 0.1)
        say "building for iOS (this renews the signing profile)..."
        sleep \(takes * 0.6)
        \(signs ? "" : #"say "Xcode could not sign the app."; exit 74"#)
        say "built."
        say "installing on MADE-UP..."
        sleep \(takes * 0.3)
        now=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
        end=$(date -u -v+7d '+%Y-%m-%dT%H:%M:%SZ')
        echo "{\\"snapshot\\":\\"0123456789ab\\",\\"installedAt\\":\\"$now\\",\\"profileExpires\\":\\"$end\\"}" > "$BOOMBOOM_RENEWER_DIR/state.json"
        say "installed. This build expires $(date -v+7d '+%a %d %b %Y, %H:%M') (in 7.0 days). Run scripts/renew.sh again before then."
        """
    }
}
