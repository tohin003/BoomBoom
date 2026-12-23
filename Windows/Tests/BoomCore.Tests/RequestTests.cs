using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Nodes;
using Xunit;
using static BoomBoom.Core.Tests.Recorded;

namespace BoomBoom.Core.Tests;

// What goes over the wire: headers, bodies and error mapping, checked offline against a fake transport. The expected
// bodies are what ytmusicapi sends for the same calls.

public class RequestBuilderTests
{
    /// The request as it would leave, read back through the fake transport.
    private static async Task<FakeTransport.Sent> Make(string endpoint, JsonObject body, InnerTubeSession session,
        long nowSeconds = 1_700_000_000)
    {
        var transport = new FakeTransport();
        using var invoker = new HttpMessageInvoker(transport);
        using var request = InnerTubeRequest.Make(endpoint, body, session, nowSeconds);
        await invoker.SendAsync(request, CancellationToken.None);
        return transport.Requests[0];
    }

    private static void SameJson(JsonNode? expected, JsonElement actual) =>
        Assert.True(JsonNode.DeepEquals(expected, JsonNode.Parse(actual.GetRawText())), actual.GetRawText());

    [Fact]
    public async Task SignedOutRequest()
    {
        var sent = await Make("browse", Obj(("browseId", "FEmusic_home")), Sessions.SignedOut);
        Assert.Equal("https://music.youtube.com/youtubei/v1/browse?prettyPrint=false", sent.Url.AbsoluteUri);
        Assert.Equal(HttpMethod.Post, sent.Method);
        // The handler the app uses never takes cookies from a jar: the session's go in the header, when signed in.
        Assert.False(InnerTubeClient.DefaultHandler.UseCookies);
        Assert.False(InnerTubeClient.DefaultHandler.AllowAutoRedirect);
        Assert.False(sent.Headers.ContainsKey("Authorization"));
        Assert.False(sent.Headers.ContainsKey("Cookie"));
        Assert.False(sent.Headers.ContainsKey("X-Goog-AuthUser"));
        Assert.Equal("CgtWaXNpdG9yRGF0YQ%3D%3D", sent.Headers["X-Goog-Visitor-Id"]);
        Assert.Equal("67", sent.Headers["X-Youtube-Client-Name"]);
        Assert.Equal("1.20261110.04.00", sent.Headers["X-Youtube-Client-Version"]);
        Assert.Equal("https://music.youtube.com", sent.Headers["Origin"]);
        Assert.Equal("https://music.youtube.com", sent.Headers["X-Origin"]);
        Assert.Equal("application/json", sent.Headers["Content-Type"]);
        Assert.Equal(InnerTubeSession.DesktopSafariUserAgent, sent.Headers["User-Agent"]);

        var body = Json.Parse(sent.Body);
        Assert.Equal("FEmusic_home", body.At("browseId").Text());
        SameJson(Obj(("clientName", "WEB_REMIX"), ("clientVersion", "1.20261110.04.00"), ("hl", "en"), ("gl", "US"),
            ("visitorData", "CgtWaXNpdG9yRGF0YQ%3D%3D")), sent.Context.At("client"));
        SameJson(Obj(), sent.Context.At("user"));
    }

    [Fact]
    public async Task NoVisitorIdHeaderWithoutVisitorData()
    {
        var sent = await Make("search", Obj(), new InnerTubeSession("1.2"));
        Assert.False(sent.Headers.ContainsKey("X-Goog-Visitor-Id"));
        Assert.Equal(JsonValueKind.Null, sent.Context.GetProperty("client").GetProperty("visitorData").ValueKind);
    }

    [Fact]
    public async Task SignedInRequest()
    {
        var sent = await Make("browse", Obj(), Sessions.SignedIn);
        // sha1("1700000000 AbCdEfGhIjKlMnOp/QrStUvWxYz012345 https://music.youtube.com"), computed with Python's
        // hashlib and `shasum`.
        Assert.Equal("SAPISIDHASH 1700000000_163e661c1ad4177128b563dfbe8b0ebfd1296a14", sent.Headers["Authorization"]);
        Assert.Equal("1", sent.Headers["X-Goog-AuthUser"]);
        Assert.Equal(Sessions.Cookies.Select(c => $"{c.Key}={c.Value}").ToHashSet(),
            sent.Headers["Cookie"].Split("; ").ToHashSet());
        Assert.Equal("CgtWaXNpdG9yRGF0YQ%3D%3D", sent.Headers["X-Goog-Visitor-Id"]);
        SameJson(Obj(("onBehalfOfUser", "111222333444555666777")), sent.Context.At("user"));
        Assert.Equal("IN", sent.Context.At("client", "gl").Text());
    }

