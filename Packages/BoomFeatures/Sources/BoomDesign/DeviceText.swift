/// The words the screens' text changes between the iPhone and the Mac, kept in one place: what the device is
/// called, how the listener presses things, and which networks downloads wait out. The iPhone's words are the ones
/// the screens always said.
///
/// On a Mac downloads are held, as on the phone, while the network is expensive or constrained: a personal hotspot,
/// or Low Data Mode.
public enum DeviceText {
    #if os(macOS)
    /// "on this Mac".
    public static let device = "Mac"
    /// "click a row"; `.capitalized` starts a sentence.
    public static let tap = "click"
    /// "Right-click a song to remove it": what shows a row's actions.
    public static let rowActionsGesture = "Right-click"
    /// The networks downloads wait for.
    public static let freeNetwork = "Wi-Fi or Ethernet"
    /// Where the device is while downloads wait: "The Mac is …".
    public static let onMeteredNetwork = "on a personal hotspot or in Low Data Mode"
    /// The setting that lets downloads go ahead there: "Download …".
    public static let overMeteredNetwork = "on hotspots and in Low Data Mode"
    /// That network, as a button says it: "Use …".
    public static let meteredNetwork = "this connection"
    #else
    public static let device = "phone"
    public static let tap = "tap"
    public static let rowActionsGesture = "Swipe"
    public static let freeNetwork = "Wi-Fi"
    public static let onMeteredNetwork = "on mobile data"
    public static let overMeteredNetwork = "over mobile data"
    public static let meteredNetwork = "mobile data"
    #endif

    /// A name the app gives a button, a menu item, a window, sheet or alert title, or a heading, written once in the
    /// iPhone's sentence case: the Mac shows it in title case ("Show all" → "Show All", "Sign in with Google" →
    /// "Sign In with Google"), the iPhone as written. Only for the app's own words: a title from the service, or a
    /// string with one inside, stays as it is. Switch labels, descriptions and sentences stay in sentence case.
    public static func title(_ sentence: String) -> String {
        #if os(macOS)
        titleCased(sentence)
        #else
        sentence
        #endif
    }

    /// Apple's title case: every word capitalized except articles, short conjunctions and short prepositions in the
    /// middle, unless such a word belongs to the verb before it ("Sign In", "Turn Off"). A word that already has a
    /// capital or a digit is kept.
    private static func titleCased(_ text: String) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        return words.enumerated().map { index, word in
            guard let first = word.first, first.isLowercase, !word.contains(where: \.isNumber) else { return word }
            let isEnd = index == 0 || index == words.count - 1 || words[index - 1].hasSuffix(":")
            let lower = word.lowercased()
            let particle = index > 0 && particles.contains(lower) && phrasalVerbs.contains(words[index - 1].lowercased())
            guard isEnd || particle || !smallWords.contains(lower) else { return word }
            return first.uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    private static let smallWords: Set<String> = [
        "a", "an", "the", "and", "but", "or", "nor", "as", "at", "by", "for", "from", "in", "into", "of", "off", "on",
        "onto", "over", "per", "to", "up", "via", "with",
    ]
    private static let particles: Set<String> = ["in", "out", "up", "off", "on", "down", "over"]
    private static let phrasalVerbs: Set<String> = ["sign", "log", "turn", "set", "clear", "pick", "look"]
}
