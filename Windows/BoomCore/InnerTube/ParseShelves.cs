using System.Text.Json;

namespace BoomBoom.Core;

// Sections of a page (carousels, lists, grids, text blocks) as Shelf, and whole browse pages as BrowsePage.
internal static partial class Parse
{
    /// What a browse answer lists: the sections, the token they scroll on with and the chips over them.
    public sealed record SectionListParts(IReadOnlyList<JsonElement> Contents, JsonElement Continuations, JsonElement Header);

    /// The rows and next token of a continuation answer. Kind is musicShelfContinuation, gridContinuation,
    /// sectionListContinuation…, or null for the newer form.
    public sealed record ContinuationRows(string? Kind, IReadOnlyList<JsonElement> Items, string? Token);

    /// The section list of a browse answer, in whichever layout it came: single column, two columns, or a bare
    /// sectionListRenderer (related, lyrics).
    ///
    /// A two-column page has a list in its tab and another in secondaryContents. Albums and playlists keep their
    /// header in the first and their tracks in the second; some artist pages keep everything in the first. Both are
    /// read, tab first, as one list (header sections parse to no shelf).
    public static SectionListParts SectionList(JsonElement response)
    {
        var lists = SectionListRenderers(response);
        // The list that scrolls on and the chips over it belong to the main list: the secondary one when present.
        JsonElement Last(string key) => Enumerable.Reverse(lists).Select(list => list.At(key)).FirstOrDefault(value => value.Exists());
        return new SectionListParts(
            lists.SelectMany(list => list.At("contents").Array()).ToList(), Last("continuations"), Last("header"));
    }

    public static bool HasSectionList(JsonElement response) => SectionListRenderers(response).Count > 0;

    private static List<JsonElement> SectionListRenderers(JsonElement response)
    {
        var contents = response.At("contents");
        var lists = new List<JsonElement>();
        foreach (var root in (JsonElement[])[contents.At("singleColumnBrowseResultsRenderer"), contents.At("twoColumnBrowseResultsRenderer")])
        {
            if (!root.Exists()) continue;
            var tabs = root.At("tabs").Array();
            var selected = tabs.FirstOrDefault(tab => tab.At("tabRenderer", "selected").Bool() == true);
            if (!selected.Exists() && tabs.Count > 0) selected = tabs[0];
            var list = selected.At("tabRenderer", "content", "sectionListRenderer");
            if (list.Exists()) lists.Add(list);
        }
        var secondary = contents.At("twoColumnBrowseResultsRenderer", "secondaryContents", "sectionListRenderer");
        if (secondary.Exists()) lists.Add(secondary);
        var bare = contents.At("sectionListRenderer");
        if (bare.Exists()) lists.Add(bare);

        return lists;
    }

    /// The header section of a two-column page (musicResponsiveHeaderRenderer or the editable variant).
    public static JsonElement TwoColumnHeader(JsonElement response) =>
        response.At("contents", "twoColumnBrowseResultsRenderer", "tabs", 0, "tabRenderer", "content",
            "sectionListRenderer", "contents", 0);

    // Pages

    public static BrowsePage BrowsePageOf(JsonElement response)
    {
        var list = SectionList(response);
        var shelves = Shelves(list.Contents);
        var chips = Chips(list.Header);
        // Navigation-button grids (Explore's top row, mood tiles) become chips.
        foreach (var section in list.Contents) chips.AddRange(NavigationChips(section));
        if (shelves.Count == 0 && chips.Count == 0)
        {
            // Some pages put one grid or shelf straight in the tab content. That content is a single object (the
            // grid or shelf itself), not a list of sections.
            var content = response.At("contents", "singleColumnBrowseResultsRenderer", "tabs", 0, "tabRenderer", "content");
            if (content.Exists()) shelves = Shelves([content]);
        }
        // A page of one list that scrolls on (a library tab) keeps its token on the shelf; screens load more of a
        // page through the page's token, so it is offered there too.
        var shelfToken = shelves.Count == 1 ? shelves[0].Continuation : null;
        var token = ContinuationData(list.Continuations)
            ?? (list.Contents.Count > 0 ? ContinuationItemToken(list.Contents[^1]) : null);
        return new BrowsePage(Title: PageTitle(response), Chips: chips, Shelves: shelves, Continuation: token ?? shelfToken);
    }