    [Fact]
    public void AuthorizationVector() =>
        Assert.Equal("SAPISIDHASH 1731500000_94cff7c8b4baccd5e5cf9ef2ee3f4f9f38995fa9",
            InnerTubeRequest.Authorization("xyz", 1_731_500_000));

    [Fact]
    public async Task Secure3PapisidAloneSignsIn()
    {
        var session = Sessions.SignedOut with
        {
            Cookies = new Dictionary<string, string> { ["SID"] = "s", ["__Secure-3PAPISID"] = "xyz" },
        };
        Assert.True(session.IsSignedIn);
        var sent = await Make("browse", Obj(), session, 1_731_500_000);
        Assert.Equal("SAPISIDHASH 1731500000_94cff7c8b4baccd5e5cf9ef2ee3f4f9f38995fa9", sent.Headers["Authorization"]);
        Assert.Equal("SID=s; __Secure-3PAPISID=xyz", sent.Headers["Cookie"]);
    }

    [Fact]
    public async Task CookiesWithoutSapisidAreNotSent()
    {
        var session = Sessions.SignedOut with
        {
            Cookies = new Dictionary<string, string> { ["YSC"] = "abc", ["VISITOR_INFO1_LIVE"] = "def" },
        };
        Assert.False(session.IsSignedIn);
        var sent = await Make("browse", Obj(), session);
        Assert.False(sent.Headers.ContainsKey("Cookie"));
        Assert.False(sent.Headers.ContainsKey("Authorization"));
    }
}

public class WireTests
{
    private const string Creating = """{"playlistId": "PLnew"}""";
    private const string Succeeded = """{"status": "STATUS_SUCCEEDED"}""";

    private static Dictionary<string, FakeTransport.Reply> Answers(params (string Endpoint, string Body)[] answers) =>
        answers.ToDictionary(a => a.Endpoint, a => (FakeTransport.Reply)new FakeTransport.Reply.Text(200, a.Body));

    private static void SamePayload(JsonNode expected, FakeTransport.Sent sent)
    {
        var actual = sent.Payload;
        Assert.True(JsonNode.DeepEquals(expected, actual), actual.ToJsonString());
    }

    private static void SamePayloads(IReadOnlyList<FakeTransport.Sent> sent, params JsonNode[] expected)
    {
        Assert.Equal(expected.Length, sent.Count);
        for (int i = 0; i < expected.Length; i++) SamePayload(expected[i], sent[i]);
    }

    /// The call may fail on the empty answer; only what it sent is being looked at.
    private static async Task Attempt(Task call)
    {
        try
        {
            await call;
        }
        catch (MusicApiException) { }
    }

    // Read calls

    [Fact]
    public async Task SearchBodies()
    {
        var transport = new FakeTransport();
        var api = transport.Client(Sessions.SignedOut);
        await Attempt(api.SearchAsync("oasis", null));
        await Attempt(api.SearchAsync("oasis", SearchFilter.Songs));
        await Attempt(api.SearchAsync("oasis", SearchFilter.CommunityPlaylists));
        await Attempt(api.SearchContinuationAsync("TOKEN"));
        await Attempt(api.SearchSuggestionsAsync("oas"));
        var sent = transport.Requests;
        Assert.Equal(["search", "search", "search", "search", "music/get_search_suggestions"], sent.Select(s => s.Endpoint));
        SamePayloads(sent,
            Obj(("query", "oasis")),
            Obj(("query", "oasis"), ("params", "EgWKAQIIAWoMEA4QChADEAQQCRAF")),
            Obj(("query", "oasis"), ("params", "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU%3D")),
            Obj(("continuation", "TOKEN")),
            Obj(("input", "oas")));
    }

    [Fact]
    public async Task EmptySuggestionInputSendsNothing()
    {
        var transport = new FakeTransport();
        var api = transport.Client(Sessions.SignedOut);
        Assert.Empty(await api.SearchSuggestionsAsync(""));
        Assert.Empty(await api.SearchSuggestionsAsync("  \n"));
        Assert.Empty(transport.Requests);
    }

