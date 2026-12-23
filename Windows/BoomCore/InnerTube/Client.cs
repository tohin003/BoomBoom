using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace BoomBoom.Core;

/// The YouTube Music data client: calls the web app's own API (WEB_REMIX) and reads the answers into the models.
///
/// Each call asks the session provider for the current session (client version, visitor id, cookies), so the
/// listener's sign-in applies as soon as the hidden browser has it. Every call honours cancellation. No await here
/// returns to the caller's thread, so a call from the window's thread does not parse on it.
public sealed class InnerTubeClient : IMusicApi
{
    /// One handler for the whole app, so connections are reused. The session's cookies go in the request header;
    /// the handler must never add any of its own, and must never follow a redirect, which would carry ours to another host.
    internal static readonly SocketsHttpHandler DefaultHandler = new()
    {
        AllowAutoRedirect = false,
        UseCookies = false,
        AutomaticDecompression = DecompressionMethods.All,
    };

    /// For reading the start page, which may be redirected and carries no cookie of the listener's.
    internal static readonly SocketsHttpHandler PageHandler = new()
    {
        UseCookies = false,
        AutomaticDecompression = DecompressionMethods.All,
    };

    private readonly IInnerTubeSessionProviding sessionProvider;
    private readonly HttpClient http;
    private readonly TimeProvider time;

    /// Artist pages subscribe through a channel id that can differ from the page's browse id.
    private readonly ConcurrentDictionary<string, string> subscribeIds;

    public InnerTubeClient(IInnerTubeSessionProviding sessionProvider, HttpMessageHandler? handler = null, TimeProvider? time = null)
    {
        this.sessionProvider = sessionProvider;
        subscribeIds = new(StringComparer.Ordinal);
        // The time limit is set per call, below.
        http = new HttpClient(handler ?? DefaultHandler, disposeHandler: false) { Timeout = Timeout.InfiniteTimeSpan };
        this.time = time ?? TimeProvider.System;
    }

    private InnerTubeClient(InnerTubeClient all, string profile)
    {
        sessionProvider = new OneProfile(all.sessionProvider, profile);
        http = all.http;
        time = all.time;
        subscribeIds = all.subscribeIds;
    }

    public IMusicApi ForProfile(string profile) => new InnerTubeClient(this, profile);

    /// Compares with the very cookies a request is sent with, so no switch of accounts can come between.
    private sealed class OneProfile(IInnerTubeSessionProviding all, string profile) : IInnerTubeSessionProviding
    {
        public async Task<InnerTubeSession> CurrentSessionAsync(CancellationToken cancel = default)
        {
            var session = await all.CurrentSessionAsync(cancel).ConfigureAwait(false);
            return session.Profile == profile ? session : throw new MusicApiException.SignedOut();
        }
    }

    // Search

    public async Task<IReadOnlyList<SearchSuggestion>> SearchSuggestionsAsync(string input, CancellationToken cancel = default)
    {
        if (string.IsNullOrWhiteSpace(input)) return [];
        var response = await SendAsync("music/get_search_suggestions", new JsonObject { ["input"] = input },
            retries: 0, timeoutSeconds: 8, cancel: cancel).ConfigureAwait(false);
        return Read(() => Parse.SearchSuggestions(response));
    }

    public async Task<SearchResults> SearchAsync(string query, SearchFilter? filter, CancellationToken cancel = default)
    {
        var body = new JsonObject { ["query"] = query };
        if (filter is { } chosen) body["params"] = Parse.SearchParams(chosen);
        var response = await SendAsync("search", body, cancel: cancel).ConfigureAwait(false);
        return Read(() =>
        {
            if (!Parse.SearchSectionList(response).Exists() && !response.At("contents").Exists())
            {
                throw new MusicApiException.Unreadable("search: no section list");
            }
            return Parse.SearchResultsOf(response, query, filter);
        });
    }

    public async Task<SongsOrItemsContinuation> SearchContinuationAsync(string token, CancellationToken cancel = default)
    {
        var response = await SendAsync("search", new JsonObject { ["continuation"] = token }, cancel: cancel).ConfigureAwait(false);
        return Required(() => Parse.SearchContinuation(response), "search continuation: no items");
    }

    // Browse

    public Task<BrowsePage> HomeAsync(Chip? chip, CancellationToken cancel = default) =>
        BrowsePageAsync(chip?.Endpoint ?? new BrowseEndpoint("FEmusic_home"), "home", cancel);

