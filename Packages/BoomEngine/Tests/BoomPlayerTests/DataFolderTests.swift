import BoomPlayer
import Testing

@Suite struct DataFolderTests {
    @Test func theDownloadedMacAppHasFoldersOfItsOwn() {
        #expect(["BoomBoom", "BoomDownloads", "BoomTracks"].map { dataFolderName($0, for: "io.github.boomboom.app.mac") }
            == ["BoomBoom App", "BoomDownloads App", "BoomTracks App"])
    }

    @Test(arguments: [
        "io.github.tohin003.BoomBoom.mac", "io.github.tohin003.BoomBoom", "io.github.boomboom.app",
        "io.github.boomboom.tabcde12345.mac", "io.github.boomboom.app.mac.other", nil,
    ])
    func everyOtherCopyKeepsTheFoldersItHas(identifier: String?) {
        #expect(dataFolderName("BoomDownloads", for: identifier) == "BoomDownloads")
    }
}
