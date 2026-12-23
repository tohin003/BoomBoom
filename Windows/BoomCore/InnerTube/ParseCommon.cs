using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace BoomBoom.Core;

/// Readers for the small pieces every InnerTube renderer is built from: pictures, links, text runs, menus,
/// continuation tokens. Everything here is forgiving: a missing piece gives null, never an error.
internal static partial class Parse
{
    public const string DotSeparator = " • ";

    [GeneratedRegex(@"^[A-Za-z][A-Za-z0-9+.\-]*:")]
    private static partial Regex UrlScheme();

    // Pictures

    /// A {"thumbnails": [...]} list as Artwork.
    public static Artwork ArtworkList(JsonElement list)
    {
        var thumbnails = new List<Thumbnail>();
        foreach (var entry in list.At("thumbnails").Array())
        {
            if (entry.At("url").Text() is not { } text) continue;
            if (text.StartsWith("//", StringComparison.Ordinal)) text = "https:" + text;
            if (!UrlScheme().IsMatch(text)) continue;
            thumbnails.Add(new Thumbnail(text, entry.At("width").Int() ?? 0, entry.At("height").Int() ?? 0));
        }
        return new Artwork(thumbnails);
    }

    /// The picture of a renderer, wherever this kind of renderer keeps it.
    public static Artwork ArtworkOf(JsonElement renderer)
    {
        JsonElement[] candidates =
        [
            renderer.At("thumbnail", "musicThumbnailRenderer", "thumbnail"),
            renderer.At("thumbnailRenderer", "musicThumbnailRenderer", "thumbnail"),
            renderer.At("thumbnail", "croppedSquareThumbnailRenderer", "thumbnail"),
            renderer.At("thumbnailRenderer", "croppedSquareThumbnailRenderer", "thumbnail"),
            renderer.At("foregroundThumbnail", "musicThumbnailRenderer", "thumbnail"),
            renderer.At("thumbnail"),
        ];
        foreach (var candidate in candidates)
        {
            var artwork = ArtworkList(candidate);
            if (!artwork.IsEmpty) return artwork;
        }
        return Artwork.Empty;
    }

    // Links

    public static PageType PageTypeOf(string? raw, string browseId) => raw switch
    {
        "MUSIC_PAGE_TYPE_ALBUM" or "MUSIC_PAGE_TYPE_AUDIOBOOK" => PageType.Album,
        "MUSIC_PAGE_TYPE_ARTIST" or "MUSIC_PAGE_TYPE_LIBRARY_ARTIST" => PageType.Artist,
        "MUSIC_PAGE_TYPE_USER_CHANNEL" => PageType.UserChannel,
        "MUSIC_PAGE_TYPE_PLAYLIST" => PageType.Playlist,
        "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE" => PageType.Podcast,
        null when browseId.StartsWith("MPRE", StringComparison.Ordinal) => PageType.Album,
        null when browseId.StartsWith("MPSP", StringComparison.Ordinal) => PageType.Podcast,
        null when browseId.StartsWith("VL", StringComparison.Ordinal) => PageType.Playlist,
        null when browseId.StartsWith("UC", StringComparison.Ordinal) => PageType.Artist,
        _ => PageType.Generic,
    };

    /// A browseEndpoint node. BrowseId stays exactly as YouTube Music links it: VL… for playlists, MPREb_… for
    /// albums, UC… for artists.
    public static BrowseEndpoint? BrowseEndpointOf(JsonElement node)
    {
        if (node.At("browseId").Text() is not { } browseId) return null;
        var rawType = node.At("browseEndpointContextSupportedConfigs", "browseEndpointContextMusicConfig", "pageType").Text();
        return new BrowseEndpoint(browseId, node.At("params").Text(), PageTypeOf(rawType, browseId));
    }

    /// Where a shelf's "More" button leads. A channel link with params opens one section of the channel ("Live
    /// performances", "Playlists by …"), not the artist page, so it is typed Generic and opened with browse.
    public static BrowseEndpoint? MoreEndpoint(JsonElement navigation)
    {
        if (BrowseEndpointIn(navigation) is not { } endpoint) return null;
        if (endpoint.Params != null && endpoint.PageType is PageType.Artist or PageType.UserChannel)
        {
            return endpoint with { PageType = PageType.Generic };
        }
        return endpoint;
    }

    /// The browseEndpoint inside a navigation endpoint or command.
    public static BrowseEndpoint? BrowseEndpointIn(JsonElement navigation) => BrowseEndpointOf(navigation.At("browseEndpoint"));

