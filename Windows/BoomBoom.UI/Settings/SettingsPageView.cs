namespace BoomBoom.UI;

/// Settings: the accounts, playback and sound, downloads and the songs the app keeps by itself, and the app.
public sealed partial class SettingsPageView : BoomPage
{
    private readonly StackPanel accounts = new() { Spacing = 8 };
    private string? switchingTo;

    public SettingsPageView(UiContext context, Route route) : base(context, route)
    {
        var page = new StackPanel
        {
            Spacing = Theme.ShelfSpacing, MaxWidth = 720, HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(Theme.Margin, Theme.Margin, Theme.Margin, BottomRoom),
        };
        (string Title, FrameworkElement View)[] sections =
        [
            ("Account", Section("Account", "settings.Accounts", accounts)),
            ("Playback", Playback()),
            ("Storage", Storage()),
            ("BoomBoom", Application()),
        ];
        // Plain buttons: they only scroll, and a script or a screen reader can press them.
        var jump = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, -16, 0, -12) };
        foreach (var (title, view) in sections)
            jump.Children.Add(Act(title, $"settings.Jump{jump.Children.Count}", () => view.StartBringIntoView(
                new BringIntoViewOptions { VerticalAlignmentRatio = 0, AnimationDesired = Ui.HasAnimations })));
        page.Children.Add(Ui.Title("Settings").Id("settings.Title"));
        page.Children.Add(jump);
        foreach (var (_, view) in sections) page.Children.Add(view);
        Content = new ScrollViewer { Content = page }.Id("settings.List");
        this.Follow(context.Services.Session.State, _ => ShowAccounts());
    }

    public override void Shown() => _ = RefreshCacheAsync();

    private async Task RefreshCacheAsync()
    {
        try
        {
            await Context.Services.Cache.RefreshAsync();
        }
        catch (Exception error)
        {
            Trace.Fault("measuring the song cache", error);
        }
    }

    // Accounts

    private void ShowAccounts()
    {
        var session = Context.Services.Session;
        var state = session.State.Value;
        accounts.Children.Clear();
        if (state.BackendState is BackendState.Failed failed)
            accounts.Children.Add(Row(failed.Message, null, Act("Try again", "settings.TryAgain", session.RetryBackend)));
        foreach (var entry in state.Accounts)
        {
            var name = entry.Account?.Name ?? "Signed-in account";
            var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            if (entry.IsActive)
            {
                var active = Ui.Secondary("Active");
                active.VerticalAlignment = VerticalAlignment.Center;
                controls.Children.Add(active);
            }
            else
            {
                var change = Act(switchingTo == entry.Id ? "Switching…" : "Switch", "settings.Switch", () => _ = SwitchAsync(entry.Id));
                change.IsEnabled = switchingTo is null;
                controls.Children.Add(change);
            }
            controls.Children.Add(Act("Sign out", "settings.SignOut", () => _ = SignOutAsync(entry)));
            var row = Row(name, entry.Account?.Handle, controls);
            if (entry.Account?.Artwork is { } art)
            {
                var picture = new Cover();
                picture.Show(art, 40, 20, true);
                row.ColumnDefinitions.Insert(0, new ColumnDefinition { Width = GridLength.Auto });
                foreach (var child in row.Children.OfType<FrameworkElement>()) Grid.SetColumn(child, Grid.GetColumn(child) + 1);
                row.Children.Add(picture);
            }
            accounts.Children.Add(row);
        }
        if (!state.IsSignedIn)
            accounts.Children.Add(Row("Sign in", "To see your library, likes and playlists",
                Act("Sign in", "settings.SignIn", Context.Navigator.SignIn)));
        else if (state.CanAddAccount)
            accounts.Children.Add(Row("Add another account", $"{state.Accounts.Count} of {state.AccountLimit} accounts used",
                Act("Add", "settings.AddAccount", Context.Shell.ShowSignIn)));
    }

    private async Task SwitchAsync(string id)
    {
        switchingTo = id;
        ShowAccounts();
        try
        {
            await Context.Services.Session.SwitchAccountAsync(id);
        }
        catch (Exception error)
        {
            Trace.Fault("switching the account", error);
            Context.Navigator.Notify("Couldn't switch the account.");
        }
        switchingTo = null;
        ShowAccounts();
    }

    private async Task SignOutAsync(SessionAccount entry)
    {
        var others = Context.Services.Session.Accounts.Count > 1;
        var message = entry.IsActive && others ? "Its library, likes and history are hidden, and BoomBoom switches to your other account."
            : entry.IsActive ? "Your library, likes and history will be hidden until you sign in again."
            : "It is removed from BoomBoom until you add it again.";
        var title = entry.Account is { } account ? $"Sign out of {account.Name}?" : "Sign out of this account?";
        if (!await PlaylistDialogs.ConfirmAsync(this, title, message, "Sign out")) return;
        try
        {
            await Context.Services.Session.SignOutAsync(entry.Id);
        }
        catch (Exception error)
        {
            Trace.Fault("signing out", error);
            Context.Navigator.Notify("Couldn't sign out.");
        }
    }

    // Playback

    private StackPanel Playback()
    {
        var player = Context.Services.Player;
        var equalizer = Context.Services.Equalizer;
        var autoplay = Switch("Autoplay similar songs", "settings.Autoplay", player.IsAutoplayEnabled, on => player.IsAutoplayEnabled = on);
        var loudness = Switch("Loudness normalisation", "settings.Loudness", equalizer.State.Value.Settings.IsLoudnessNormalizationEnabled,
            equalizer.SetLoudnessNormalizationEnabled);
        var sound = Ui.Secondary("");
        sound.TextWrapping = TextWrapping.Wrap;
        var open = Act("Open", "settings.Equalizer", Context.Navigator.OpenEqualizer);
        var equalizerRow = Row("Equaliser and amplifier", "", open);
        var isOn = (TextBlock)((StackPanel)equalizerRow.Children[0]).Children[1];
        var quality = Row("Audio quality", "", null);
        ((StackPanel)quality.Children[0]).Children.RemoveAt(1);
        ((StackPanel)quality.Children[0]).Children.Add(sound);
        quality.Id("settings.Audio");
        this.Follow(equalizer.State, state => isOn.Text = state.Settings.IsEnabled ? "On" : "Off");
        this.Follow(player.State, state => sound.Text = string.Join("\n", new[]
        {
            state.AudioFormat ?? "The best stream on offer for your account is always used.",
            state.AudioOutput is { } output ? "To " + output : "",
        }.Where(it => it.Length > 0)));
        return Section("Playback", "settings.Playback",
            Row("Autoplay similar songs", "When the queue ends, keep playing songs like the last one.", autoplay),
            equalizerRow,
            Row("Loudness normalisation", "Turns down songs that were made louder than the rest.", loudness),
            quality);
    }

    // Downloads and cache

    private StackPanel Storage()
    {
        var downloads = Context.Downloads;
        var cache = Context.Services.Cache;
        var kept = Row("Downloads", "", Act("Open", "settings.Downloads", () => Context.Navigator.Open(new Route.Downloads())));
        var keptWords = (TextBlock)((StackPanel)kept.Children[0]).Children[1];
        var metered = Switch("Download on metered connections", "settings.Metered", downloads.IsMeteredAllowed, on => downloads.IsMeteredAllowed = on);
        var used = Row("Song cache", "", null);
        var usedWords = (TextBlock)((StackPanel)used.Children[0]).Children[1];
        var limit = new ComboBox { MinWidth = 120 }.Id("settings.CacheLimit");
        AutomationProperties.SetName(limit, "Use up to");
        var choices = CacheStore.LimitChoices.Append(cache.LimitBytes).Distinct().Order().ToList();
        foreach (var choice in choices) limit.Items.Add(TopProgress.Size(choice));
        limit.SelectedIndex = choices.IndexOf(cache.LimitBytes);
        limit.SelectionChanged += (_, _) => { if (limit.SelectedIndex >= 0) cache.LimitBytes = choices[limit.SelectedIndex]; };
        var clear = Act("Empty", "settings.ClearCache", () => _ = ClearAsync());
        this.Follow(downloads.State, state =>
        {
            keptWords.Text = $"{DownloadsLogic.Songs(state.Items.Count(it => it.IsDownloaded))} · {TopProgress.Size(state.TotalBytes)}";
            if (metered.IsOn != state.IsMeteredAllowed) metered.IsOn = state.IsMeteredAllowed;
        });
        this.Follow(cache.State, state =>
        {
            usedWords.Text = $"{DownloadsLogic.Songs(state.SongCount)} · {TopProgress.Size(state.UsedBytes)}";
            clear.IsEnabled = state.SongCount > 0 || state.UsedBytes > 0;
        });
        return Section("Storage", "settings.Storage",
            kept,
            Row("Download on metered connections", "Off: downloads wait for a connection that is not metered.", metered),
            used,
            Row("Use up to", "Songs you played or that come next are kept, to start at once and play offline. The oldest go first.", limit),
            Row("Empty the cache", "Downloads are not touched.", clear));
    }

    private async Task ClearAsync()
    {
        if (!await PlaylistDialogs.ConfirmAsync(this, "Empty the song cache?",
            "Songs start a little slower and need a connection until they are played again.", "Empty the cache")) return;
        try
        {
            await Context.Services.Cache.ClearAsync();
        }
        catch (Exception error)
        {
            Trace.Fault("emptying the song cache", error);
            Context.Navigator.Notify("Couldn't empty the cache.");
        }
    }

    // The app

    private StackPanel Application()
    {
        var storage = Context.Services.Storage;
        var rows = new List<UIElement>();
        var theme = Choice("Theme", "settings.Theme", ["Use Windows' setting", "Light", "Dark"], (int)SettingsLogic.Theme(storage), chosen =>
        {
            SettingsLogic.Keep(storage, (ThemeChoice)chosen);
            Context.Theme.Value = UiContext.ElementThemeOf((ThemeChoice)chosen);
        });
        rows.Add(Row("Theme", null, theme));
        if (Context.Shell.CanStayByTheClock)
        {
            var close = Choice("When the window is closed", "settings.Close", ["Keep playing", "Quit BoomBoom"], (int)SettingsLogic.Close(storage),
                chosen => SettingsLogic.Keep(storage, (CloseChoice)chosen));
            rows.Add(Row("When the window is closed", "Keep playing: BoomBoom stays by the clock.", close));
        }
        if (Context.Updates is { } updates) rows.AddRange(Updates(updates));
        rows.Add(Row("Data folder", "Where your songs, downloads and settings are.", Act("Open", "settings.DataFolder", Context.Shell.OpenDataFolder)));
        rows.Add(Row("Diagnostic log", "A short record of what the app did lately. It holds no account details.",
            Act("Show", "settings.Log", Context.Shell.ShowLog)));
        rows.Add(Row("Version " + Context.Shell.Version, "BoomBoom is not affiliated with YouTube or Google.", null).Id("settings.About"));
        return Section("BoomBoom", "settings.App", [.. rows]);
    }

    private IEnumerable<UIElement> Updates(UpdateStore updates)
    {
        var check = Act("Check for updates", "settings.CheckUpdates", () => _ = updates.CheckAsync());
        var download = Act("Download", "settings.DownloadUpdate", () =>
        {
            if (updates.State.Value is UpdateState.Available available) Context.Shell.OpenUrl(available.Release.Page);
        });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { download, check } };
        var row = Row("Updates", "", buttons);
        var line = (TextBlock)((StackPanel)row.Children[0]).Children[1];
        this.Follow(updates.State, state =>
        {
            line.Text = SettingsLogic.UpdateLine(state) ?? "BoomBoom looks by itself now and then.";
            check.IsEnabled = state is not UpdateState.Checking;
            download.Visibility = state is UpdateState.Available ? Visibility.Visible : Visibility.Collapsed;
        });
        return [row];
    }

    // The pieces

    private static StackPanel Section(string title, string id, params UIElement[] rows)
    {
        var inside = new StackPanel { Spacing = 12 };
        foreach (var row in rows) inside.Children.Add(row);
        var card = new Border { Child = inside, CornerRadius = new CornerRadius(Theme.CardRadius), Padding = new Thickness(16), BorderThickness = new Thickness(1) };
        card.Themed(Border.BackgroundProperty, "CardBackgroundFillColorDefaultBrush");
        card.Themed(Border.BorderBrushProperty, "CardStrokeColorDefaultBrush");
        return new StackPanel { Spacing = 8, Children = { Ui.Header(title).Id(id), card } };
    }

    /// Title and a line under it on the left, what changes it on the right.
    private static Grid Row(string title, string? detail, FrameworkElement? control)
    {
        var name = Ui.Body(title);
        name.TextWrapping = TextWrapping.Wrap;
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { name } };
        if (detail is not null)
        {
            var more = Ui.Secondary(detail);
            more.TextWrapping = TextWrapping.Wrap;
            words.Children.Add(more);
        }
        var row = new Grid { ColumnSpacing = 16, MinHeight = 40 };
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(words);
        if (control is null) return row;
        control.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(control, 1);
        row.Children.Add(control);
        return row;
    }

    private static Button Act(string text, string id, Action action)
    {
        var button = new Button { Content = text }.Id(id);
        AutomationProperties.SetName(button, text);
        button.Click += (_, _) => action();
        return button;
    }

    private static ToggleSwitch Switch(string name, string id, bool isOn, Action<bool> set)
    {
        var toggle = new ToggleSwitch { IsOn = isOn, MinWidth = 0 }.Id(id);
        AutomationProperties.SetName(toggle, name);
        toggle.Toggled += (_, _) => set(toggle.IsOn);
        return toggle;
    }

    private static ComboBox Choice(string name, string id, string[] choices, int chosen, Action<int> set)
    {
        var box = new ComboBox { MinWidth = 160 }.Id(id);
        AutomationProperties.SetName(box, name);
        foreach (var choice in choices) box.Items.Add(choice);
        box.SelectedIndex = chosen;
        box.SelectionChanged += (_, _) => set(box.SelectedIndex);
        return box;
    }
}
