@testable import BoomDesign
import BoomModels
import CoreGraphics
@testable import FeatureBrowse
import Testing

/// The words and colours the parts of a page work out for themselves.
struct PagePartsTests {
    private let artist = ArtistRef(name: "Juniper Vale", id: "UC1")

    @Test func aLineNamesTheKindOnlyWhereKindsAreMixed() {
        let song = MusicItem.song(Song(videoId: "a", title: "A", artists: [artist]))
        let video = MusicItem.song(Song(videoId: "b", title: "B", artists: [artist], kind: .video))
        #expect(MusicItem.areOneKind([song, song]))
        #expect(!MusicItem.areOneKind([song, video]))
        let album = MusicItem.album(AlbumItem(id: "M1", title: "A", typeText: "Album"))
        let single = MusicItem.album(AlbumItem(id: "M2", title: "B", typeText: "Single"))
        #expect(MusicItem.areOneKind([album, single]))
        #expect(song.secondLine(showsKind: true) == "Song • Juniper Vale")
        #expect(song.secondLine(showsKind: false) == "Juniper Vale")
        // Nothing else is known: the kind is better than an empty line.
        #expect(MusicItem.playlist(PlaylistItem(id: "PL1", title: "P")).secondLine(showsKind: false) == "Playlist")
        #expect(MusicItem.artist(ArtistItem(id: "UC1", name: "J")).secondLine(showsKind: false).isEmpty)
    }

    @Test func straplinesLoseTheirCapitals() {
        #expect(sentenceCased("START RADIO FROM A SONG") == "Start radio from a song")
        #expect(sentenceCased("Similar to Juniper Vale") == "Similar to Juniper Vale")
        #expect(sentenceCased("") == "")
    }

    @Test func whiteTextReadsOnEveryMood() {
        for hex: UInt32 in [0xFFFFFF, 0xFFD60A, 0x00FF00, 0x9FE8FF, 0xFF4E45, 0x123456, 0x000000] {
            #expect(MoodTint(hex: hex).whiteContrast >= 4.5)
        }
    }

    #if os(macOS)
    @Test func aMacShelfHoldsWholeCardsAcross() {
        for room in stride(from: CGFloat(400), through: 2400, by: 37) {
            let (card, gap) = CarouselLayout.cards(in: room, spacing: 12, ideal: 150)
            let count = ((room + gap) / (card + gap)).rounded()
            // The cards and their gaps fill the room to its end: no card shows in part.
            #expect(abs(room - (count * (card + gap) - gap)) < 0.01)
            #expect(gap >= 12)
            #expect(card >= 150 || count <= 2)

            let tall = TallCardLayout.cardWidth(in: room + BoomMetrics.margin * 2)
            let tallGap = TallCardLayout.gap(in: room + BoomMetrics.margin * 2, card: tall)
            let tallCount = CGFloat(TallCardLayout.count(in: room + BoomMetrics.margin * 2))
            #expect(abs(room - (tallCount * (tall + tallGap) - tallGap)) < 0.01)
        }
    }
    #endif
}
