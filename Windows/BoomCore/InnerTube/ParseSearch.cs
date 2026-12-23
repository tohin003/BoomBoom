using System.Text;
using System.Text.Json;

namespace BoomBoom.Core;

// Search answers: suggestions while typing, the unfiltered results (top result card, then rows by kind) and the
// filtered results (one list that scrolls on).
internal static partial class Parse
{
    // Filters

    /// The params that select a filter (ytmusicapi's get_search_params, spelling correction on).
    public static string SearchParams(SearchFilter filter)
    {
        const string tail = "AWoMEA4QChADEAQQCRAF";
        return filter switch
        {
            SearchFilter.Songs => "EgWKAQII" + tail,
            SearchFilter.Videos => "EgWKAQIQ" + tail,
            SearchFilter.Albums => "EgWKAQIY" + tail,
            SearchFilter.Artists => "EgWKAQIg" + tail,
            SearchFilter.Profiles => "EgWKAQJY" + tail,
            SearchFilter.Podcasts => "EgWKAQJQ" + tail,
            SearchFilter.Episodes => "EgWKAQJI" + tail,
            SearchFilter.FeaturedPlaylists => "EgeKAQQoADgBagwQDhAKEAMQBBAJEAU%3D",
            _ => "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU%3D",
        };
    }

    /// Reads the filter back out of a search params (a base64 protobuf: field 2, field 17, the kind's field).
    public static SearchFilter? SearchFilterOf(string parameters)
    {
        var text = RemovingPercentEncoding(parameters) ?? parameters;
        text = text.Replace('-', '+').Replace('_', '/');
        while (text.Length % 4 != 0) text += "=";
        // FromBase64String skips blanks, which the other apps refuse.
        if (text.Any(char.IsWhiteSpace)) return null;
        var buffer = new byte[text.Length];
        if (!Convert.TryFromBase64String(text, buffer, out int count)) return null;
        var bytes = buffer.AsSpan(0, count);
        // The pair 0x8A 0x01 is field 17 (a length-delimited field); its length byte follows.
        int start = bytes.IndexOf([(byte)0x8A, (byte)0x01]);
        if (start < 0 || start + 2 >= bytes.Length) return null;
        int innerEnd = Math.Min(bytes.Length, start + 3 + bytes[start + 2]);
        if (start + 3 >= innerEnd) return null;
        var inner = bytes[(start + 3)..innerEnd];
        return inner[0] switch
        {
            0x08 => SearchFilter.Songs,
            0x10 => SearchFilter.Videos,
            0x18 => SearchFilter.Albums,
            0x20 => SearchFilter.Artists,
            0x28 => inner.Contains((byte)0x38) ? SearchFilter.FeaturedPlaylists : SearchFilter.CommunityPlaylists,
            0x48 => SearchFilter.Episodes,
            0x50 => SearchFilter.Podcasts,
            0x58 => SearchFilter.Profiles,
            _ => null,
        };
    }

    /// Percent-decoding as the other apps do it: null for a bad % sequence or bytes that are not UTF-8, and + stays a
    /// plus, which base64 needs. (Uri.UnescapeDataString keeps bad sequences instead of refusing them.)
    public static string? RemovingPercentEncoding(string text)
    {
        if (!text.Contains('%')) return text;
        var strict = new UTF8Encoding(false, throwOnInvalidBytes: true);
        var bytes = new List<byte>(text.Length);
        int index = 0;
        while (index < text.Length)
        {
            char character = text[index];
            if (character == '%')
            {
                if (index + 2 >= text.Length || !char.IsAsciiHexDigit(text[index + 1]) || !char.IsAsciiHexDigit(text[index + 2])) return null;
                bytes.Add(Convert.ToByte(text.Substring(index + 1, 2), 16));
                index += 3;
            }
            else
            {
                // A surrogate pair is encoded as one character, not as two broken halves.
                int width = char.IsHighSurrogate(character) && index + 1 < text.Length ? 2 : 1;
                bytes.AddRange(Encoding.UTF8.GetBytes(text.Substring(index, width)));
                index += width;
            }
        }
        try { return strict.GetString(bytes.ToArray()); }
        catch (ArgumentException) { return null; }
    }

    // Results

    public static JsonElement SearchSectionList(JsonElement response)
    {
        var tabbed = response.At("contents", "tabbedSearchResultsRenderer", "tabs").Array();
        if (tabbed.Count == 0) return response.At("contents", "sectionListRenderer");
        var tab = tabbed.FirstOrDefault(entry => entry.At("tabRenderer", "selected").Bool() == true);
        if (!tab.Exists()) tab = tabbed[0];
        return tab.At("tabRenderer", "content", "sectionListRenderer");
    }