    public Task<BrowsePage> ExploreAsync(CancellationToken cancel = default) =>
        BrowsePageAsync(new BrowseEndpoint("FEmusic_explore"), "explore", cancel);

    public async Task<BrowsePage> ChartsAsync(string? country, CancellationToken cancel = default)
    {
        var body = new JsonObject { ["browseId"] = "FEmusic_charts" };
        if (!string.IsNullOrEmpty(country)) body["formData"] = new JsonObject { ["selectedValues"] = Json.StringArray([country]) };
        var response = await SendAsync("browse", body, cancel: cancel).ConfigureAwait(false);
        return Read(() =>
        {
            var page = Parse.BrowsePageOf(response);
            if (page.Shelves.Count == 0) throw new MusicApiException.Unreadable("charts: no shelves");
            return page;
        });
    }

    public async Task<IReadOnlyList<ChipGroup>> MoodsAndGenresAsync(CancellationToken cancel = default)
    {
        var response = await SendAsync("browse", BrowseBody("FEmusic_moods_and_genres"), cancel: cancel).ConfigureAwait(false);
        return Read(() =>
        {
            var groups = Parse.ChipGroups(response);
            if (groups.Count == 0) throw new MusicApiException.Unreadable("moods and genres: no tiles");
            return groups;
        });
    }

    /// Endpoints carry YouTube Music's own browse ids (VL…, MPREb_…, UC…). A playlist or artist endpoint built from
    /// an item's id (a bare PL…, a library artist's MPLAUC…) is put into that form first.
    public Task<BrowsePage> BrowseAsync(BrowseEndpoint endpoint, CancellationToken cancel = default)
    {
        var fixedUp = endpoint.PageType switch
        {
            PageType.Playlist => endpoint with { BrowseId = Parse.PlaylistBrowseId(endpoint.BrowseId) },
            PageType.Artist => endpoint with { BrowseId = Parse.ArtistBrowseId(endpoint.BrowseId) },
            _ => endpoint,
        };
        return BrowsePageAsync(fixedUp, fixedUp.BrowseId, cancel);
    }

    public async Task<BrowsePage> BrowseContinuationAsync(string token, CancellationToken cancel = default)
    {
        var response = await SendAsync("browse", new JsonObject { ["continuation"] = token }, cancel: cancel).ConfigureAwait(false);
        return Required(() => Parse.BrowseContinuation(response), "browse continuation: no shelves");
    }

    public async Task<AlbumPage> AlbumAsync(string id, CancellationToken cancel = default)
    {
        var response = await SendAsync("browse", BrowseBody(id), cancel: cancel).ConfigureAwait(false);
        return Required(() => Parse.AlbumPageOf(response, id), $"album {id}: no header");
    }

    /// The id is the artist's channel (UC…); a library artist's MPLAUC… is accepted too.
    public async Task<ArtistPage> ArtistAsync(string id, CancellationToken cancel = default)
    {
        var browseId = Parse.ArtistBrowseId(id);
        var response = await SendAsync("browse", BrowseBody(browseId), cancel: cancel).ConfigureAwait(false);
        var parsed = Required(() => Parse.ArtistPageOf(response, browseId), $"artist {id}: no header");
        if (parsed.SubscribeChannelId is { } channel) subscribeIds[browseId] = channel;
        return parsed.Page;
    }

