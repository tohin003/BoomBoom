namespace BoomBoom.UI;

/// One downloaded album or playlist, from this PC alone: its songs in its own order, Play, Shuffle and removing it.
public sealed partial class DownloadedCollectionPageView : BoomPage
{
    private readonly string id;
    private readonly PageState state = new("downloaded");
    private readonly CollectionHeader header = new("downloaded");
    private readonly SongTable table;
    private Dictionary<string, DownloadItem> items = [];
    private string? told;

    public DownloadedCollectionPageView(UiContext context, Route.DownloadedCollection route) : base(context, route)
    {
        id = route.Id;
        table = new SongTable(context, "downloaded", new SongTableOptions(
            Fact: song => items.TryGetValue(song.VideoId, out var item) ? DownloadsLogic.Fact(item) : "",
            Source: () => Collection is { } it ? DownloadsLogic.SourceOf(it) : DownloadsLogic.Source,
            AddToMenu: (menu, chosen) => DownloadRemovals.AddTo(menu, context, this, chosen),
            Queues: song => items.TryGetValue(song.VideoId, out var item) && item.IsDownloaded));
        header.Buttons.Children.Add(Ui.Pill("Play", Glyphs.Play, () => Play(false), isAccent: true).Id("downloaded.Play"));
        header.Buttons.Children.Add(Ui.Pill("Shuffle", Glyphs.Shuffle, () => Play(true)).Id("downloaded.Shuffle"));
        header.Buttons.Children.Add(Ui.Pill("Remove download", Glyphs.Delete, () => _ = RemoveAsync()).Id("downloaded.Remove"));
        table.Header = header;
        Content = state;
        this.Follow(context.Downloads.State, _ => Show());
    }

    private DownloadCollection? Collection => Context.Downloads.Collections.FirstOrDefault(it => it.Id == id);

    private IReadOnlyList<DownloadItem> Songs => Context.Downloads.SongsOf(id);

    private void Play(bool shuffled)
    {
        if (Collection is { } collection)
            Context.Actions.PlayList([.. Songs.Where(it => it.IsDownloaded).Select(it => it.Song)], shuffled, DownloadsLogic.SourceOf(collection));
    }

    private async Task RemoveAsync()
    {
        if (Collection is { } collection && await DownloadRemovals.CollectionAsync(Context, this, collection) && Context.Navigator.CanGoBack)
            Context.Navigator.Back();
    }

    private void Show()
    {
        if (Collection is not { } collection)
        {
            state.Empty("This album or playlist is no longer downloaded.", Glyphs.Download);
            return;
        }
        var songs = Songs;
        items = songs.DistinctBy(it => it.Id).ToDictionary(it => it.Id);
        var summary = DownloadsLogic.Summary(songs.Count(it => it.IsDownloaded), songs.Count, Context.Downloads.BytesOf(id));
        // Only when it says something else: each time draws the cover again.
        if (told != collection.Title + summary)
        {
            told = collection.Title + summary;
            header.Show(collection.Artwork, collection.Title, [(DownloadsLogic.KindLine(collection), null)], summary, null);
        }
        table.Show([.. songs.Select(it => it.Song)]);
        state.Show(table);
    }
}
