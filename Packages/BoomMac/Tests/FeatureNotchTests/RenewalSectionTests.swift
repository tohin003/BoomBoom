import AppKit
import Foundation
import RenewerCore
import RenewerKit
import SwiftUI
import Testing
@testable import FeatureNotch

/// The panel's iPhone app section on a throwaway folder, with a renew.sh that says its steps when the test lets it.
@MainActor
struct RenewalSectionTests {
    private func height(_ renewer: RenewerModel) -> CGFloat {
        NSHostingView(rootView: RenewalSection(renewer: renewer).labelStyle(MenuRowLabelStyle()).frame(width: 272))
            .fittingSize.height
    }

    @Test func nothingJumpsFromStepToStep() async throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appending(path: "renewal-section-\(UUID().uuidString)", directoryHint: .isDirectory)
        let suite = "renewal-section-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? files.removeItem(at: base)
            defaults.removePersistentDomain(forName: suite)
        }
        let support = base.appending(path: "support", directoryHint: .isDirectory)
        try files.createDirectory(at: base.appending(path: "scripts"), withIntermediateDirectories: true)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        let scripts = [
            "xcrun": #"""
                until [ -e "${0%/*}/found" ]; do sleep 0.05; done
                echo '{"result":{"devices":[{"identifier":"MADE-UP","hardwareProperties":{"platform":"iOS","deviceType":"iPhone"},"connectionProperties":{"pairingState":"paired","transportType":"wired"}}]}}'
                """#,
            "scripts/renew.sh": """
                echo "renew.sh: building for iOS"
                until [ -e built ]; do sleep 0.05; done
                echo "renew.sh: installing on MADE-UP..."
                until [ -e installed ]; do sleep 0.05; done
                """,
        ]
        for (path, body) in scripts {
            let url = base.appending(path: path)
            try "#!/bin/bash\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }
        try Data(#"{"snapshot":"0123456789ab","profileExpires":"2026-01-01T00:00:00Z"}"#.utf8)
            .write(to: support.appending(path: "state.json"))
        var configuration = AppConfiguration(
            repository: base,
            paths: RenewerPaths(supportFolder: support, logFile: base.appending(path: "log"), profileFolders: []))
        configuration.xcrun = base.appending(path: "xcrun")
        configuration.postsNotices = false

        let renewer = RenewerModel(configuration: configuration, host: .boomBoom(defaults))
        await renewer.refresh()
        renewer.renewNow()
        var heights: [CGFloat] = []
        for (step, next) in [(RenewalStep.findingPhone, "found"), (.building, "built"), (.installing, "installed")] {
            for _ in 0..<200 where renewer.panelWords.state != Copy.renewing(step) {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(renewer.panelWords.state == Copy.renewing(step))
            heights.append(height(renewer))
            try Data().write(to: base.appending(path: next))
        }
        #expect(Set(heights).count == 1, "\(heights)")
        for _ in 0..<200 where renewer.isRenewing { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!renewer.isRenewing)
    }
}