    public static string? PageTitle(JsonElement response)
    {
        var header = response.At("header");
        foreach (var key in (string[])[
            "musicHeaderRenderer", "musicImmersiveHeaderRenderer", "musicDetailHeaderRenderer",
            "musicVisualHeaderRenderer", "musicEditablePlaylistDetailHeaderRenderer"])
        {
            if (header.At(key, "title").RunsText() is { } title) return title;
        }
        return header.At("musicEditablePlaylistDetailHeaderRenderer", "header", "musicDetailHeaderRenderer", "title").RunsText()
            ?? TwoColumnHeader(response).At("musicResponsiveHeaderRenderer", "title").RunsText();
    }

    /// The filter pills over Home (chipCloudRenderer).
    public static List<Chip> Chips(JsonElement header)
    {
        var chips = new List<Chip>();
        foreach (var wrapper in header.At("chipCloudRenderer", "chips").Array())
        {
            var chip = wrapper.At("chipCloudChipRenderer");
            if (chip.At("text").RunsText() is not { } title) continue;
            chips.Add(new Chip(title, BrowseEndpointIn(chip.At("navigationEndpoint")), chip.At("isSelected").Bool() ?? false));
        }
        return chips;
    }

    /// Tiles of a grid or carousel of musicNavigationButtonRenderer (moods, genres, Explore's buttons).
    public static List<Chip> NavigationChips(JsonElement section)
    {
        if (section.SoleEntry() is not var (_, body)) return [];
        var items = body.At("items").Array();
        if (items.Count == 0) items = body.At("contents").Array();
        return items.Select(item => NavigationChip(item.At("musicNavigationButtonRenderer"))).OfType<Chip>().ToList();
    }

    public static Chip? NavigationChip(JsonElement button)
    {
        if (!button.Exists() || button.At("buttonText").RunsText() is not { } title) return null;
        // An ARGB number such as 4294940672 (0xFFFF9800); only the RGB part is kept. Anything that is not a whole
        // number from 0 to 2^64 (a negative, an absurdly big one) is no colour.
        int? color = null;
        if (button.At("solid", "leftStripeColor").Double() is { } value)
        {
            double rounded = Math.Round(value, MidpointRounding.AwayFromZero);
            if (rounded >= 0 && rounded < 18446744073709551616.0) color = (int)((ulong)rounded & 0xFFFFFF);
        }
        return new Chip(title, BrowseEndpointIn(button.At("clickCommand")), ColorHex: color);
    }

    // Shelves

    public static List<Shelf> Shelves(IReadOnlyList<JsonElement> sections)
    {
        var result = new List<Shelf>();
        for (int index = 0; index < sections.Count; index++) result.AddRange(Shelves(sections[index], index));
        // Keep ids unique even when two shelves share a title.
        var seen = new Dictionary<string, int>(StringComparer.Ordinal);
        for (int index = 0; index < result.Count; index++)
        {
            var id = result[index].Id;
            int count = seen.GetValueOrDefault(id);
            seen[id] = count + 1;
            if (count > 0) result[index] = result[index] with { Id = $"{id}#{count}" };
        }
        return result;
    }

    public static IEnumerable<Shelf> Shelves(JsonElement section, int index)
    {
        if (section.SoleEntry() is not var (key, body)) return [];
        if (key == "itemSectionRenderer")
        {
            return body.At("contents").Array().SelectMany((inner, offset) => Shelves(inner, index * 100 + offset));
        }
        var shelf = key switch
        {
            "musicCarouselShelfRenderer" or "musicImmersiveCarouselShelfRenderer" => CarouselShelf(body, index),
            "musicShelfRenderer" or "musicPlaylistShelfRenderer" => ListShelf(body, index),
            "gridRenderer" => GridShelf(body, index),
            "musicDescriptionShelfRenderer" => DescriptionShelf(body, index),
            "musicCardShelfRenderer" => TopResultShelf(body, index),
            _ => null,
        };
        return shelf == null ? [] : [shelf];
    }

    public static List<MusicItem> Items(IReadOnlyList<JsonElement> wrappers) => wrappers.Select(Item).OfType<MusicItem>().ToList();