    [Fact]
    public async Task BrowseBodies()
    {
        var transport = new FakeTransport();
        var api = transport.Client(Sessions.SignedOut);
        var chip = new Chip("Relax", new BrowseEndpoint("FEmusic_home", "ggM"));
        await Attempt(api.HomeAsync(null));
        await Attempt(api.HomeAsync(chip));
        await Attempt(api.ExploreAsync());
        await Attempt(api.ChartsAsync("IN"));
        await Attempt(api.MoodsAndGenresAsync());
        await Attempt(api.AlbumAsync("MPREb_abc"));
        await Attempt(api.ArtistAsync("MPLAUCabc"));
        await Attempt(api.PlaylistAsync("PLabc"));
        await Attempt(api.PlaylistAsync("VLPLabc"));
        await Attempt(api.BrowseAsync(new BrowseEndpoint("PLabc", PageType: PageType.Playlist)));
        await Attempt(api.BrowseAsync(new BrowseEndpoint("MPADUCabc", "ggMI", PageType.Generic)));
        await Attempt(api.BrowseContinuationAsync("TOKEN"));
        await Attempt(api.LyricsAsync("MPLYt_abc"));
        await Attempt(api.RelatedAsync("MPTRt_abc"));
        var sent = transport.Requests;
        Assert.All(sent, s => Assert.Equal("browse", s.Endpoint));
        static JsonObject Id(string id) => Obj(("browseId", id));
        SamePayloads(sent,
            Id("FEmusic_home"),
            Obj(("browseId", "FEmusic_home"), ("params", "ggM")),
            Id("FEmusic_explore"),
            Obj(("browseId", "FEmusic_charts"), ("formData", Obj(("selectedValues", Arr("IN"))))),
            Id("FEmusic_moods_and_genres"),
            Id("MPREb_abc"),
            Id("UCabc"),
            // A playlist answer without a header is retried as a podcast show page.
            Id("VLPLabc"), Id("MPSPPLabc"),
            Id("VLPLabc"), Id("MPSPPLabc"),
            Id("VLPLabc"),
            Obj(("browseId", "MPADUCabc"), ("params", "ggMI")),
            Obj(("continuation", "TOKEN")),
            Id("MPLYt_abc"),
            Id("MPTRt_abc"));
    }

    [Fact]
    public async Task WatchBodies()
    {
        var transport = new FakeTransport();
        var api = transport.Client(Sessions.SignedOut);
        static JsonObject With(params (string Key, JsonNode? Value)[] extra) => Obj([
            ("enablePersistentPlaylistPanel", true), ("isAudioOnly", true), ("tunerSettingValue", "AUTOMIX_SETTING_NORMAL"),
            .. extra]);
        await Attempt(api.WatchQueueAsync(new WatchEndpoint(VideoId: "vid")));
        await Attempt(api.WatchQueueAsync(new WatchEndpoint(VideoId: "vid", PlaylistId: "VLOLAK5uy_x")));
        await Attempt(api.WatchQueueAsync(new WatchEndpoint(PlaylistId: "RDCLAK5uy_x")));
        await Attempt(api.WatchQueueAsync(new WatchEndpoint("vid", "RDAOabc", "wAEB8gECGAE%3D")));
        await Attempt(api.WatchQueueContinuationAsync("TOKEN"));
        var sent = transport.Requests;
        Assert.All(sent, s => Assert.Equal("next", s.Endpoint));
        SamePayloads(sent,
            // ytmusicapi `get_watch_playlist(videoId, radio=True)`.
            With(("videoId", "vid"), ("playlistId", "RDAMVMvid"), ("params", "wAEB")),
            // ytmusicapi `get_watch_playlist(videoId, playlistId)`.
            With(("videoId", "vid"), ("playlistId", "OLAK5uy_x"),
                ("watchEndpointMusicSupportedConfigs", Obj(("watchEndpointMusicConfig",
                    Obj(("hasPersistentPlaylistPanel", true), ("musicVideoType", "MUSIC_VIDEO_TYPE_ATV")))))),
            With(("playlistId", "RDCLAK5uy_x")),
            // A button's own endpoint (an artist's shuffle) is sent as given.
            With(("videoId", "vid"), ("playlistId", "RDAOabc"), ("params", "wAEB8gECGAE%3D")),
            With(("continuation", "TOKEN")));
    }

