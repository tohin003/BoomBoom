namespace BoomBoom.UI;

/// The listener's downloads: the space they take, what is still coming, the songs or the albums and playlists, and the
/// ways to remove them. Everything on it is on this PC, so it works signed out and with no connection.
public sealed partial class DownloadsPageView : BoomPage
{
    private const string SortKey = "downloads.sort";

    private readonly PageState state = new("downloads");
    private readonly SongTable table;
    private readonly TextBlock count = Ui.Secondary("").Id("downloads.Count");
    private readonly InfoBar held = new InfoBar
    {
        IsClosable = false, Severity = InfoBarSeverity.Informational, Title = "Downloads are waiting",
        Message = "This connection is metered. They start again on one that is not.",
    }.Id("downloads.Metered");
    private readonly TextBlock pending = Ui.Secondary("").Id("downloads.Pending");
    private readonly StackPanel failed = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private readonly TextBlock failedWords = Ui.Body("");
    private readonly StackPanel play = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private readonly ChipBar views;
    private readonly ComboBox sort = new ComboBox { Header = "Sort by", MinWidth = 180 }.Id("downloads.Sort");
    private readonly TextBlock empty = Ui.Secondary("").Id("downloads.Empty");
    private readonly StackPanel collections = new() { Spacing = 4, Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0) };
    private readonly Button removeAll;
    private readonly Dictionary<string, TextBlock> summaries = [];
    private Dictionary<string, DownloadItem> items = [];
    private IReadOnlyList<Song> shown = [];
    private bool showsCollections;

    public DownloadsPageView(UiContext context, Route route) : base(context, route)
    {
        table = new SongTable(context, "downloads", new SongTableOptions(
            Fact: song => items.TryGetValue(song.VideoId, out var item) ? DownloadsLogic.Fact(item) : "",
            Source: () => DownloadsLogic.Source,
            AddToMenu: (menu, chosen) => DownloadRemovals.AddTo(menu, context, this, chosen),
            Queues: song => items.TryGetValue(song.VideoId, out var item) && item.IsDownloaded));

        var allow = new Button { Content = "Download anyway" }.Id("downloads.Allow");
        allow.Click += async (_, _) =>
        {
            if (await PlaylistDialogs.ConfirmAsync(this, "Download on a metered connection?",
                "A song is about 4 to 10 MB. This stays on until you turn it off in Settings.", "Download anyway"))
                context.Downloads.IsMeteredAllowed = true;
        };
        held.ActionButton = allow;

        var retry = Ui.Pill("Try again", Glyphs.Refresh, context.Downloads.RetryFailed).Id("downloads.Retry");
        failedWords.VerticalAlignment = VerticalAlignment.Center;
        failed.Children.Add(Ui.Glyph(Glyphs.Warning));
        failed.Children.Add(failedWords);
        failed.Children.Add(retry);
        pending.TextWrapping = TextWrapping.Wrap;

        play.Children.Add(Ui.Pill("Play", Glyphs.Play, () => Play(false), isAccent: true).Id("downloads.Play"));
        play.Children.Add(Ui.Pill("Shuffle", Glyphs.Shuffle, () => Play(true)).Id("downloads.Shuffle"));

        views = new ChipBar(chosen =>
        {
            showsCollections = chosen == 1;
            Show();
        });
        foreach (var title in DownloadsLogic.SortTitles) sort.Items.Add(title);
        sort.SelectedIndex = (int)Math.Clamp(context.Services.Storage.GetLong(SortKey) ?? 0, 0, DownloadsLogic.SortTitles.Count - 1);
        AutomationProperties.SetName(sort, "Sort by");
        sort.SelectionChanged += (_, _) =>
        {
            context.Services.Storage.Set(SortKey, sort.SelectedIndex);
            Show();
        };

        removeAll = Ui.Pill("Remove all downloads", Glyphs.Delete, () => _ = DownloadRemovals.AllAsync(context, this)).Id("downloads.RemoveAll");
        removeAll.HorizontalAlignment = HorizontalAlignment.Center;
        removeAll.Margin = new Thickness(Theme.Margin, 20, Theme.Margin, 0);
        empty.TextWrapping = TextWrapping.Wrap;
        empty.Margin = new Thickness(Theme.Margin, 40, Theme.Margin, 16);

        var words = new StackPanel
        {
            Spacing = 10, Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0),
            Children = { Ui.Title("Downloads").Id("downloads.Title"), count, held, pending, failed, play },
        };
        var sorting = new StackPanel { Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0), Children = { sort } };
        table.Header = new StackPanel { Spacing = 10, Margin = new Thickness(0, 0, 0, 8), Children = { words, views, sorting, collections, empty } };
        // A list without rows puts its footer at the foot of the window: only the last button may stand there.
        table.Footer = removeAll;
        state.Show(table);
        Content = state;
        this.Follow(context.Downloads.State, _ => Show());
    }

    private void Play(bool shuffled)
    {
        var sorted = DownloadsLogic.Sorted(Context.Downloads.Items, (DownloadSort)sort.SelectedIndex);
        Context.Actions.PlayList([.. sorted.Where(it => it.IsDownloaded).Select(it => it.Song)], shuffled, DownloadsLogic.Source);
    }

    private void Show()
    {
        var downloads = Context.Downloads.State.Value;
        items = downloads.Items.DistinctBy(it => it.Id).ToDictionary(it => it.Id);
        var any = downloads.Items.Count > 0;

        count.Text = $"{DownloadsLogic.CountLine(downloads)} · {TopProgress.Size(downloads.TotalBytes)} on this PC";
        count.Visibility = Seen(any);
        held.IsOpen = downloads.IsWaitingForUnmetered;
        held.Visibility = Seen(downloads.IsWaitingForUnmetered);
        pending.Text = $"{downloads.PendingCount} still to download. They carry on while BoomBoom is open.";
        pending.Visibility = Seen(downloads.PendingCount > 0 && !downloads.IsWaitingForUnmetered);
        failedWords.Text = $"{downloads.FailedCount} couldn't be downloaded";
        failed.Visibility = Seen(downloads.FailedCount > 0);
        play.Visibility = Seen(downloads.Items.Any(it => it.IsDownloaded));
        views.Show(["Songs", "Albums & playlists"], showsCollections ? 1 : 0);
        views.Visibility = Seen(any);
        sort.Visibility = Seen(any && !showsCollections);
        removeAll.Visibility = Seen(any);

        empty.Text = !any ? "No downloads yet. Choose Download in a song's menu, or on an album or playlist. Downloads stay on this PC until you remove them, and play without a connection."
            : "No albums or playlists. Download a whole album or playlist on its page, and it shows up here.";
        empty.Visibility = Seen(!any || showsCollections && downloads.Collections.Count == 0);

        IReadOnlyList<Song> songs = showsCollections ? []
            : [.. DownloadsLogic.Sorted(downloads.Items, (DownloadSort)sort.SelectedIndex).Select(it => it.Song)];
        // An empty list given again would start the page at its top again.
        if (songs.Count > 0 || shown.Count > 0) table.Show([.. songs]);
        shown = songs;
        ShowCollections(downloads);
    }

    private static Visibility Seen(bool isSeen) => isSeen ? Visibility.Visible : Visibility.Collapsed;

    /// A download arriving only rewrites a row's line: the rows, and with them the keyboard's place, stay.
    private void ShowCollections(DownloadsState downloads)
    {
        IReadOnlyList<DownloadCollection> wanted = showsCollections ? downloads.Collections : [];
        if (!wanted.Select(it => it.Id).SequenceEqual(summaries.Keys))
        {
            summaries.Clear();
            collections.Children.Clear();
            foreach (var collection in wanted) collections.Children.Add(Row(collection));
        }
        foreach (var collection in wanted)
        {
            var songs = collection.SongIds.Select(it => items.GetValueOrDefault(it)).OfType<DownloadItem>().ToList();
            summaries[collection.Id].Text = DownloadsLogic.Summary(songs.Count(it => it.IsDownloaded), songs.Count,
                songs.Sum(it => it.IsDownloaded ? it.Bytes : 0));
        }
    }

    private Grid Row(DownloadCollection collection)
    {
        var cover = new Cover();
        cover.Show(collection.Artwork, 56, Theme.CoverRadius);
        var summary = Ui.Secondary("").Trimmed();
        summaries[collection.Id] = summary;
        var texts = new StackPanel
        {
            VerticalAlignment = VerticalAlignment.Center,
            Children = { Ui.Body(collection.Title).Trimmed(), Ui.Secondary(DownloadsLogic.KindLine(collection)).Trimmed(), summary },
        };
        var inside = new Grid { ColumnSpacing = 12 };
        inside.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        inside.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(texts, 1);
        inside.Children.Add(cover);
        inside.Children.Add(texts);
        var open = new Button
        {
            Style = Theme.Style("BoomPlainButton"), Content = inside, HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(8),
        }.Id("downloads.Collection");
        AutomationProperties.SetName(open, $"{collection.Title}, {DownloadsLogic.KindLine(collection)}");
        open.Click += (_, _) => Context.Navigator.Open(new Route.DownloadedCollection(collection.Id));
        var remove = Ui.Icon(Glyphs.Delete, "Remove download", () => _ = DownloadRemovals.CollectionAsync(Context, this, collection));
        remove.VerticalAlignment = VerticalAlignment.Center;
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(remove, 1);
        row.Children.Add(open);
        row.Children.Add(remove);
        return row;
    }
}
