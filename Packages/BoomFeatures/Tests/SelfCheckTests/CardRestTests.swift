#if os(macOS)
@testable import BoomDesign
import Testing

/// Where a shelf rests when two fingers let go of it (`CardRest`): on a card ahead, never back under the hand.
struct CardRestTests {
    @Test func aGlideSettlesOnTheCardNearItsEnd() {
        #expect(CardRest.place(hand: 100, glide: 430, card: 400) == 400)
        #expect(CardRest.place(hand: 100, glide: 370, card: 400) == 400)
        #expect(CardRest.place(hand: 900, glide: 620, card: 600) == 600)
    }

    @Test func aShelfLetGoStaysWhereTheHandLeftIt() {
        #expect(CardRest.place(hand: 290, glide: 290, card: 200) == 290)
        #expect(CardRest.place(hand: 290, glide: 290, card: 400) == 290)
    }

    @Test func aShortGlideNeverTurnsBack() {
        // The nearest card lies behind the hand: the glide ends by itself.
        #expect(CardRest.place(hand: 230, glide: 250, card: 200) == 250)
        #expect(CardRest.place(hand: 370, glide: 350, card: 400) == 350)
    }
}
#endif
