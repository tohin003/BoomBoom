namespace BoomBoom.UI;

/// My Top 100: what the listener plays most, the same on all their devices, and kept on this PC once they say so.
public sealed partial class TopSongsPageView : BoomPage
{
    private readonly PageState state = new("top");
    private readonly SongTable table;
    private readonly TextBlock progress = Ui.Secondary("").Id("top.Progress");
    private readonly TextBlock footer = Ui.Secondary("").Id("top.Footer");
    private readonly ToggleSwitch keep = new() { Header = "Keep on this PC" };
    private readonly ToggleSwitch share = new() { Header = "Same list on all my devices" };
    private readonly StackPanel buttons = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private readonly TextBlock empty = Ui.Secondary("Nothing here yet. Play some songs and your top 100 builds itself.").Id("top.Empty");
    private Dictionary<string, Listen> listens = [];
    private IReadOnlyList<Song> songs = [];
    private bool isTelling;

    public TopSongsPageView(UiContext context, Route route) : base(context, route)
    {
        var listening = context.Services.Listening;
        table = new SongTable(context, "top", new SongTableOptions(Ranked: true,
            Fact: song => listens.TryGetValue(song.VideoId, out var listen) ? TopSongsText.Plays(listen.Plays) : "",
            Source: () => ListeningShelves.TopSource, AddToMenu: AddToMenu));
        keep.Id("top.Keep");
        share.Id("top.Share");
        keep.Toggled += (_, _) => { if (!isTelling) listening.KeepsTopDownloaded = keep.IsOn; };
        share.Toggled += (_, _) => { if (!isTelling) listening.SharesTop = share.IsOn; };
        AutomationProperties.SetHelpText(share, "Makes a private playlist in your own YouTube Music account");
        ToolTipService.SetToolTip(share, "Makes a private playlist in your own YouTube Music account");
        buttons.Children.Add(Ui.Pill("Play", Glyphs.Play, () => Play(false), isAccent: true).Id("top.Play"));
        buttons.Children.Add(Ui.Pill("Shuffle", Glyphs.Shuffle, () => Play(true)).Id("top.Shuffle"));
        var head = new StackPanel
        {
            Spacing = 10, Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 8),
            Children = { Ui.Title(ListeningStore.TopTitle).Id("top.Title"), progress, buttons, keep, share },
        };
        footer.TextWrapping = TextWrapping.Wrap;
        footer.Margin = new Thickness(Theme.Margin, 16, Theme.Margin, 16);
        empty.TextWrapping = TextWrapping.Wrap;
        empty.Margin = new Thickness(Theme.Margin, 40, Theme.Margin, 16);
        table.Header = head;
        table.Footer = new StackPanel { Children = { empty, footer } };
        state.Show(table);
        Content = state;
        this.Follow(listening.State, _ => Show());
        this.Follow(context.Downloads.State, _ => Show());
        this.Follow(context.Services.Session.State, _ => Show());
    }

    public override void Shown()
    {
        Context.Services.TopSharing?.LookSoon();
        Show();
    }

    private void Play(bool shuffled) => Context.Actions.PlayList(songs, shuffled, ListeningShelves.TopSource);

    private void AddToMenu(MenuFlyout menu, IReadOnlyList<Song> chosen)
    {
        // A song the listener downloaded themselves stays in the list whatever is kept out.
        var removable = chosen.Where(it => !Context.Downloads.State.Value.Items.Any(d => d.Id == it.VideoId && d.IsStandalone)).ToList();
        if (removable.Count == 0) return;
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Add("Remove from Top 100", Glyphs.Remove, () =>
        {
            foreach (var song in removable) Context.Services.Listening.KeepOut(song.VideoId);
        }, "menu.removeFromTop");
    }

    private void Show()
    {
        var listening = Context.Services.Listening;
        var top = listening.Top;
        var changed = top.Any(it => listens.GetValueOrDefault(it.Id)?.Plays != it.Plays);
        listens = top.DistinctBy(it => it.Id).ToDictionary(it => it.Id);
        IReadOnlyList<Song> now = [.. top.Select(it => it.Song)];
        if (changed || !now.SequenceEqual(songs))
        {
            songs = now;
            table.Show([.. songs]);
        }
        var keeps = listening.KeepsTopDownloaded;
        var line = TopProgress.Of(top, Context.Downloads.State.Value).Line(keeps);
        progress.Text = line ?? "";
        progress.Visibility = line is null ? Visibility.Collapsed : Visibility.Visible;
        isTelling = true;
        keep.IsOn = keeps;
        share.IsOn = listening.SharesTop;
        isTelling = false;
        var sharing = Context.Services.TopSharing;
        share.Visibility = sharing is null ? Visibility.Collapsed : Visibility.Visible;
        footer.Text = TopSongsText.Footer(sharing is null ? null : TopSharing.StatusOf(listening.State.Value, Context.Services.Session.State.Value),
            TimeProvider.System.Now());
        buttons.Visibility = songs.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        empty.Visibility = songs.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }
}