    // Mutations

    [Fact]
    public async Task RateBodies()
    {
        var transport = new FakeTransport();
        var api = transport.Client(Sessions.SignedIn);
        await api.RateAsync("vid", LikeStatus.Like);
        await api.RateAsync("vid", LikeStatus.Dislike);
        await api.RateAsync("vid", LikeStatus.Indifferent);
        await api.RatePlaylistAsync("VLPLabc", LikeStatus.Like);
        await api.RatePlaylistAsync("OLAK5uy_x", LikeStatus.Indifferent);
        var sent = transport.Requests;
        Assert.Equal(["like/like", "like/dislike", "like/removelike", "like/like", "like/removelike"],
            sent.Select(s => s.Endpoint));
        SamePayload(Obj(("target", Obj(("videoId", "vid")))), sent[0]);
        SamePayload(Obj(("target", Obj(("videoId", "vid")))), sent[2]);
        SamePayload(Obj(("target", Obj(("playlistId", "PLabc")))), sent[3]);
        SamePayload(Obj(("target", Obj(("playlistId", "OLAK5uy_x")))), sent[4]);
        Assert.All(sent, s => Assert.StartsWith("SAPISIDHASH ", s.Headers["Authorization"]));
    }

    [Fact]
    public async Task SubscribeUsesTheChannelTheArtistPageNames()
    {
        // The page of `UCpage` says its button subscribes to `UCbutton`.
        const string artistPage = """
            {"header": {"musicImmersiveHeaderRenderer": {
                "title": {"runs": [{"text": "Band"}]},
                "subscriptionButton": {"subscribeButtonRenderer": {"channelId": "UCbutton", "subscribed": false}}
            }}}
            """;
        var transport = new FakeTransport(Answers(("browse", artistPage)));
        var api = transport.Client(Sessions.SignedIn);
        await api.SubscribeAsync("UCpage", true);
        await api.SubscribeAsync("UCpage", false);
        var sent = transport.Requests;
        // The page is read once, then remembered.
        Assert.Equal(["browse", "subscription/subscribe", "subscription/unsubscribe"], sent.Select(s => s.Endpoint));
        SamePayload(Obj(("channelIds", Arr("UCbutton"))), sent[1]);
        SamePayload(Obj(("channelIds", Arr("UCbutton"))), sent[2]);
    }

    [Fact]
    public async Task SubscribeFallsBackToTheGivenId()
    {
        var transport = new FakeTransport(Answers(("browse", "{}")));
        await transport.Client(Sessions.SignedIn).SubscribeAsync("MPLAUCother", true);
        SamePayload(Obj(("channelIds", Arr("UCother"))), transport.Requests[^1]);
    }

    [Fact]
    public async Task LibraryFeedbackBody()
    {
        var transport = new FakeTransport(Answers(("feedback", """{"feedbackResponses": [{"isProcessed": true}]}""")));
        var api = transport.Client(Sessions.SignedIn);
        await api.SendLibraryFeedbackAsync("AB12_token");
        Assert.Equal(["feedback"], transport.Requests.Select(s => s.Endpoint));
        SamePayload(Obj(("feedbackTokens", Arr("AB12_token"))), transport.Requests[0]);

        transport.Reset(Answers(("feedback", """{"feedbackResponses": [{"isProcessed": false}]}""")));
        await Assert.ThrowsAsync<MusicApiException.Unreadable>(() => api.SendLibraryFeedbackAsync("x"));
    }