    /// The id is a playlist's browse id (VLPL…, as endpoints carry it) or its bare id (PL…, as items carry it).
    public async Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default)
    {
        var browseId = Parse.PlaylistBrowseId(id);
        var playlistId = Parse.PlaylistId(browseId);
        var response = await SendAsync("browse", BrowseBody(browseId), cancel: cancel).ConfigureAwait(false);
        var parsed = Read(() => Parse.PlaylistPageOf(response, playlistId));
        if (parsed == null && playlistId.StartsWith("PL", StringComparison.Ordinal))
        {
            // A podcast answers its VL… id with episodes but no header; its show page (MPSP…) has both.
            response = await SendAsync("browse", BrowseBody("MPSP" + playlistId), retries: 0, cancel: cancel).ConfigureAwait(false);
            parsed = Read(() => Parse.PlaylistPageOf(response, playlistId));
        }
        var page = parsed ?? throw new MusicApiException.Unreadable($"playlist {id}: no header");
        // Related playlists or suggestions come as a continuation of the page's sections. Best effort.
        if (page.Shelves.Count == 0 && Read(() => Parse.SectionContinuation(response)) is { } token)
        {
            try
            {
                var more = await SendAsync("browse", new JsonObject { ["continuation"] = token }, retries: 0, cancel: cancel)
                    .ConfigureAwait(false);
                if (Read(() => Parse.BrowseContinuation(more)) is { } extra) page = page with { Shelves = extra.Shelves };
            }
            catch (MusicApiException)
            {
                // The page stands without them.
            }
            cancel.ThrowIfCancellationRequested();
        }
        return page;
    }

    public async Task<SongsContinuation> PlaylistContinuationAsync(string token, CancellationToken cancel = default)
    {
        var response = await SendAsync("browse", new JsonObject { ["continuation"] = token }, cancel: cancel).ConfigureAwait(false);
        return Required(() => Parse.SongsContinuationOf(response), "playlist continuation: no rows");
    }

    // Playing

    public async Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel = default)
    {
        if (endpoint.VideoId == null && endpoint.PlaylistId == null)
        {
            throw new MusicApiException.Unreadable("watch queue: no video or playlist");
        }
        var response = await SendAsync("next", WatchBody(endpoint), cancel: cancel).ConfigureAwait(false);
        return Required(() => Parse.WatchQueueOf(response, endpoint), "watch queue: no queue");
    }

    public async Task<SongsContinuation> WatchQueueContinuationAsync(string token, CancellationToken cancel = default)
    {
        var body = WatchFlags();
        body["continuation"] = token;
        var response = await SendAsync("next", body, cancel: cancel).ConfigureAwait(false);
        return Required(() => Parse.SongsContinuationOf(response), "watch queue continuation: no rows");
    }

    public async Task<Lyrics> LyricsAsync(string browseId, CancellationToken cancel = default)
    {
        var response = await SendAsync("browse", BrowseBody(browseId), cancel: cancel).ConfigureAwait(false);
        return Required(() => Parse.LyricsOf(response), "lyrics: no text");
    }

    public async Task<IReadOnlyList<Shelf>> RelatedAsync(string browseId, CancellationToken cancel = default)
    {
        var response = await SendAsync("browse", BrowseBody(browseId), cancel: cancel).ConfigureAwait(false);
        return Read(() =>
        {
            var shelves = Parse.Shelves(Parse.SectionList(response).Contents);
            if (shelves.Count == 0) throw new MusicApiException.Unreadable("related: no shelves");
            return ValueList.Of(shelves);
        });
    }

    // The listener's library

    /// Null when nobody is signed in (no request is sent).
    public async Task<Account?> AccountAsync(CancellationToken cancel = default)
    {
        var session = await CurrentSessionAsync(cancel).ConfigureAwait(false);
        if (!session.IsSignedIn) return null;
        var response = await SendAsync("account/account_menu", new JsonObject(), signedIn: true, cancel: cancel).ConfigureAwait(false);
        return Required(() => Parse.AccountOf(response), "account: no header");
    }

    public async Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel = default)
    {
        var response = await SendAsync("browse", BrowseBody(LibraryBrowseId(section)), signedIn: true, cancel: cancel)
            .ConfigureAwait(false);
        return Read(() =>
        {
            var page = Parse.BrowsePageOf(response);
            if (page.Title == null) page = page with { Title = section.Title() };
            // An empty library is a valid answer: it still has its section list.
            if (!Parse.HasSectionList(response) && page.Shelves.Count == 0)
            {
                throw new MusicApiException.Unreadable($"library {section.RawValue()}: no section list");
            }
            return page;
        });
    }

    public async Task<PlaylistPage> LikedSongsAsync(CancellationToken cancel = default)
    {
        await RequireSignInAsync(cancel).ConfigureAwait(false);
        return await PlaylistAsync("LM", cancel).ConfigureAwait(false);
    }

    public async Task<BrowsePage> HistoryAsync(CancellationToken cancel = default)
    {
        var response = await SendAsync("browse", BrowseBody("FEmusic_history"), signedIn: true, cancel: cancel).ConfigureAwait(false);
        return Read(() =>
        {
            if (!Parse.HasSectionList(response)) throw new MusicApiException.Unreadable("history: no list");
            return Parse.BrowsePageOf(response);
        });
    }

    public Task RateAsync(string videoId, LikeStatus status, CancellationToken cancel = default) =>
        SendAsync(LikeEndpoint(status), new JsonObject { ["target"] = new JsonObject { ["videoId"] = videoId } },
            signedIn: true, cancel: cancel);

    public Task RatePlaylistAsync(string id, LikeStatus status, CancellationToken cancel = default) =>
        SendAsync(LikeEndpoint(status), new JsonObject { ["target"] = new JsonObject { ["playlistId"] = Parse.PlaylistId(id) } },
            signedIn: true, cancel: cancel);

    public async Task SubscribeAsync(string channelId, bool subscribed, CancellationToken cancel = default)
    {
        await RequireSignInAsync(cancel).ConfigureAwait(false);
        // The button acts on the channel the artist page names, which can differ from the page's own id: read the
        // page once if it has not been opened yet.
        var artistId = Parse.ArtistBrowseId(channelId);
        if (!subscribeIds.ContainsKey(artistId) && artistId.StartsWith("UC", StringComparison.Ordinal))
        {
            try
            {
                await ArtistAsync(artistId, cancel).ConfigureAwait(false);
            }
            catch (MusicApiException error) when (error is not MusicApiException.Unauthorized)
            {
                // An unreadable or unreachable page: subscribe with the id given. A refused sign-in is not that.
            }
        }
        var channel = subscribeIds.GetValueOrDefault(artistId, artistId);
        var endpoint = subscribed ? "subscription/subscribe" : "subscription/unsubscribe";
        await SendAsync(endpoint, new JsonObject { ["channelIds"] = Json.StringArray([channel]) }, signedIn: true, cancel: cancel)
            .ConfigureAwait(false);
    }

    public async Task SendLibraryFeedbackAsync(string token, CancellationToken cancel = default)
    {
        var response = await SendAsync("feedback", new JsonObject { ["feedbackTokens"] = Json.StringArray([token]) },
            signedIn: true, cancel: cancel).ConfigureAwait(false);
        if (response.At("feedbackResponses", 0, "isProcessed").Bool() == false)
        {
            throw new MusicApiException.Unreadable("feedback was not processed");
        }
    }

    public async Task<string> CreatePlaylistAsync(string title, string description, PlaylistPrivacy privacy,
        IReadOnlyList<string> videoIds, CancellationToken cancel = default)
    {
        var body = new JsonObject
        {
            ["title"] = PlaylistText(title),
            ["description"] = PlaylistText(description),
            ["privacyStatus"] = privacy.RawValue(),
        };
        if (videoIds.Count > 0) body["videoIds"] = Json.StringArray(videoIds);
        var response = await SendAsync("playlist/create", body, signedIn: true, cancel: cancel).ConfigureAwait(false);
        return response.At("playlistId").Text() ?? throw new MusicApiException.Unreadable("create playlist: no id");
    }

    public Task DeletePlaylistAsync(string id, CancellationToken cancel = default) =>
        SendAsync("playlist/delete", new JsonObject { ["playlistId"] = Parse.PlaylistId(id) }, signedIn: true, cancel: cancel);

    public async Task EditPlaylistAsync(string id, string? title, string? description, PlaylistPrivacy? privacy,
        CancellationToken cancel = default)
    {
        await RequireSignInAsync(cancel).ConfigureAwait(false);
        var actions = new List<JsonObject>();
        if (title != null && PlaylistText(title) is { Length: > 0 } name)
        {
            actions.Add(new JsonObject { ["action"] = "ACTION_SET_PLAYLIST_NAME", ["playlistName"] = name });
        }
        if (description != null)
        {
            actions.Add(new JsonObject
            {
                ["action"] = "ACTION_SET_PLAYLIST_DESCRIPTION",
                ["playlistDescription"] = PlaylistText(description),
            });
        }
        if (privacy is { } chosen)
        {
            actions.Add(new JsonObject { ["action"] = "ACTION_SET_PLAYLIST_PRIVACY", ["playlistPrivacy"] = chosen.RawValue() });
        }
        if (actions.Count == 0) return;
        await SendPlaylistEditAsync(id, actions, cancel).ConfigureAwait(false);
    }

    public async Task AddToPlaylistAsync(string id, IReadOnlyList<string> videoIds, CancellationToken cancel = default)
    {
        await RequireSignInAsync(cancel).ConfigureAwait(false);
        var actions = videoIds
            .Select(videoId => new JsonObject { ["action"] = "ACTION_ADD_VIDEO", ["addedVideoId"] = videoId })
            .ToList();
        if (actions.Count == 0) return;
        await SendPlaylistEditAsync(id, actions, cancel).ConfigureAwait(false);
    }

    public async Task RemoveFromPlaylistAsync(string id, IReadOnlyList<Song> songs, CancellationToken cancel = default)
    {
        await RequireSignInAsync(cancel).ConfigureAwait(false);
        var actions = songs
            .Where(song => song.SetVideoId != null)
            .Select(song => new JsonObject
            {
                ["action"] = "ACTION_REMOVE_VIDEO",
                ["setVideoId"] = song.SetVideoId,
                ["removedVideoId"] = song.VideoId,
            })
            .ToList();
        if (actions.Count == 0)
        {
            if (songs.Count == 0) return;
            throw new MusicApiException.Unreadable("remove from playlist: the songs have no setVideoId");
        }
        await SendPlaylistEditAsync(id, actions, cancel).ConfigureAwait(false);
    }

    private async Task SendPlaylistEditAsync(string id, List<JsonObject> actions, CancellationToken cancel)
    {
        var body = new JsonObject
        {
            ["playlistId"] = Parse.PlaylistId(id),
            ["actions"] = new JsonArray([.. actions]),
        };
        var response = await SendAsync("browse/edit_playlist", body, signedIn: true, cancel: cancel).ConfigureAwait(false);
        var status = response.At("status").Str();
        if (status != null && !status.Contains("SUCCEEDED", StringComparison.Ordinal))
        {
            throw new MusicApiException.Unreadable($"edit playlist: {status}");
        }
    }

    // Pages

    private async Task<BrowsePage> BrowsePageAsync(BrowseEndpoint endpoint, string what, CancellationToken cancel)
    {
        var body = BrowseBody(endpoint.BrowseId);
        if (endpoint.Params != null) body["params"] = endpoint.Params;
        var response = await SendAsync("browse", body, cancel: cancel).ConfigureAwait(false);
        return Read(() =>
        {
            var page = Parse.BrowsePageOf(response);
            if (page.Shelves.Count == 0 && page.Chips.Count == 0)
            {
                throw new MusicApiException.Unreadable($"{what}: no shelves");
            }
            return page;
        });
    }

    // Transport

    private async Task<InnerTubeSession> CurrentSessionAsync(CancellationToken cancel)
    {
        cancel.ThrowIfCancellationRequested();
        try
        {
            return await sessionProvider.CurrentSessionAsync(cancel).ConfigureAwait(false);
        }
        catch (Exception error) when (error is not MusicApiException && !cancel.IsCancellationRequested)
        {
            throw new MusicApiException.Network($"session: {error.Message}");
        }
    }

    private async Task RequireSignInAsync(CancellationToken cancel)
    {
        if (!(await CurrentSessionAsync(cancel).ConfigureAwait(false)).IsSignedIn) throw new MusicApiException.SignedOut();
    }

    /// An answer of an unforeseen shape is unreadable, whatever the reading of it threw.
    private static T Read<T>(Func<T> reading)
    {
        try
        {
            return reading();
        }
        catch (Exception error) when (error is not MusicApiException)
        {
            throw new MusicApiException.Unreadable(error.Message);
        }
    }

    private static T Required<T>(Func<T?> reading, string otherwise) where T : class =>
        Read(reading) ?? throw new MusicApiException.Unreadable(otherwise);

    /// Sends one call and returns the answer's JSON.
    ///
    /// Retries on a dropped connection, a timeout or a 5xx answer, never after cancellation.
    internal async Task<JsonElement> SendAsync(string endpoint, JsonObject body, bool signedIn = false, int retries = 1,
        int timeoutSeconds = 20, CancellationToken cancel = default)
    {
        var session = await CurrentSessionAsync(cancel).ConfigureAwait(false);
        if (signedIn && !session.IsSignedIn) throw new MusicApiException.SignedOut();
        long now = time.GetUtcNow().ToUnixTimeSeconds();

        for (int attempt = 0; ;)
        {
            cancel.ThrowIfCancellationRequested();
            int status;
            byte[] data;
            // A request can be sent once only, so each attempt makes its own.
            using (var request = InnerTubeRequest.Make(endpoint, body, session, now))
            using (var limit = new CancellationTokenSource(TimeSpan.FromSeconds(timeoutSeconds), time))
            using (var either = CancellationTokenSource.CreateLinkedTokenSource(cancel, limit.Token))
            {
                try
                {
                    using var response = await http.SendAsync(request, either.Token).ConfigureAwait(false);
                    status = (int)response.StatusCode;
                    data = await response.Content.ReadAsByteArrayAsync(either.Token).ConfigureAwait(false);
                }
                catch (Exception error)
                {
                    cancel.ThrowIfCancellationRequested();
                    if (attempt < retries && (limit.IsCancellationRequested || IsTransient(error)))
                    {
                        await Task.Delay(TimeSpan.FromMilliseconds(300 * ++attempt), time, cancel).ConfigureAwait(false);
                        continue;
                    }
                    throw new MusicApiException.Network($"{endpoint}: {error.GetType().Name}: {error.Message}");
                }
            }
            cancel.ThrowIfCancellationRequested();
            if (status is >= 200 and <= 299)
            {
                try
                {
                    return Json.Parse(data);
                }
                catch (JsonException)
                {
                    throw new MusicApiException.Unreadable($"{endpoint}: answer is not JSON");
                }
            }
            if (status is 401 or 403) throw new MusicApiException.Unauthorized();
            if (status is >= 500 and <= 599 && attempt < retries)
            {
                await Task.Delay(TimeSpan.FromMilliseconds(300 * ++attempt), time, cancel).ConfigureAwait(false);
                continue;
            }
            throw new MusicApiException.Network($"{endpoint}: HTTP {status}{ServerMessage(data)}");
        }
    }

    private static string ServerMessage(byte[] data)
    {
        try
        {
            return Json.Parse(data).At("error", "message").Text() is { } message ? $" ({message})" : "";
        }
        catch (Exception error) when (error is JsonException or InvalidOperationException)
        {
            return "";
        }
    }

    /// A dropped connection, a timeout or an unreachable host: worth one more try.
    internal static bool IsTransient(Exception error) => error switch
    {
        // Not a network failure: a certificate or handshake problem will not mend in 300 ms.
        HttpRequestException { HttpRequestError: HttpRequestError.SecureConnectionError } => false,
        HttpRequestException
        {
            HttpRequestError: HttpRequestError.ConnectionError or HttpRequestError.NameResolutionError
                or HttpRequestError.ResponseEnded,
        } => true,
        HttpRequestException { InnerException: { } inner } => IsTransient(inner),
        HttpIOException { HttpRequestError: HttpRequestError.ResponseEnded } => true,
        TimeoutException or OperationCanceledException or EndOfStreamException or SocketException => true,
        IOException { InnerException: { } inner } => IsTransient(inner),
        _ => false,
    };

    // Bodies

    private static JsonObject BrowseBody(string browseId) => new() { ["browseId"] = browseId };

    private static JsonObject WatchFlags() => new()
    {
        ["enablePersistentPlaylistPanel"] = true,
        ["isAudioOnly"] = true,
        ["tunerSettingValue"] = "AUTOMIX_SETTING_NORMAL",
    };

    /// The next body for an endpoint. With only a video, YouTube Music's radio for it (ytmusicapi's
    /// get_watch_playlist(videoId, radio=True)).
    internal static JsonObject WatchBody(WatchEndpoint endpoint)
    {
        var body = WatchFlags();
        if (endpoint.VideoId != null) body["videoId"] = endpoint.VideoId;
        if (endpoint.PlaylistId != null)
        {
            body["playlistId"] = Parse.PlaylistId(endpoint.PlaylistId);
            if (endpoint.Params != null) body["params"] = endpoint.Params;
            else if (endpoint.VideoId != null)
            {
                body["watchEndpointMusicSupportedConfigs"] = new JsonObject
                {
                    ["watchEndpointMusicConfig"] = new JsonObject
                    {
                        ["hasPersistentPlaylistPanel"] = true,
                        ["musicVideoType"] = "MUSIC_VIDEO_TYPE_ATV",
                    },
                };
            }
        }
        else if (endpoint.VideoId != null)
        {
            body["playlistId"] = "RDAMVM" + endpoint.VideoId;
            body["params"] = endpoint.Params ?? "wAEB";
        }
        if (endpoint.Index is { } index) body["index"] = index;
        return body;
    }

    internal static string LibraryBrowseId(LibrarySection section) => section switch
    {
        LibrarySection.Playlists => "FEmusic_liked_playlists",
        LibrarySection.Songs => "FEmusic_liked_videos",
        LibrarySection.Albums => "FEmusic_liked_albums",
        LibrarySection.Artists => "FEmusic_library_corpus_track_artists",
        _ => "FEmusic_library_corpus_artists",
    };

    internal static string LikeEndpoint(LikeStatus status) => status switch
    {
        LikeStatus.Like => "like/like",
        LikeStatus.Dislike => "like/dislike",
        _ => "like/removelike",
    };

    /// YouTube Music refuses playlist names and descriptions containing angle brackets; they are left out.
    internal static string PlaylistText(string text) => text.Replace("<", "").Replace(">", "");
}