    /// A watchEndpoint or watchPlaylistEndpoint node.
    public static WatchEndpoint? WatchEndpointOf(JsonElement node)
    {
        var videoId = node.At("videoId").Text();
        var playlistId = node.At("playlistId").Text();
        if (videoId == null && playlistId == null) return null;
        return new WatchEndpoint(videoId, playlistId, node.At("params").Text(), node.At("index").Int());
    }

    /// The watch endpoint inside a navigation endpoint or command (either kind).
    public static WatchEndpoint? WatchEndpointIn(JsonElement navigation) =>
        WatchEndpointOf(navigation.At("watchEndpoint")) ?? WatchEndpointOf(navigation.At("watchPlaylistEndpoint"));

    public static string? MusicVideoType(JsonElement navigation) => navigation
        .At("watchEndpoint", "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType").Text();

    /// The play button's endpoint on a list row or card (overlay / thumbnailOverlay).
    public static JsonElement PlayNavigation(JsonElement renderer)
    {
        foreach (var key in (string[])["overlay", "thumbnailOverlay"])
        {
            var endpoint = renderer.At(key, "musicItemThumbnailOverlayRenderer", "content", "musicPlayButtonRenderer",
                "playNavigationEndpoint");
            if (endpoint.Exists()) return endpoint;
        }
        return default;
    }

    public static SongKind SongKindOf(string? videoType, Artwork artwork) => videoType switch
    {
        "MUSIC_VIDEO_TYPE_ATV" or "MUSIC_VIDEO_TYPE_PRIVATELY_OWNED_TRACK" => SongKind.Song,
        "MUSIC_VIDEO_TYPE_PODCAST_EPISODE" => SongKind.Episode,
        null => artwork.AspectRatio > 1.2 ? SongKind.Video : SongKind.Song,
        _ => SongKind.Video,
    };

    /// The playlist id behind a playlist browse id (VLPL… → PL…, MPSPPL… → PL…).
    public static string PlaylistId(string fromBrowseId)
    {
        if (fromBrowseId.StartsWith("VL", StringComparison.Ordinal)) return fromBrowseId[2..];
        if (fromBrowseId.StartsWith("MPSP", StringComparison.Ordinal)) return fromBrowseId[4..];
        return fromBrowseId;
    }

    /// The browse id of a playlist page from either form callers hold: the browse id an endpoint carries (VLPL…), a
    /// bare playlist id (PL…, LM), or a podcast's (MPSPPL…).
    public static string PlaylistBrowseId(string id) => "VL" + PlaylistId(id);

    /// The browse id of an artist page: the channel (UC…), also when given a library artist's MPLAUC….
    public static string ArtistBrowseId(string id) => id.StartsWith("MPLAUC", StringComparison.Ordinal) ? id[4..] : id;

    // Badges and text

    public static bool IsExplicit(JsonElement renderer)
    {
        foreach (var key in (string[])["badges", "subtitleBadges", "subtitleBadge"])
        {
            foreach (var badge in renderer.At(key).Array())
            {
                if (badge.At("musicInlineBadgeRenderer", "icon", "iconType").Str() == "MUSIC_EXPLICIT_BADGE") return true;
            }
        }
        return false;
    }

    /// Seconds from "3:45", "1:02:03", or the podcast forms "1 hr 40 min", "52 min", "45 sec".
    public static double? DurationOf(string? text)
    {
        if (text?.Trim() is not { Length: > 0 } trimmed) return null;
        if (IsDurationText(trimmed))
        {
            return trimmed.Split(':').Aggregate(0.0, (total, part) => total * 60 + (Json.ParseDecimal(part) ?? 0));
        }
        var words = trimmed.ToLowerInvariant().Split(' ', StringSplitOptions.RemoveEmptyEntries);
        double sum = 0;
        bool matched = false;
        int index = 0;
        while (index + 1 < words.Length)
        {
            if (Json.ParseDecimal(words[index]) is not { } value)
            {
                index++;
                continue;
            }
            var unit = words[index + 1];
            double? seconds =
                unit.StartsWith("hr", StringComparison.Ordinal) || unit.StartsWith("hour", StringComparison.Ordinal) ? 3600 :
                unit.StartsWith("min", StringComparison.Ordinal) ? 60 :
                unit.StartsWith("sec", StringComparison.Ordinal) ? 1 : null;
            if (seconds != null)
            {
                sum += value * seconds.Value;
                matched = true;
            }
            index += 2;
        }
        return matched ? sum : null;
    }

    public static bool IsDurationText(string text)
    {
        var parts = text.Split(':');
        return parts.Length is 2 or 3 && parts.All(part => part.Length > 0 && part.All(char.IsAsciiDigit));
    }

    public static bool IsYearText(string text) => text.Length == 4 && text.All(char.IsAsciiDigit);