    [Fact]
    public async Task PlaylistEditBodies()
    {
        var transport = new FakeTransport(Answers(("playlist/create", Creating), ("browse/edit_playlist", Succeeded),
            ("playlist/delete", "{}")));
        var api = transport.Client(Sessions.SignedIn);
        var id = await api.CreatePlaylistAsync("Mix", "For runs", PlaylistPrivacy.Unlisted, ["a", "b"]);
        Assert.Equal("PLnew", id);
        await api.CreatePlaylistAsync("Empty", "", PlaylistPrivacy.Private, []);
        await api.EditPlaylistAsync("VLPLnew", "Mix 2", "New words", PlaylistPrivacy.Public);
        await api.EditPlaylistAsync("PLnew", null, null, PlaylistPrivacy.Private);
        await api.AddToPlaylistAsync("PLnew", ["c", "d"]);
        await api.RemoveFromPlaylistAsync("VLPLnew",
            [new Song("a", "A", SetVideoId: "SET_A"), new Song("b", "B", SetVideoId: "SET_B")]);
        await api.DeletePlaylistAsync("VLPLnew");
        var sent = transport.Requests;
        Assert.Equal(
            ["playlist/create", "playlist/create", "browse/edit_playlist", "browse/edit_playlist",
                "browse/edit_playlist", "browse/edit_playlist", "playlist/delete"],
            sent.Select(s => s.Endpoint));
        static JsonObject Edit(params JsonNode[] actions) => Obj(("playlistId", "PLnew"), ("actions", Arr(actions)));
        static JsonObject Action(string action, string key, string value) => Obj(("action", action), (key, value));
        static JsonObject Remove(string set, string video) =>
            Obj(("action", "ACTION_REMOVE_VIDEO"), ("setVideoId", set), ("removedVideoId", video));
        SamePayloads(sent,
            Obj(("title", "Mix"), ("description", "For runs"), ("privacyStatus", "UNLISTED"), ("videoIds", Arr("a", "b"))),
            Obj(("title", "Empty"), ("description", ""), ("privacyStatus", "PRIVATE")),
            Edit(Action("ACTION_SET_PLAYLIST_NAME", "playlistName", "Mix 2"),
                Action("ACTION_SET_PLAYLIST_DESCRIPTION", "playlistDescription", "New words"),
                Action("ACTION_SET_PLAYLIST_PRIVACY", "playlistPrivacy", "PUBLIC")),
            Edit(Action("ACTION_SET_PLAYLIST_PRIVACY", "playlistPrivacy", "PRIVATE")),
            Edit(Action("ACTION_ADD_VIDEO", "addedVideoId", "c"), Action("ACTION_ADD_VIDEO", "addedVideoId", "d")),
            Edit(Remove("SET_A", "a"), Remove("SET_B", "b")),
            Obj(("playlistId", "PLnew")));
    }

    [Fact]
    public async Task AngleBracketsAreLeftOutOfPlaylistTexts()
    {
        var transport = new FakeTransport(Answers(("playlist/create", Creating), ("browse/edit_playlist", Succeeded)));
        var api = transport.Client(Sessions.SignedIn);
        await api.CreatePlaylistAsync("<b>Mix</b>", "a > b < c", PlaylistPrivacy.Private, []);
        await api.EditPlaylistAsync("PLnew", "<Mix>", "<>", null);
        SamePayloads(transport.Requests,
            Obj(("title", "bMix/b"), ("description", "a  b  c"), ("privacyStatus", "PRIVATE")),
            Obj(("playlistId", "PLnew"), ("actions", Arr(
                Obj(("action", "ACTION_SET_PLAYLIST_NAME"), ("playlistName", "Mix")),
                Obj(("action", "ACTION_SET_PLAYLIST_DESCRIPTION"), ("playlistDescription", ""))))));
    }

    [Fact]
    public async Task FailedPlaylistEditThrows()
    {
        var transport = new FakeTransport(Answers(("browse/edit_playlist", """{"status": "STATUS_FAILED"}""")));
        var api = transport.Client(Sessions.SignedIn);
        await Assert.ThrowsAsync<MusicApiException.Unreadable>(() => api.AddToPlaylistAsync("PLx", ["a"]));
    }

    [Fact]
    public async Task RemovingSongsWithoutSetVideoIdThrows()
    {
        var transport = new FakeTransport();
        var api = transport.Client(Sessions.SignedIn);
        await Assert.ThrowsAsync<MusicApiException.Unreadable>(
            () => api.RemoveFromPlaylistAsync("PLx", [new Song("a", "A")]));
        Assert.Empty(transport.Requests);
    }

    [Fact]
    public async Task LibraryBodies()
    {
        const string empty = """{"contents": {"singleColumnBrowseResultsRenderer": {"tabs": [{"tabRenderer": {"content": {"sectionListRenderer": {"contents": []}}}}]}}}""";
        var transport = new FakeTransport(fallback: new FakeTransport.Reply.Text(200, empty));
        var api = transport.Client(Sessions.SignedIn);
        foreach (var section in Enum.GetValues<LibrarySection>()) await api.LibraryAsync(section);
        await api.HistoryAsync();
        await Attempt(api.LikedSongsAsync());
        SamePayloads(transport.Requests,
            Obj(("browseId", "FEmusic_liked_playlists")),
            Obj(("browseId", "FEmusic_liked_videos")),
            Obj(("browseId", "FEmusic_liked_albums")),
            Obj(("browseId", "FEmusic_library_corpus_track_artists")),
            Obj(("browseId", "FEmusic_library_corpus_artists")),
            Obj(("browseId", "FEmusic_history")),
            Obj(("browseId", "VLLM")));
    }