    public static SearchResults SearchResultsOf(JsonElement response, string query, SearchFilter? filter)
    {
        var list = SearchSectionList(response);
        string? corrected = null, token = null;
        var resultShelves = new List<Shelf>();
        var flat = new List<(SearchFilter Group, MusicItem Item)>();

        var sections = list.At("contents").Array();
        for (int index = 0; index < sections.Count; index++)
        {
            if (sections[index].SoleEntry() is not var (key, body)) continue;
            switch (key)
            {
                case "musicCardShelfRenderer":
                    if (TopResultShelf(body, index) is { } top) resultShelves.Add(top);
                    break;
                case "musicShelfRenderer":
                    if (ListShelf(body, index) is not { } shelf) continue;
                    shelf = shelf with { MoreFilter = shelf.MoreFilter ?? filter };
                    if (filter is { } chosen)
                    {
                        if (shelf.Title.Length == 0) shelf = shelf with { Title = chosen.Title() };
                        token ??= shelf.Continuation;
                    }
                    else shelf = shelf with { Continuation = null };
                    resultShelves.Add(shelf);
                    break;
                case "itemSectionRenderer":
                    foreach (var inner in body.At("contents").Array())
                    {
                        var text = inner.At("showingResultsForRenderer", "correctedQueryEndpoint", "searchEndpoint", "query").Text()
                            ?? inner.At("showingResultsForRenderer", "correctedQuery").RunsText()
                            ?? inner.At("didYouMeanRenderer", "correctedQueryEndpoint", "searchEndpoint", "query").Text()
                            ?? inner.At("didYouMeanRenderer", "correctedQuery").RunsText();
                        if (text != null) corrected = text;
                        var row = inner.At("musicResponsiveListItemRenderer");
                        if (row.Exists() && ResponsiveItem(row, typeWordFirst: filter == null) is { } item)
                        {
                            flat.Add((filter ?? SearchGroup(item, row), item));
                        }
                        token ??= ContinuationItemToken(inner);
                    }
                    break;
            }
        }

        // The flat layout (one row per section, no headers): one shelf per kind, in order of first appearance.
        foreach (var group in flat.GroupBy(entry => entry.Group, entry => entry.Item))
        {
            resultShelves.Add(new Shelf(
                Id: "search:" + group.Key.RawValue(),
                Title: group.Key.Title(),
                Layout: ShelfLayout.List,
                Items: group.ToList(),
                MoreFilter: group.Key));
        }
        if (filter != null) token ??= Continuation(list);
        return new SearchResults(
            Query: query,
            CorrectedQuery: corrected,
            Filter: filter,
            Shelves: resultShelves,
            Continuation: filter == null ? null : token);
    }

    /// Which "Show all" filter a result row belongs to.
    public static SearchFilter SearchGroup(MusicItem item, JsonElement row)
    {
        switch (item)
        {
            case MusicItem.OfSong song:
                return song.Song.Kind switch
                {
                    SongKind.Video => SearchFilter.Videos,
                    SongKind.Episode => SearchFilter.Episodes,
                    _ => SearchFilter.Songs,
                };
            case MusicItem.OfAlbum:
                return SearchFilter.Albums;
            case MusicItem.OfArtist:
                var pageType = row.At("navigationEndpoint", "browseEndpoint", "browseEndpointContextSupportedConfigs",
                    "browseEndpointContextMusicConfig", "pageType").Str();
                return pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL" ? SearchFilter.Profiles : SearchFilter.Artists;
            default:
                var browseId = row.At("navigationEndpoint", "browseEndpoint", "browseId").Str() ?? "";
                if (browseId.StartsWith("MPSP", StringComparison.Ordinal)) return SearchFilter.Podcasts;
                return item.AsPlaylist!.Id.StartsWith("RDCLAK", StringComparison.Ordinal)
                    ? SearchFilter.FeaturedPlaylists
                    : SearchFilter.CommunityPlaylists;
        }
    }

    /// The big "Top result" card: its item first, then the rows under it.
    public static Shelf? TopResultShelf(JsonElement card, int index)
    {
        var cardItems = new List<MusicItem>();
        var top = TopResultItem(card);
        if (top != null) cardItems.Add(top);
        // Under an artist's card the songs' own lines leave the artist out ("Song • 5:55"): it is the card's.
        var cardArtist = top?.AsArtist is { } artist ? new ArtistRef(artist.Name, artist.Id) : null;
        foreach (var wrapper in card.At("contents").Array())
        {
            if (Item(wrapper) is not { } found) continue;
            if (cardArtist != null && found.AsSong is { Artists.Count: 0 } song)
            {
                found = new MusicItem.OfSong(song with { Artists = [cardArtist] });
            }
            cardItems.Add(found);
        }
        if (cardItems.Count == 0) return null;
        var title = card.At("header", "musicCardShelfHeaderBasicRenderer", "title").RunsText() ?? "Top result";
        return new Shelf(Id: $"{index}:top", Title: title, Layout: ShelfLayout.TopResult, Items: cardItems);
    }