    /// "1.7B plays", "716M views", "58 views", "3406万回視聴": a count followed by a word.
    public static bool IsCountText(string text)
    {
        if (text.Length == 0 || !char.IsAsciiDigit(text[0])) return false;
        if (IsDurationText(text) || IsYearText(text)) return false;
        // A bare token like "2Pac" is a name, not a count.
        return text.Contains(' ') || text.Contains('\u00a0') || !text.All(char.IsAscii);
    }

    public static bool IsSeparator(JsonElement run)
    {
        if (run.At("navigationEndpoint").Exists()) return false;
        if (run.At("text").Str() is not { } text) return false;
        return TrimInline(text) is "•" or "&" or "," or "·" || text is ", " or " & " or " and " or " x ";
    }

    // The "Artist • Album • 3:45" line

    public sealed record SongInfo(
        IReadOnlyList<ArtistRef> Artists,
        AlbumRef? Album = null,
        double? Duration = null,
        string? Year = null,
        string? CountText = null,
        // The leading type word that was skipped ("Song", "Video", "Album", "Single").
        string? TypeText = null);

    /// The words YouTube Music (in English) puts first on a result line: "Song • Oasis", "Single • Oasis • 1995".
    public static readonly IReadOnlySet<string> TypeWords = new HashSet<string>(StringComparer.Ordinal)
    {
        "song", "video", "album", "single", "ep", "artist", "playlist", "station", "profile", "podcast", "episode",
        "audiobook",
    };

    /// Whether the runs start with a type word and its " • ": an unlinked first run that is not a duration, year or
    /// count. With anyWord (unfiltered search rows, where every line starts with one, in any language) any such
    /// run counts; otherwise only a known English type word, so an artist without a link ("Oasis • 3:45") stays.
    public static bool StartsWithTypeWord(IReadOnlyList<JsonElement> runs, bool anyWord)
    {
        if (runs.Count <= 2 || runs[0].At("navigationEndpoint").Exists() || runs[1].At("text").Str() != DotSeparator) return false;
        if (runs[0].At("text").Text() is not { } first) return false;
        if (IsDurationText(first) || IsYearText(first) || IsCountText(first)) return false;
        return anyWord || TypeWords.Contains(first.ToLowerInvariant());
    }

    /// Reads a subtitle line of runs. Linked runs are artists (UC…) or albums (MPRE…); unlinked runs are a
    /// duration, a year, a play count, or an artist without a page. With skipTypeSpec, a leading type word
    /// ("Song • Oasis") is skipped instead of read as an artist, the way ytmusicapi does it.
    public static SongInfo SongInfoOf(IReadOnlyList<JsonElement> runs, bool skipTypeSpec, bool anyTypeWord = false)
    {
        string? typeText = null, year = null, countText = null;
        var artists = new List<ArtistRef>();
        AlbumRef? album = null;
        double? duration = null;
        IEnumerable<JsonElement> remaining = runs;
        if (skipTypeSpec && StartsWithTypeWord(runs, anyTypeWord))
        {
            typeText = runs[0].At("text").Text();
            remaining = runs.Skip(2);
        }
        foreach (var run in remaining)
        {
            if (run.At("text").Str() is not { } text) continue;
            if (IsSeparator(run) || TrimInline(text).Length == 0) continue;
            var navigation = run.At("navigationEndpoint");
            if (navigation.Exists())
            {
                var browseId = navigation.At("browseEndpoint", "browseId").Text();
                if (browseId != null && (browseId.StartsWith("MPRE", StringComparison.Ordinal) || browseId.Contains("release_detail")))
                {
                    album = new AlbumRef(text, browseId);
                }
                else if (browseId != null && (browseId.StartsWith("MPSP", StringComparison.Ordinal) || browseId.StartsWith("FEmusic", StringComparison.Ordinal)))
                {
                    // A podcast show or a chart link: shown as the "artist" line without a channel.
                    artists.Add(new ArtistRef(text));
                }
                else artists.Add(new ArtistRef(text, browseId));
            }
            else if (IsDurationText(text)) duration = DurationOf(text);
            else if (IsYearText(text)) year = text;
            // "1.3B views • 6.9M likes": the first count is the plays.
            else if (IsCountText(text)) countText ??= text;
            else artists.Add(new ArtistRef(text));
        }
        return new SongInfo(ValueList.Of(artists), album, duration, year, countText, typeText);
    }

    // Menus

    public sealed record MenuInfo(LikeStatus? LikeStatus, LibraryTokens? LibraryTokens, string? SetVideoId, string? RemovedVideoId);