    public static Shelf? CarouselShelf(JsonElement body, int index)
    {
        var contents = body.At("contents").Array();
        var parsed = Items(contents);
        if (parsed.Count == 0) return null;
        var header = body.At("header", "musicCarouselShelfBasicHeaderRenderer");
        if (!header.Exists()) header = body.At("header", "musicImmersiveCarouselShelfBasicHeaderRenderer");
        var headerTitle = header.At("title").RunsText();
        var title = headerTitle ?? header.At("strapline").RunsText() ?? "";
        var headerArtwork = ArtworkOf(header);
        bool isRanked = contents.Any(row => row.At("musicResponsiveListItemRenderer", "customIndexColumn").Exists());
        bool isRows = contents.Any(row => row.At("musicResponsiveListItemRenderer").Exists());
        return new Shelf(
            Id: body.At("shelfId").Text() ?? $"{index}:{title}",
            Title: title,
            Layout: isRanked ? ShelfLayout.Ranked : isRows ? ShelfLayout.Columns : ShelfLayout.Carousel,
            Strapline: headerTitle == null ? null : header.At("strapline").RunsText(),
            HeaderArtwork: headerArtwork.IsEmpty ? null : headerArtwork,
            Items: parsed,
            More: MoreEndpoint(header.At("moreContentButton", "buttonRenderer", "navigationEndpoint"))
                ?? MoreEndpoint(header.At("title", "runs", 0, "navigationEndpoint")),
            Continuation: Continuation(body));
    }

    public static Shelf? ListShelf(JsonElement body, int index)
    {
        var contents = body.At("contents").Array();
        var parsed = Items(contents);
        if (parsed.Count == 0) return null;
        var title = body.At("title").RunsText() ?? body.At("header", "musicShelfHeaderRenderer", "title").RunsText() ?? "";
        bool isRanked = contents.Any(row => row.At("musicResponsiveListItemRenderer", "customIndexColumn").Exists());
        var parameters = body.At("bottomEndpoint", "searchEndpoint", "params").Text();
        return new Shelf(
            Id: $"{index}:{title}",
            Title: title,
            Layout: isRanked ? ShelfLayout.Ranked : ShelfLayout.List,
            Items: parsed,
            More: MoreEndpoint(body.At("bottomEndpoint")) ?? MoreEndpoint(body.At("title", "runs", 0, "navigationEndpoint")),
            MoreFilter: parameters == null ? null : SearchFilterOf(parameters),
            Continuation: Continuation(body, contents));
    }

    public static Shelf? GridShelf(JsonElement body, int index)
    {
        var rows = body.At("items").Array();
        var parsed = Items(rows);
        if (parsed.Count == 0) return null;
        var title = body.At("header", "gridHeaderRenderer", "title").RunsText() ?? "";
        return new Shelf($"{index}:{title}", title, ShelfLayout.Grid, Items: parsed, Continuation: Continuation(body, rows));
    }

    public static Shelf? DescriptionShelf(JsonElement body, int index)
    {
        if (body.At("description").RunsText() is not { } text) return null;
        var title = body.At("header").RunsText() ?? "";
        return new Shelf($"{index}:{title}", title, ShelfLayout.Text, Text: text);
    }

    // Continuations of pages and lists

    public static ContinuationRows? ContinuationPage(JsonElement response)
    {
        if (response.At("continuationContents").SoleEntry() is var (kind, container))
        {
            var rows = container.At("contents").Array();
            if (rows.Count == 0) rows = container.At("items").Array();
            return new ContinuationRows(kind, rows, Continuation(container, rows));
        }
        foreach (var action in response.At("onResponseReceivedActions").Array().Concat(response.At("onResponseReceivedCommands").Array()))
        {
            foreach (var key in (string[])["appendContinuationItemsAction", "reloadContinuationItemsCommand"])
            {
                var rows = action.At(key, "continuationItems").Array();
                if (rows.Count > 0) return new ContinuationRows(null, rows, ContinuationItemToken(rows[^1]));
            }
        }
        return null;
    }

    /// More shelves of a page (Home scrolling on), or more rows of a one-list page as one untitled shelf.
    public static BrowsePage? BrowseContinuation(JsonElement response)
    {
        if (ContinuationPage(response) is not { } page) return null;
        var sections = Shelves(page.Items);
        if (sections.Count > 0 || page.Kind == "sectionListContinuation")
        {
            return new BrowsePage(Shelves: sections, Continuation: page.Token);
        }
        var rows = Items(page.Items);
        if (rows.Count == 0) return new BrowsePage(Continuation: page.Token);
        bool isGrid = page.Kind == "gridContinuation" || page.Items.Any(row => row.At("musicTwoRowItemRenderer").Exists());
        // The id is unique per answer, so a screen appending shelves by id keeps every batch.
        var suffix = page.Token is { } token ? token[Math.Max(0, token.Length - 24)..] : rows.Count.ToString();
        var shelf = new Shelf("more:" + suffix, "", isGrid ? ShelfLayout.Grid : ShelfLayout.List, Items: rows, Continuation: page.Token);
        return new BrowsePage(Shelves: [shelf], Continuation: page.Token);
    }
}
