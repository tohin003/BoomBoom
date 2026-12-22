import Foundation
import JavaScriptCore
import Testing
import WebKit
@testable import BoomPlayer

/// The real `boom-tap.js` in JavaScriptCore, on small stand-ins for what it finds in a browser. `serve` is what the
/// service answers next, `posted` what the script told the app, `asked` the songs the page's player was told to load.
@MainActor
private final class ScriptPage {
    private let context: JSContext

    init(_ source: String? = HiddenBrowser.tapSource, settings: String = "") throws {
        context = try #require(JSContext())
        context.evaluateScript(Self.browser)
        context.evaluateScript(source)
        #expect(context.exception == nil, "\(String(describing: context.exception))")
        #expect(context.evaluateScript("nativeStringify(posted.map((m) => m.t))")?.toString() == #"["hello"]"#, "the script found all it needs")
        if !settings.isEmpty { try run(settings) }
    }

    /// Runs the script text, waits out its promises, and gives back what it left in `out`.
    @discardableResult
    func run(_ script: String) throws -> String {
        context.exception = nil
        context.evaluateScript("var out = undefined;")
        context.evaluateScript(script)
        let failure = context.exception?.toString()
        #expect(failure == nil, "\(failure ?? "")")
        return try #require(context.evaluateScript("typeof out === 'string' ? out : String(nativeStringify(out))")?.toString())
    }

    /// A JavaScript literal of a text.
    static func literal(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self)
    }

    private static let browser = """
        var window = globalThis, nativeStringify = JSON.stringify;
        window.top = window; window.location = { href: 'https://music.youtube.com/' };
        var posted = [], asked = [], ticks = [], serve = '{}';
        window.webkit = { messageHandlers: { boom: { postMessage: (message) => posted.push(message) } } };
        window.addEventListener = () => {};
        window.setInterval = (work) => { ticks.push(work); return ticks.length; };
        window.clearInterval = (id) => { ticks[id - 1] = () => {}; };
        window.setTimeout = () => 0; window.clearTimeout = () => {};
        class DOMException extends Error {}
        class Response {
          constructor(body, init) { this.body = body; Object.assign(this, { status: 200 }, init); }
          clone() { return new Response(this.body); }
          async text() { return this.body; }
          async json() { return JSON.parse(this.body); }
        }
        window.fetch = async () => new Response(serve);
        class XMLHttpRequest { open() {} addEventListener() {} }
        class HTMLMediaElement { get muted() { return this.real === true; } set muted(value) { this.real = value; } play() {} }
        class Document { createElement() { return {}; } }
        class SourceBuffer { appendBuffer() {} abort() {} }
        class MediaSource {
          static isTypeSupported(type) { return !/ec-3|ac-3/.test(type); }
          addSourceBuffer() { return new SourceBuffer(); } endOfStream() {}
        }
        Object.assign(window, { MediaSource, SourceBuffer });
        var moviePlayer = { loadVideoById: (id) => asked.push(id), addEventListener() {} };
        var document = new Document();
        document.addEventListener = () => {};
        document.getElementById = (id) => (id === 'movie_player' ? moviePlayer : null);
        document.querySelector = () => null;
        """
}

@MainActor
@Suite struct PageScriptTests {
    // MARK: Ads

    private static let adKeys = ["adPlacements", "playerAds", "adSlots", "adBreakHeartbeatParams"]
    private static let ads = """
        "adPlacements":[{"adPlacementRenderer":{"config":1}}],"playerAds":[{"x":1}],"adSlots":[{"y":[{"adSlots":[1]}]}],"adBreakHeartbeatParams":"abc"
        """
    /// The player's answer for a song, with the ad instructions or without.
    private static func answer(ads: Bool) -> String {
        """
        {"playabilityStatus":{"status":"OK"},\(ads ? Self.ads + "," : "")"videoDetails":{"videoId":"lYBUbBu4W08","title":"Song \\"adSlots\\"","lengthSeconds":"214"},\
        "playbackTracking":{"videostatsPlaybackUrl":{"baseUrl":"https://s.youtube.com/api/stats/playback?x=1"}}}
        """
    }

