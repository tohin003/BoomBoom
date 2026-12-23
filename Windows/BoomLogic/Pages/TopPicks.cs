using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>The shelves built on this computer from the listener's own plays: no connection needed.</summary>
public static class ListeningShelves
{
    public const int RecentLimit = 20;
    public const int MostListenedLimit = 10;

    /// <summary>Where a click on these songs says they came from. No endpoint: nothing on a server stands behind them.</summary>
    public static readonly QueueSource MostListenedSource = new(QueueSourceKind.Library, "Library", "Most listened");
    public static readonly QueueSource TopSource = new(QueueSourceKind.Library, "Playlist", ListeningStore.TopTitle);

    /// <summary>The latest songs played, newest first. Null when nothing has been counted.</summary>
    public static Shelf? RecentlyPlayed(IReadOnlyList<Listen> listens) =>
        Make("boom.recent", "Recently played", listens.Where(it => it.Song.IsAvailable).Take(RecentLimit));

    /// <summary>The first of the top list. Null when it is empty.</summary>
    public static Shelf? MostListened(IReadOnlyList<Listen> top) =>
        Make("boom.mostlistened", "Most listened", top.Take(MostListenedLimit));

    private static Shelf? Make(string id, string title, IEnumerable<Listen> listens)
    {
        IReadOnlyList<MusicItem> items = [.. listens.Select(it => new MusicItem.OfSong(it.Song))];
        return items.Count == 0 ? null : new Shelf(id, title, ShelfLayout.Carousel, Items: items);
    }
}

/// <summary>One card of Home's "Top picks".</summary>
/// <param name="Caption">The small line above the card: why it is there.</param>
public abstract record TopPick(string Caption, string Id)
{
    /// <summary>The listener's own most played songs (the first few, for the cover): opens My Top 100.</summary>
    public sealed record MostPlayed(IReadOnlyList<Song> Songs) : TopPick("Your most played", "boom.top")
    {
        public IReadOnlyList<Song> Songs { get; } = ValueList.Of(Songs);

        /// <summary>"Artist, Artist and more": who leads the listener's list.</summary>
        public string ArtistLine
        {
            get
            {
                var shown = string.Join(", ", Songs.Select(it => it.Artists.FirstOrDefault()?.Name).OfType<string>().Distinct().Take(3));
                return shown.Length == 0 ? "Your most played songs" : shown + " and more";
            }
        }
    }

    /// <summary>The leading item of one of the service's shelves.</summary>
    public sealed record Item(string Caption, MusicItem Music) : TopPick(Caption, KeyOf(Music));

    /// <summary>A song is the same card whichever playlist entry it came as.</summary>
    internal static string KeyOf(MusicItem item) => item.AsSong is { } song ? "song:" + song.VideoId : item.Id;
}

public static class TopPicks
{
    public const int Limit = 8;
    /// <summary>How many shelves the row may ask for before it settles for fewer cards.</summary>
    private const int ShelvesToFill = 24;

    /// <summary>
    /// The listener's most played when they have plays, then the first item of each of the feed's shelves in the service's
    /// order, captioned with that shelf's title. An item already in the row gives way to the next one of its shelf; songs
    /// that cannot be played are passed over.
    /// </summary>
    public static IReadOnlyList<TopPick> Choose(IReadOnlyList<Shelf> feed, IReadOnlyList<Listen> top)
    {
        var picks = new List<TopPick>();
        if (top.Count > 0) picks.Add(new TopPick.MostPlayed([.. top.Take(4).Select(it => it.Song)]));
        var seen = new HashSet<string>();
        foreach (var shelf in feed.Where(it => it.Layout is not (ShelfLayout.Text or ShelfLayout.TopResult) && it.Title.Length > 0))
        {
            if (picks.Count >= Limit) break;
            if (shelf.Items.FirstOrDefault(it => it.AsSong?.IsAvailable != false && !seen.Contains(TopPick.KeyOf(it))) is not { } lead) continue;
            seen.Add(TopPick.KeyOf(lead));
            picks.Add(new TopPick.Item(shelf.Title, lead));
        }
        return picks;
    }

    /// <summary>The feed's first part often holds two or three shelves: while the row is short, the next part is wanted.</summary>
    public static bool WantsMore(int picks, HomeState home) =>
        picks < Limit && home.Shelves.Count < ShelvesToFill && home.More is MoreState.Ready;
}