    [Fact]
    public async Task Account()
    {
        const string menu = """
            {"actions": [{"openPopupAction": {"popup": {"multiPageMenuRenderer": {
                "header": {"activeAccountHeaderRenderer": {
                    "accountName": {"runs": [{"text": "Listener Name"}]},
                    "channelHandle": {"runs": [{"text": "@listener"}]},
                    "accountPhoto": {"thumbnails": [
                        {"url": "https://yt3.ggpht.com/photo=s88-c-k", "width": 88, "height": 88},
                        {"url": "https://yt3.ggpht.com/photo=s48-c-k", "width": 48, "height": 48}
                    ]}
                }},
                "sections": []
            }}}}]}
            """;
        var transport = new FakeTransport(Answers(("account/account_menu", menu)));
        var account = await transport.Client(Sessions.SignedIn).AccountAsync();
        Assert.NotNull(account);
        Assert.Equal(["account/account_menu"], transport.Requests.Select(s => s.Endpoint));
        SamePayload(Obj(), transport.Requests[0]);
        Assert.Equal("Listener Name", account.Name);
        Assert.Equal("@listener", account.Handle);
        Assert.Equal([48, 88], account.Artwork.Thumbnails.Select(t => t.Width));
        Assert.False(account.IsPremium);

        var signedOut = new FakeTransport();
        Assert.Null(await signedOut.Client(Sessions.SignedOut).AccountAsync());
        Assert.Empty(signedOut.Requests);
    }

    // Guards and errors

    [Fact]
    public async Task SignedInCallsThrowSignedOutBeforeAnyRequest()
    {
        var transport = new FakeTransport();
        var api = transport.Client(Sessions.SignedOut);
        var song = new Song("a", "A", SetVideoId: "S");
        (string Name, Func<Task> Call)[] calls =
        [
            ("library", () => api.LibraryAsync(LibrarySection.Playlists)),
            ("likedSongs", () => api.LikedSongsAsync()),
            ("history", () => api.HistoryAsync()),
            ("rate", () => api.RateAsync("a", LikeStatus.Like)),
            ("ratePlaylist", () => api.RatePlaylistAsync("PLx", LikeStatus.Like)),
            ("subscribe", () => api.SubscribeAsync("UCx", true)),
            ("unsubscribe", () => api.SubscribeAsync("UCx", false)),
            ("feedback", () => api.SendLibraryFeedbackAsync("t")),
            ("create", () => api.CreatePlaylistAsync("t", "", PlaylistPrivacy.Private, [])),
            ("delete", () => api.DeletePlaylistAsync("PLx")),
            ("edit", () => api.EditPlaylistAsync("PLx", "t", null, null)),
            ("edit nothing", () => api.EditPlaylistAsync("PLx", null, null, null)),
            ("add", () => api.AddToPlaylistAsync("PLx", ["a"])),
            ("add nothing", () => api.AddToPlaylistAsync("PLx", [])),
            ("remove", () => api.RemoveFromPlaylistAsync("PLx", [song])),
        ];
        foreach (var (name, call) in calls)
        {
            var error = await Record.ExceptionAsync(call);
            Assert.True(error is MusicApiException.SignedOut, $"{name} threw {error}");
        }
        Assert.Empty(transport.Requests);
    }

    [Theory]
    [InlineData(401)]
    [InlineData(403)]
    public async Task RefusedMapsToUnauthorized(int status)
    {
        var transport = new FakeTransport(
            fallback: new FakeTransport.Reply.Text(status, """{"error": {"code": 401, "message": "denied"}}"""));
        var api = transport.Client(Sessions.SignedIn);
        await Assert.ThrowsAsync<MusicApiException.Unauthorized>(() => api.RateAsync("a", LikeStatus.Like));
        await Assert.ThrowsAsync<MusicApiException.Unauthorized>(() => api.HomeAsync(null));
    }