    /// Every place an answer with ads may sit in: `%` stands for the answer.
    private static let places = [
        "%", "[%]", #"{"playerResponse":%}"#, #"[{"playerResponse":%},{"other":1}]"#,
        #"{"contents":{"playlist":{"items":[{"entry":{"playerResponse":%}},[[%]]]}}}"#,
        #"[{"response":{"a":[1,null,{"b":{"c":[%,"text",false]}}]}}]"#,
        #"{"watchNextResponse":{"x":1},"playerResponse":%,"onResponse":{"commands":[{"adSlots":[1]}]}}"#,
    ]

    private func text(_ place: String, ads: Bool) -> String {
        var text = place.replacingOccurrences(of: "%", with: Self.answer(ads: ads))
        if !ads { text = text.replacingOccurrences(of: #"{"adSlots":[1]}"#, with: "{}") }
        return text
    }

    /// The ways an answer reaches the page. Each leaves what the page then holds in `out`.
    private static let ways = [
        "JSON.parse": "out = nativeStringify(JSON.parse(serve));",
        "Response.json": "new Response(serve).json().then((value) => { out = nativeStringify(value); });",
        "the initial answer": "window.ytInitialPlayerResponse = Function('return ' + serve)(); out = nativeStringify(window.ytInitialPlayerResponse);",
        "the player request": "fetch('https://music.youtube.com/youtubei/v1/player?key=1').then((r) => r.text()).then((text) => { out = text; });",
        "get_watch": "fetch({ url: '/youtubei/v1/get_watch' }).then((r) => r.json()).then((value) => { out = nativeStringify(value); });",
        "an answer inside an answer": "out = nativeStringify(JSON.parse(JSON.parse(nativeStringify({ raw: serve })).raw));",
    ]

    @Test func noAdInstructionGetsThrough() throws {
        let page = try ScriptPage()
        for place in Self.places {
            let clean = text(place, ads: false)
            for (way, script) in Self.ways {
                let left = try page.run("serve = \(ScriptPage.literal(text(place, ads: true))); " + script)
                for key in Self.adKeys { #expect(!left.contains("\"\(key)\":"), "\(key) survives \(way) in \(place)") }
                // Nothing else is lost.
                #expect(try same(left, clean), "\(way) in \(place)")
            }
        }
    }

    @Test func aPlainAnswerComesThroughUnchanged() throws {
        for settings in ["", "__boom.setVideo('none'); __boom.setShelves(false);"] {
            let page = try ScriptPage(settings: settings)
            for place in Self.places {
                let plain = text(place, ads: false)
                for (way, script) in Self.ways {
                    #expect(try same(page.run("serve = \(ScriptPage.literal(plain)); " + script), plain), "\(way) in \(place)")
                }
            }
            #expect(try page.run("out = [JSON.parse('null'), JSON.parse('3'), JSON.parse('\"adSlots\"'), JSON.parse('[1]', (k, v) => v)]") == #"[null,3,"adSlots",[1]]"#)
        }
    }

    private func same(_ one: String, _ other: String) throws -> Bool {
        func value(_ text: String) throws -> NSObject? {
            try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) as? NSObject
        }
        return try value(one) == value(other)
    }

    // MARK: Formats

    private static let pictures = """
        {"itag":137,"mimeType":"video/mp4; codecs=\\"avc1.640028\\"","bitrate":2500000,"height":1080},\
        {"itag":135,"mimeType":"video/mp4; codecs=\\"avc1.4d401e\\"","bitrate":700000,"height":480},\
        {"itag":278,"mimeType":"video/webm; codecs=\\"vp9\\"","bitrate":60000,"height":144}
        """
    private static func audio(_ itag: Int, _ codec: String, _ bitrate: Int, _ quality: String, _ more: String = "") -> String {
        let type = codec == "opus" ? "webm" : "mp4"
        return #"{"itag":\#(itag),"mimeType":"audio/\#(type); codecs=\"\#(codec)\"","bitrate":\#(bitrate),"audioQuality":"AUDIO_QUALITY_\#(quality)"\#(more)}"#
    }
    private static let free = [
        audio(139, "mp4a.40.5", 49_000, "LOW"), audio(140, "mp4a.40.2", 130_000, "MEDIUM"), audio(249, "opus", 52_000, "LOW"),
        audio(250, "opus", 69_000, "LOW"), audio(251, "opus", 136_000, "MEDIUM"),
    ]
    private static let dubbed = [
        audio(140, "mp4a.40.2", 131_000, "MEDIUM", #","audioTrack":{"id":"en.10","audioIsDefault":false}"#),
        audio(251, "opus", 160_000, "MEDIUM", #","audioTrack":{"id":"en.10","audioIsDefault":false}"#),
        audio(251, "opus", 128_000, "MEDIUM", #","audioTrack":{"id":"es.4","audioIsDefault":true}"#),
    ]

    /// What the player is left with after its answer lists these formats: the itags, and what the app was told.
    private func kept(_ audio: [String], on page: ScriptPage) throws -> (itags: String, chosen: String) {
        let answer = """
            {"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"lYBUbBu4W08"},\
            "streamingData":{"formats":[{"itag":18}],"adaptiveFormats":[\(([Self.pictures] + audio).joined(separator: ","))]}}
            """
        let itags = try page.run("""
            serve = \(ScriptPage.literal(answer)); posted.length = 0;
            fetch('/youtubei/v1/player').then((r) => r.json()).then((a) => { out = a.streamingData.formats ? 'a plain file is left' : a.streamingData.adaptiveFormats.map((f) => f.itag + ':' + f.bitrate).join(' '); });
            """)
        return (itags, try page.run("var told = posted.filter((m) => m.t === 'player').pop(); out = told.chosen.itag + ':' + told.chosen.bitrate;"))
    }

    @Test func theBestAudioIsPicked() throws {
        let page = try ScriptPage(settings: "__boom.setVideo('none');")
        let lists: [(String, [String], String)] = [
            ("free", Self.free, "251:136000"),
            ("Premium", Self.free + [Self.audio(141, "mp4a.40.2", 256_000, "HIGH"), Self.audio(774, "opus", 270_000, "HIGH")], "774:270000"),
            ("Premium without Opus", Self.free + [Self.audio(141, "mp4a.40.2", 256_000, "HIGH")], "141:256000"),
            ("dubbed", Self.dubbed, "251:128000"),
            ("surround", Self.free + [Self.audio(380, "ac-3", 384_000, "HIGH", #","audioChannels":6"#), Self.audio(258, "mp4a.40.2", 388_000, "HIGH", #","audioChannels":6"#)], "251:136000"),
            ("stable volume", [Self.audio(251, "opus", 139_000, "MEDIUM", #","isDrc":true"#)] + Self.free, "251:136000"),
            ("only a low one", [Self.audio(139, "mp4a.40.5", 49_000, "LOW")], "139:49000"),
        ]
        for (name, list, best) in lists {
            let result = try kept(list, on: page)
            #expect(result.itags == best && result.chosen == best, "\(name): \(result)")
        }
    }

    @Test func aPictureComesAlongUnlessAudioAloneIsAsked() throws {
        // As Android has it: the smallest picture goes with the audio.
        #expect(try kept(Self.free, on: ScriptPage()).itags == "278:60000 251:136000")

        // The Mac's video mode asks for one.
        let page = try ScriptPage(settings: "__boom.setVideo('none');")
        try page.run("__boom.load('T1', 'lYBUbBu4W08', { audio: true, picture: 480 });")
        #expect(try kept(Self.free, on: page).itags == "135:700000 251:136000")
        try page.run("__boom.load('T2', 'lYBUbBu4W08');")
        #expect(try kept(Self.free, on: page).itags == "251:136000")

    }

    /// A player given audio alone may open nothing, and the song then waits: the tab's own script always asks for
    /// the smallest picture along.
    @Test func theTabsOwnScriptAlwaysOffersTheSmallestPicture() throws {
        let browser = HiddenBrowser(defaults: MemoryDefaults(), sweepsForgottenStores: false)
        func page() throws -> ScriptPage {
            let scripts = browser.webView.configuration.userContentController.userScripts
            #expect(scripts.count == 1)
            return try ScriptPage(scripts.first?.source)
        }
        let blank = try #require(URL(string: "about:blank"))

        let first = try page()
        for claim in ["__boom.load('T1', 'lYBUbBu4W08');", "__boom.load('T2', 'lYBUbBu4W08');", "__boom.adopt('T2', 'lYBUbBu4W08');"] {
            try first.run(claim)
            #expect(try kept(Self.free, on: first).itags == "278:60000 251:136000", "\(claim)")
        }
        browser.open(blank)
        #expect(try kept(Self.free, on: page()).itags == "278:60000 251:136000", "a page opened in the tab")
        browser.reload()
        #expect(try kept(Self.free, on: page()).itags == "278:60000 251:136000", "a fresh start")
    }

    // MARK: What nobody sees, and the player's arrival

    @Test func theShelvesAreLeftOutOnlyWhenAskedFor() throws {
        let start = """
            {"responseContext":{"x":1},"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"title":"Home","content":\
            {"sectionListRenderer":{"contents":[{"shelf":1},{"shelf":2}],"header":{"chips":1},"continuations":[{"next":1}],"trackingParams":"t"}}}},{"tabRenderer":{}}]}}}
            """
        let parse = "out = nativeStringify(JSON.parse(\(ScriptPage.literal(start))));"
        #expect(try same(ScriptPage().run(parse), start))
        let bare = try ScriptPage(settings: "__boom.setShelves(false);").run(parse)
        #expect(bare.contains(#""sectionListRenderer":{"contents":[],"trackingParams":"t"}"#), "\(bare)")
        #expect(bare.contains(#""responseContext":{"x":1}"#) && bare.contains(#""title":"Home""#))
    }

    @Test func thePlayerIsAnnouncedOnceAndNotLookedForAgain() throws {
        let page = try ScriptPage(settings: "var there = moviePlayer; moviePlayer = null;")
        #expect(try page.run("ticks.forEach((tick) => tick()); out = posted.filter((m) => m.t === 'ready').length + ' ' + __boom.load('T1', 'a')") == "0 no-player")
        #expect(try page.run("moviePlayer = there; for (let i = 0; i < 3; i++) ticks.forEach((tick) => tick()); out = posted.filter((m) => m.t === 'ready').length") == "1")
        #expect(try page.run("out = String(ticks[0])") == "() => {}", "the looking has stopped")
    }

    @Test func bytesReachTheAppWhole() throws {
        let page = try ScriptPage(settings: "window.btoa = (text) => 'loop ' + text.length;")
        let append = """
            posted.length = 0; __boom.load('T1', 'lYBUbBu4W08');
            fetch('/youtubei/v1/player').then(() => {
              const buffer = new MediaSource().addSourceBuffer('audio/webm; codecs="opus"');
              buffer.appendBuffer(new Uint8Array([0, 1, 2, 250, 255]).subarray(1));
              out = posted.filter((m) => m.t === 'append').map((m) => m.d).join();
            });
            """
        try page.run("serve = \(ScriptPage.literal(Self.answer(ads: false)));")
        // With the browser's own encoder, and without it (an older one).
        try page.run("Uint8Array.prototype.toBase64 ??= function () { return 'AQL6/w=='; };")
        #expect(try page.run(append) == "AQL6/w==")
        try page.run("delete Uint8Array.prototype.toBase64;")
        #expect(try page.run(append) == "loop 4")
    }
}

/// What the tab may fetch.
@MainActor
@Suite struct TabRulesTests {
    private struct Rule: Decodable {
        struct Trigger: Decodable {
            var filter: String
            var types: [String]?
            enum CodingKeys: String, CodingKey { case filter = "url-filter", types = "resource-type" }
        }
        struct Action: Decodable { var type: String }
        var trigger: Trigger
        var action: Action
    }

    private func refuses(_ url: String, as type: String) throws -> Bool {
        try HiddenBrowser.ruleFiles.contains { name in
            let file = try #require(HiddenBrowser.rulesURL(name))
            return try JSONDecoder().decode([Rule].self, from: Data(contentsOf: file)).contains { rule in
                rule.action.type == "block" && rule.trigger.types?.contains(type) ?? true
                    && url.range(of: rule.trigger.filter, options: [.regularExpression, .caseInsensitive]) != nil
            }
        }
    }

    @Test func webKitTakesEveryList() async throws {
        for name in HiddenBrowser.ruleFiles {
            #expect(try await HiddenBrowser.compileRules(name) != nil, "\(name)")
        }
    }

    @Test func whatTheMusicNeedsIsLetThrough() throws {
        for (url, type) in [
            ("https://rr3---sn-abc.googlevideo.com/videoplayback?ctier=A&itag=251&mime=audio%2Fwebm", "fetch"),
            ("https://rr1---sn-n8v7znze.googlevideo.com/videoplayback?ctier=SH&source=youtube&itag=140", "fetch"),
            // The pings that put a song in the account's history.
            ("https://music.youtube.com/api/stats/playback?ns=yt&docid=lYBUbBu4W08", "fetch"),
            ("https://music.youtube.com/api/stats/watchtime?ns=yt&docid=lYBUbBu4W08", "fetch"),
            ("https://s.youtube.com/api/stats/playback?ns=yt", "image"),
            ("https://music.youtube.com/youtubei/v1/player?prettyPrint=false", "fetch"),
            ("https://music.youtube.com/youtubei/v1/next", "fetch"),
            // The player's attestation.
            ("https://music.youtube.com/youtubei/v1/att/get", "fetch"),
            ("https://jnn-pa.googleapis.com/$rpc/google.internal.waa.v1.Waa/GenerateIT", "fetch"),
            ("https://www.google.com/js/th/nKLRcHtW_Tig.js", "script"),
            ("https://www.gstatic.com/eureka/clank/cast_sender.js", "script"),
            ("https://music.youtube.com/s/player/e03ac44d/player_es6.vflset/en_US/base.js", "script"),
            ("https://music.youtube.com/s/_/ytmusicweb/_/js/k=ytmusicweb.yt_music_web.en_US.js", "script"),
            // Google's upkeep of the sign-in.
            ("https://accounts.google.com/RotateCookies", "fetch"),
            ("https://accounts.youtube.com/accounts/SetSID?ssdc=1", "image"),
        ] { #expect(try !refuses(url, as: type), "\(url)") }
    }

    @Test func adsAndWhatIsOnlyLookedAtAreRefused() throws {
        for (url, type) in [
            ("https://static.doubleclick.net/instream/ad_status.js", "script"),
            ("https://www.youtube.com/pagead/adview?ai=1", "image"),
            ("https://music.youtube.com/youtubei/v1/player/ad_break", "fetch"),
            ("https://i.ytimg.com/vi/lYBUbBu4W08/hqdefault.jpg", "image"),
            ("https://yt3.ggpht.com/a=s88", "image"), ("https://lh3.googleusercontent.com/a=w226", "image"),
            ("https://fonts.gstatic.com/s/i/youtube_outline_experimental/menu/v1/24px.svg", "fetch"),
            ("https://fonts.googleapis.com/css?family=Roboto:500", "style-sheet"),
            ("https://music.youtube.com/s/_/ytmusicweb/_/ss/k=ytmusicweb.css", "style-sheet"),
            ("https://music.youtube.com/s/e50cbc06/lottie-light.js", "script"),
        ] { #expect(try refuses(url, as: type), "\(url)") }
    }

    /// The tab loads nothing until its rules are in force, on whatever page it is sent to first.
    @Test func noPageIsLoadedBeforeTheRulesAreInForce() async throws {
        let browser = HiddenBrowser(defaults: MemoryDefaults(), sweepsForgottenStores: false)
        browser.open(URL(string: "about:blank")!)
        #expect(!browser.areRulesInForce && browser.webView.url == nil && !browser.webView.isLoading)
        var inForceAtLoad: Bool?
        browser.onPhaseChange = { [unowned browser] in inForceAtLoad = inForceAtLoad ?? browser.areRulesInForce }
        for _ in 0..<200 where inForceAtLoad == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(inForceAtLoad == true && browser.webView.url?.absoluteString == "about:blank")
    }
}