    public static MusicItem? TopResultItem(JsonElement card)
    {
        if (card.At("title").RunsText() is not { } title) return null;
        var titleNavigation = card.At("title", "runs", 0, "navigationEndpoint");
        var subtitleRuns = card.At("subtitle").Runs();
        var artwork = ArtworkOf(card);
        // The card's line always starts with the kind ("Video • Coldplay • 1.3B views").
        var info = SongInfoOf(subtitleRuns, skipTypeSpec: true, anyTypeWord: true);

        var browse = BrowseEndpointIn(titleNavigation) ?? BrowseEndpointIn(card.At("onTap"));
        switch (browse?.PageType)
        {
            case PageType.Artist or PageType.UserChannel:
                IEnumerable<JsonElement> runs = subtitleRuns;
                if (subtitleRuns.Count > 2 && subtitleRuns[1].At("text").Str() == DotSeparator) runs = runs.Skip(2);
                var detail = string.Concat(runs.Select(run => run.At("text").Str()));
                return new MusicItem.OfArtist(new ArtistItem(browse.BrowseId, title, artwork, detail.Length > 0 ? detail : null));
            case PageType.Album:
                var albumPlaylistId = card.At("buttons").Array()
                    .Select(button => WatchEndpointIn(button.At("buttonRenderer", "command"))?.PlaylistId)
                    .FirstOrDefault(id => id != null);
                return new MusicItem.OfAlbum(new AlbumItem(
                    Id: browse.BrowseId,
                    PlaylistId: albumPlaylistId,
                    Title: title,
                    Artists: info.Artists,
                    Year: info.Year,
                    TypeText: info.TypeText,
                    Artwork: artwork,
                    IsExplicit: IsExplicit(card)));
            case PageType.Playlist or PageType.Podcast:
                return new MusicItem.OfPlaylist(
                    new PlaylistItem(PlaylistId(browse.BrowseId), title, card.At("subtitle").RunsText(), artwork));
        }
        var watch = titleNavigation.At("watchEndpoint").Exists() ? titleNavigation : card.At("onTap");
        var videoId = watch.At("watchEndpoint", "videoId").Text() ?? PlayNavigation(card).At("watchEndpoint", "videoId").Text();
        if (videoId == null) return null;
        var kind = SongKindOf(MusicVideoType(watch), artwork);
        if (MusicVideoType(watch) == null && info.TypeText?.ToLowerInvariant() == "video") kind = SongKind.Video;
        var menu = MenuInfoOf(card);
        return new MusicItem.OfSong(new Song(
            VideoId: videoId,
            Title: title,
            Artists: info.Artists,
            Album: info.Album,
            Duration: info.Duration,
            Artwork: artwork,
            IsExplicit: IsExplicit(card),
            Kind: kind,
            PlaysText: info.CountText,
            LikeStatus: menu.LikeStatus,
            LibraryTokens: menu.LibraryTokens));
    }

    public static SongsOrItemsContinuation? SearchContinuation(JsonElement response)
    {
        if (ContinuationPage(response) is not { } page) return null;
        var rows = new List<MusicItem>();
        foreach (var wrapper in page.Items)
        {
            if (Item(wrapper) is { } parsed) rows.Add(parsed);
            // Newer answers wrap each row in its own item section.
            else rows.AddRange(wrapper.At("itemSectionRenderer", "contents").Array().Select(Item).OfType<MusicItem>());
        }
        var token = page.Token;
        if (token == null && page.Items.Count > 0)
        {
            var nested = page.Items[^1].At("itemSectionRenderer", "contents").Array();
            if (nested.Count > 0) token = ContinuationItemToken(nested[^1]);
        }
        return new SongsOrItemsContinuation(rows, token);
    }

    // Suggestions

    public static IReadOnlyList<SearchSuggestion> SearchSuggestions(JsonElement response)
    {
        var queries = new List<SearchSuggestion>();
        var items = new List<SearchSuggestion>();
        foreach (var section in response.At("contents").Array())
        {
            foreach (var entry in section.At("searchSuggestionsSectionRenderer", "contents").Array())
            {
                var history = entry.At("historySuggestionRenderer");
                var plain = entry.At("searchSuggestionRenderer");
                if (history.Exists() || plain.Exists())
                {
                    var renderer = history.Exists() ? history : plain;
                    var runs = new List<SuggestedQuery.Run>();
                    foreach (var run in renderer.At("suggestion").Runs())
                    {
                        if (run.At("text").Text() is { } part) runs.Add(new SuggestedQuery.Run(part, run.At("bold").Bool() ?? false));
                    }
                    var text = renderer.At("navigationEndpoint", "searchEndpoint", "query").Text()
                        ?? renderer.At("suggestion").RunsText();
                    if (text == null) continue;
                    queries.Add(new SearchSuggestion.Query(SuggestedQuery.Of(text, runs, isFromHistory: history.Exists())));
                }
                else if (Item(entry) is { } item) items.Add(new SearchSuggestion.Item(item));
            }
        }
        queries.AddRange(items);
        return ValueList.Of(queries);
    }
}
