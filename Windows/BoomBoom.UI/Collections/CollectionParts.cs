namespace BoomBoom.UI;

/// The top of an album's or a playlist's page: cover, title, who and how much, the words about it, and the buttons.
internal sealed partial class CollectionHeader : Grid
{
    private readonly Cover cover = new();
    private readonly TextBlock title;
    private readonly StackPanel who = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private readonly TextBlock stats = Ui.Secondary("").Trimmed(lines: 2);
    private readonly TextBlock about = Ui.Secondary("").Trimmed(lines: 3);
    private readonly TextBlock status = Ui.Secondary("").Trimmed();
    private Artwork? artwork;
    private double side;

    public CollectionHeader(string name)
    {
        Padding = new Thickness(Theme.Margin, 0, Theme.Margin, 12);
        ColumnSpacing = 16;
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition());
        title = Ui.Title("").Trimmed(lines: 2).Id($"{name}.Title");
        status.Id($"{name}.Status");
        status.Visibility = Visibility.Collapsed;
        cover.VerticalAlignment = VerticalAlignment.Top;
        var words = new StackPanel { Spacing = 6, VerticalAlignment = VerticalAlignment.Top, Children = { title, who, stats, about, Buttons, status } };
        SetColumn(words, 1);
        Children.Add(cover);
        Children.Add(words);
        SizeChanged += (_, change) => Draw(change.NewSize.Width >= 700 ? 200 : 140);
    }

    public StackPanel Buttons { get; } = new() { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 6, 0, 0) };

    public void Show(Artwork art, string name, IReadOnlyList<(string Text, Action? Open)> people, string? facts, string? description)
    {
        artwork = art;
        title.Text = name;
        who.Children.Clear();
        foreach (var (text, open) in people)
        {
            if (open is null) who.Children.Add(Ui.Body(text));
            else
            {
                var link = new HyperlinkButton { Content = text, Padding = new Thickness(0) };
                AutomationProperties.SetName(link, text);
                link.Click += (_, _) => open();
                who.Children.Add(link);
            }
        }
        stats.Text = facts ?? "";
        about.Text = description ?? "";
        about.Visibility = about.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        side = 0;
        Draw(ActualWidth >= 700 ? 200 : 140);
    }

    public void Say(string? line)
    {
        status.Text = line ?? "";
        status.Visibility = status.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void Draw(double wanted)
    {
        if (artwork is null || wanted == side) return;
        side = wanted;
        cover.Show(artwork, side, Theme.CardRadius);
    }
}

/// An album's or a playlist's button for keeping all of it on this PC: it follows where the download stands.
internal sealed partial class CollectionDownloadButton : Button
{
    private readonly UiContext context;
    private readonly CollectionKind kind;
    private readonly string id;
    private readonly Func<DownloadCollector.Seed?> seed;
    private readonly Action<string?> say;

    public CollectionDownloadButton(UiContext context, string name, CollectionKind kind, string id, Func<DownloadCollector.Seed?> seed, Action<string?> say)
    {
        (this.context, this.kind, this.id, this.seed, this.say) = (context, kind, id, seed, say);
        this.Id($"{name}.Download");
        Style = Theme.Style("BoomPlainButton");
        Width = Height = 32;
        Click += (_, _) => Press();
        this.Follow(context.Downloads.State, _ => Tell());
        this.Follow(context.Collector.Collecting, _ => Tell());
    }

    private string Key => DownloadCollector.Key(id);
    private bool IsKept => context.Downloads.Collections.Any(it => it.Id == Key);

    private void Tell()
    {
        var collecting = context.Collector.Collecting.Value.TryGetValue(Key, out var found);
        var (glyph, name) = collecting ? (Glyphs.Close, "Stop downloading")
            : IsKept ? (Glyphs.Downloaded, "Remove download") : (Glyphs.Download, "Download");
        Content = Ui.Glyph(glyph);
        this.Named(name);
        string? line = null;
        if (collecting) line = found > 0 ? $"Collecting the list… {Songs(found)}" : "Collecting the list…";
        else if (IsKept)
        {
            var songs = context.Downloads.State.Value.SongsOf(Key);
            var done = songs.Count(it => it.IsDownloaded);
            line = done == songs.Count ? $"Downloaded · {Songs(songs.Count)}" : $"Downloading {done} of {songs.Count}";
        }
        say(line);
    }

    private static string Songs(int count) => count == 1 ? "1 song" : $"{count} songs";

    private void Press()
    {
        if (context.Collector.IsCollecting(id)) context.Collector.Cancel(id);
        else if (IsKept) _ = AskAsync();
        else context.Collector.Download(kind, id, seed());
    }

    private async Task AskAsync()
    {
        if (await PlaylistDialogs.ConfirmAsync(this, "Remove from downloads?",
            "Songs you also downloaded on their own stay.", "Remove")) context.Downloads.RemoveCollection(Key);
    }
}
