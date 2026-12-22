import Foundation
import Testing
@testable import RenewerCore
@testable import RenewerKit

/// The renewer as BoomBoom's panel runs it, on a throwaway folder: a made-up repository whose renew.sh only notes that
/// it ran, and an xcrun that lists one made-up iPhone. Nothing here can reach a real one.
@MainActor
struct RenewerModelTests {
    final class Sandbox {
        let base: URL
        let configuration: AppConfiguration
        let defaults: UserDefaults
        private let suite = "renewer-tests-\(UUID().uuidString)"

        init(expiresIn days: Double = -2) throws {
            let files = FileManager.default
            base = files.temporaryDirectory.appending(path: "renewer-model-\(UUID().uuidString)", directoryHint: .isDirectory)
            let support = base.appending(path: "support", directoryHint: .isDirectory)
            try files.createDirectory(at: base.appending(path: "scripts"), withIntermediateDirectories: true)
            try files.createDirectory(at: support, withIntermediateDirectories: true)
            var configuration = AppConfiguration(
                repository: base,
                paths: RenewerPaths(supportFolder: support, logFile: base.appending(path: "log"), profileFolders: []))
            configuration.xcrun = base.appending(path: "xcrun")
            configuration.postsNotices = false
            self.configuration = configuration
            defaults = try #require(UserDefaults(suiteName: suite))
            try script("xcrun", """
                echo '{"result":{"devices":[{"identifier":"AAAA-1111","hardwareProperties":{"platform":"iOS",\
                "deviceType":"iPhone"},"connectionProperties":{"pairingState":"paired","transportType":"wired"}}]}}'
                """)
            try script("scripts/renew.sh", """
                echo "$BOOMBOOM_RENEWER_DIR $*" >> runs
                echo "renew.sh: building for iOS (this renews the signing profile)..."
                while [ -e hold ]; do sleep 0.05; done
                echo "renew.sh: installed. This build expires Fri 06 Nov 2099, 02:07 (in 5.0 days)."
                """)
            let state = InstallState(
                snapshot: "563c2b9e0f1d", profileExpires: Date().addingTimeInterval(days * 86_400))
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(state).write(to: configuration.paths.stateFile)
        }

        deinit {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }

        func script(_ path: String, _ body: String) throws {
            let url = base.appending(path: path)
            try "#!/bin/bash\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }

        func saveRecord(_ record: RenewerRecord) throws {
            try record.encoded().write(to: configuration.paths.recordFile)
        }

        /// The runs of renew.sh so far.
        var runs: [String] {
            let text = try? String(contentsOf: base.appending(path: "runs"), encoding: .utf8)
            return (text ?? "").split(separator: "\n").map(String.init)
        }

        @MainActor func panel() -> RenewerModel {
            RenewerModel(configuration: configuration, host: .boomBoom(defaults))
        }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    // MARK: Automatic starts off here

    @Test func automaticIsOffWhateverTheOldRecordSaysUntilSwitchedOnHereThenRemembered() async throws {
        let box = try Sandbox()
        try box.saveRecord(RenewerRecord(autoRenew: true))
        let model = box.panel()
        await model.refresh()
        #expect(!model.autoRenew)
        await model.check()
        #expect(box.runs.isEmpty, "expired and reachable, but nobody switched it on")

        model.setAutoRenew(true)
        let next = box.panel()
        #expect(next.autoRenew)
        next.setAutoRenew(false)
        #expect(!box.panel().autoRenew)
        #expect(RenewerRecord.load(from: box.configuration.paths.recordFile).autoRenew, "the other app keeps its own")
    }

    @Test func onceOnItRenewsByItself() async throws {
        let box = try Sandbox()
        box.defaults.set(true, forKey: RenewerModel.switchKey)
        let model = box.panel()
        await model.check()
        #expect(box.runs.count == 1)
        #expect(RenewerRecord.load(from: box.configuration.paths.recordFile).lastAttempt?.automatic == true)
    }

    @Test func theOldAppStillFollowsItsRecord() async throws {
        let box = try Sandbox()
        try box.saveRecord(RenewerRecord(autoRenew: false))
        let model = RenewerModel(configuration: box.configuration, host: .ownApp)
        #expect(!model.autoRenew)
        model.setAutoRenew(true)
        #expect(box.defaults.object(forKey: RenewerModel.switchKey) == nil)
        #expect(await eventually { RenewerRecord.load(from: box.configuration.paths.recordFile).autoRenew })
    }

    // MARK: One renewer at a time

    @Test func nothingStartsWhileTheOtherAppHasTheLockAndItIsFoundFreeAgain() async throws {
        let box = try Sandbox()
        let other = InstanceLock(box.configuration.paths)
        let model = box.panel()
        await model.refresh()
        #expect(model.canRenewNow)

        #expect(other.acquire())
        // The panel hasn't noticed yet: the click finds out.
        model.renewNow()
        #expect(await eventually { model.activity == .elsewhere })
        #expect(!model.canRenewNow && !model.canSwitch)
        model.renewNow()
        model.setAutoRenew(true)
        await model.check()
        #expect(!model.autoRenew)
        #expect(box.runs.isEmpty)

        other.release()
        await model.refresh()
        #expect(model.canRenewNow && model.canSwitch)
    }

    @Test func theLockIsHeldWhileRenewingOrAutomaticAndGivenBackOtherwise() async throws {
        let box = try Sandbox()
        let other = InstanceLock(box.configuration.paths)
        let hold = box.base.appending(path: "hold")
        try Data().write(to: hold)
        let model = box.panel()
        await model.refresh()
        #expect(!other.isHeldElsewhere)
        model.renewNow()
        model.renewNow()
        #expect(await eventually { model.activity == .renewing(.building) })
        #expect(!other.acquire())
        try FileManager.default.removeItem(at: hold)
        #expect(await eventually { model.activity == .idle })
        #expect(await eventually { !other.isHeldElsewhere })
        #expect(box.runs == ["\(box.configuration.paths.supportFolderPath) --device AAAA-1111"], "one run, on its own files")
        #expect(model.record.lastAttempt?.succeeded == true)

        model.setAutoRenew(true)
        #expect(await eventually { other.isHeldElsewhere })
    }

    // MARK: Only where it was installed from a repository

    @Test func aCopyWithoutARepositoryHasNothingToRenewWith() {
        let everywhereElse = ["BOOMBOOM_REPO": "/somewhere", "BOOMBOOM_RENEWER_DIR": "/elsewhere"]
        #expect(AppConfiguration.installed(info: [:], environment: everywhereElse) == nil)
        #expect(AppConfiguration.installed(info: ["BoomBoomRepository": ""], environment: everywhereElse) == nil)
        #expect(AppConfiguration.installed(info: nil, environment: everywhereElse) == nil)
        let installed = AppConfiguration.installed(info: ["BoomBoomRepository": "/a b/repo"], environment: [:])
        #expect(installed?.renewScript.path(percentEncoded: false) == "/a b/repo/scripts/renew.sh")
    }

    /// The real script, found and started exactly as the panel starts it, but told only to print its steps.
    @Test func theRealScriptIsFoundAndPrintsItsSteps() async throws {
        let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path(percentEncoded: false)
        let box = try Sandbox()
        let configuration = try #require(AppConfiguration.installed(
            info: ["BoomBoomRepository": repository],
            environment: ["BOOMBOOM_RENEWER_DIR": box.configuration.paths.supportFolderPath]))
        let result = await Runner.run(configuration.renewal(["--device", "AAAA-1111", "--dry-run"]))
        #expect(result.status == 0)
        let lines = result.lines.scriptLines
        print(lines.joined(separator: "\n"))
        #expect(lines.contains { $0.contains("would rebuild the snapshot \(box.configuration.paths.supportFolderPath)/snapshot") })
        #expect(lines.contains { $0.contains("would install on the iPhone AAAA-1111") })
        #expect(!FileManager.default.fileExists(atPath: box.configuration.paths.snapshot.path(percentEncoded: false)))
    }
}