    /// Like status, "Save to library" tokens and the playlist entry id from a row's menu.
    public static MenuInfo MenuInfoOf(JsonElement renderer)
    {
        LikeStatus? likeStatus = null;
        LibraryTokens? libraryTokens = null;
        string? setVideoId = null, removedVideoId = null;
        var menu = renderer.At("menu", "menuRenderer");
        foreach (var button in menu.At("topLevelButtons").Array())
        {
            if (button.At("likeButtonRenderer", "likeStatus").Text() is { } raw) likeStatus = LikeStatuses.FromRawValue(raw);
        }
        foreach (var item in menu.At("items").Array())
        {
            var toggle = item.At("toggleMenuServiceItemRenderer");
            if (toggle.Exists())
            {
                var icon = toggle.At("defaultIcon", "iconType").Str() ?? "";
                bool isToggled = toggle.At("isToggled").Bool() ?? false;
                var defaultToken = toggle.At("defaultServiceEndpoint", "feedbackEndpoint", "feedbackToken").Text();
                var toggledToken = toggle.At("toggledServiceEndpoint", "feedbackEndpoint", "feedbackToken").Text();
                if (icon is "BOOKMARK_BORDER" or "LIBRARY_ADD") libraryTokens = new LibraryTokens(defaultToken, toggledToken, isToggled);
                else if (icon is "BOOKMARK" or "LIBRARY_SAVED" or "LIBRARY_REMOVE") libraryTokens = new LibraryTokens(toggledToken, defaultToken, true);
                // The default action is the opposite of the current state.
                if (likeStatus == null && toggle.At("defaultServiceEndpoint", "likeEndpoint", "status").Text() is { } status)
                {
                    likeStatus = status == "LIKE" ? LikeStatus.Indifferent : LikeStatus.Like;
                }
            }
            var service = item.At("menuServiceItemRenderer", "serviceEndpoint", "playlistEditEndpoint", "actions", 0);
            if (service.At("setVideoId").Text() is { } entryId)
            {
                setVideoId = entryId;
                removedVideoId = service.At("removedVideoId").Text();
            }
        }
        return new MenuInfo(likeStatus, libraryTokens, setVideoId, removedVideoId);
    }

    /// The like state of a header's toggle button (albums, playlists).
    public static LikeStatus? ToggleLikeStatus(IReadOnlyList<JsonElement> buttons)
    {
        foreach (var button in buttons)
        {
            var toggle = button.At("toggleButtonRenderer");
            if (!toggle.Exists()) continue;
            if (toggle.At("defaultServiceEndpoint", "likeEndpoint", "status").Text() is not { } status) continue;
            if (toggle.At("isToggled").Bool() is { } isToggled && toggle.At("toggledServiceEndpoint").Exists())
            {
                return isToggled ? LikeStatus.Like : LikeStatus.Indifferent;
            }
            return status == "LIKE" ? LikeStatus.Indifferent : LikeStatus.Like;
        }
        return null;
    }

    // Continuations

    /// The token of a list that scrolls on, in either form YouTube Music uses: the legacy
    /// continuations[0].nextContinuationData.continuation on the container, or a trailing continuationItemRenderer.
    public static string? Continuation(JsonElement container, IReadOnlyList<JsonElement>? items = null)
    {
        if (ContinuationData(container.At("continuations")) is { } token) return token;
        var list = items;
        if (list == null)
        {
            list = container.At("contents").Array();
            if (list.Count == 0) list = container.At("items").Array();
        }
        return list.Count > 0 ? ContinuationItemToken(list[^1]) : null;
    }

    public static string? ContinuationData(JsonElement continuations)
    {
        foreach (var entry in continuations.Array())
        {
            foreach (var key in (string[])["nextContinuationData", "nextRadioContinuationData", "reloadContinuationData"])
            {
                if (entry.At(key, "continuation").Text() is { } token) return token;
            }
        }
        return null;
    }

    public static string? ContinuationItemToken(JsonElement item)
    {
        var renderer = item.At("continuationItemRenderer");
        if (!renderer.Exists()) return null;
        var endpoint = renderer.At("continuationEndpoint");
        if (endpoint.At("continuationCommand", "token").Text() is { } token) return token;
        foreach (var command in endpoint.At("commandExecutorCommand", "commands").Array())
        {
            if (command.At("continuationCommand", "token").Text() is { } nested) return nested;
        }
        return renderer.At("button", "buttonRenderer", "command", "continuationCommand", "token").Text();
    }

    /// Trims spaces and tabs (Foundation's .whitespaces: no line breaks).
    private static string TrimInline(string text)
    {
        int start = 0, end = text.Length;
        while (start < end && IsInlineSpace(text[start])) start++;
        while (end > start && IsInlineSpace(text[end - 1])) end--;
        return text[start..end];
    }

    private static bool IsInlineSpace(char c) => c == '\t' || char.GetUnicodeCategory(c) == UnicodeCategory.SpaceSeparator;
}