    [Fact]
    public async Task ServerErrorsRetryOnceThenFail()
    {
        var transport = new FakeTransport(fallback: new FakeTransport.Reply.Text(503, "{}"));
        var api = transport.Client(Sessions.SignedOut);
        await Assert.ThrowsAsync<MusicApiException.Network>(() => api.ExploreAsync());
        Assert.Equal(2, transport.Requests.Count);
        var error = await Assert.ThrowsAsync<MusicApiException.Network>(() => api.ExploreAsync());
        Assert.Contains("503", error.Detail);
    }

    [Fact]
    public async Task ClientErrorsAreNotRetried()
    {
        var transport = new FakeTransport(fallback: new FakeTransport.Reply.Text(400,
            """{"error": {"message": "Request contains an invalid argument."}}"""));
        var api = transport.Client(Sessions.SignedOut);
        var error = await Assert.ThrowsAsync<MusicApiException.Network>(() => api.ExploreAsync());
        Assert.Contains("400", error.Detail);
        Assert.Contains("invalid argument", error.Detail);
        Assert.Single(transport.Requests);
    }

    /// A no-connection failure, a timeout, an unknown host, and an answer that is no HTTP at all (not retried).
    public static TheoryData<int, int> TransportFailures => new() { { 0, 2 }, { 1, 2 }, { 2, 2 }, { 3, 1 } };

    [Theory]
    [MemberData(nameof(TransportFailures))]
    public async Task TransportErrorsMapToNetwork(int failure, int sends)
    {
        Exception[] failures =
        [
            new HttpRequestException(HttpRequestError.ConnectionError, "Network is unreachable",
                new SocketException((int)SocketError.NetworkUnreachable)),
            new TimeoutException("timeout"),
            new HttpRequestException(HttpRequestError.NameResolutionError, "music.youtube.com"),
            new IOException("bad server response"),
        ];
        var transport = new FakeTransport(fallback: new FakeTransport.Reply.Failure(failures[failure]));
        var api = transport.Client(Sessions.SignedOut);
        await Assert.ThrowsAsync<MusicApiException.Network>(() => api.ExploreAsync());
        // Dropped connections and timeouts are tried once more.
        Assert.Equal(sends, transport.Requests.Count);
    }

    [Fact]
    public async Task UnreadableAnswer()
    {
        var transport = new FakeTransport(fallback: new FakeTransport.Reply.Data(200, "<html>"u8.ToArray()));
        var api = transport.Client(Sessions.SignedOut);
        var error = await Assert.ThrowsAsync<MusicApiException.Unreadable>(() => api.ExploreAsync());
        Assert.Equal(new MusicApiException.Unreadable("browse: answer is not JSON"), error);
        transport.Reset(newFallback: new FakeTransport.Reply.Text(200, "{}"));
        await Assert.ThrowsAsync<MusicApiException.Unreadable>(() => api.ExploreAsync());
    }

    [Fact]
    public async Task CancellationIsNotWrapped()
    {
        var transport = new FakeTransport(fallback: new FakeTransport.Reply.Hang());
        var api = transport.Client(Sessions.SignedOut);
        using var cancel = new CancellationTokenSource();
        var job = api.SearchAsync("slow", null, cancel.Token);
        await Task.Delay(200);
        cancel.Cancel();
        // The caller gets a cancellation, not a MusicApiException…
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => job);
        // …and the call underneath was cancelled too, so it does not go on holding a connection.
        await transport.SawCancellation.Task.WaitAsync(TimeSpan.FromSeconds(5));
    }

    [Fact]
    public async Task CancelledBeforeSendingSendsNothing()
    {
        var transport = new FakeTransport();
        var api = transport.Client(Sessions.SignedOut);
        using var cancel = new CancellationTokenSource();
        cancel.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => api.ExploreAsync(cancel.Token));
        Assert.Empty(transport.Requests);
    }

    private sealed class BrokenSession : IInnerTubeSessionProviding
    {
        public Task<InnerTubeSession> CurrentSessionAsync(CancellationToken cancel = default) =>
            Task.FromException<InnerTubeSession>(new HttpRequestException(HttpRequestError.ConnectionError, "no connection"));
    }

    [Fact]
    public async Task SessionProviderErrors()
    {
        var api = new InnerTubeClient(new BrokenSession(), new FakeTransport());
        await Assert.ThrowsAsync<MusicApiException.Network>(() => api.ExploreAsync());
    }
}
