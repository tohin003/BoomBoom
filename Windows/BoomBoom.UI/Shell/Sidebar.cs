namespace BoomBoom.UI;

/// The window's navigation: the search field, Home and Explore, the library, the listener's playlists, and at the foot
/// the account and the settings. Under 1000 points it is icons only.
public sealed class Sidebar
{
    private static readonly PlaylistItem LikedMusic = new("LM", "Liked Music");

    private readonly UiContext context;
    private readonly Action<Route> open;
    private readonly SidebarPlaylists playlists;
    private readonly AutoSuggestBox search;
    private readonly SuggestionLoader suggestions;
    /// What the field's list shows now, line for line.
    private IReadOnlyList<SearchSuggestion> offered = [];
    private IReadOnlyList<string> lines = [];
    private readonly NavigationViewItem account;
    /// Everything from here on in the list belongs to the playlists.
    private readonly int playlistsFrom;
    /// What the window selected itself: hearing of that again opens nothing.
    private object? synced;
    private Route current = new Route.Home();
    private Route? section;
    private IReadOnlyList<PlaylistItem> shown = [];
    private (bool, int, BackendState, int)? asked;
    private readonly PlaylistEditing editing;

    public Sidebar(UiContext context, Action<Route> open)
    {
        this.context = context;
        this.open = open;
        playlists = new SidebarPlaylists(context.Services.Api);
        editing = PlaylistEditing.Of(context.Services);

        search = new AutoSuggestBox { PlaceholderText = "Search", QueryIcon = Ui.Glyph(Glyphs.Search, 14) }.Id("Shell.Search");
        AutomationProperties.SetName(search, "Search");
        search.UpdateTextOnSelect = false;
        suggestions = new SuggestionLoader(context.Services.Api);
        search.TextChanged += (_, change) =>
        {
            if (change.Reason != AutoSuggestionBoxTextChangeReason.UserInput) return;
            suggestions.Update(search.Text);
            // Emptied: the page with the earlier searches.
            if (search.Text.Length == 0) open(new Route.Search());
        };
        search.QuerySubmitted += (_, entry) =>
        {
            var line = entry.ChosenSuggestion is string chosen ? lines.ToList().IndexOf(chosen) : -1;
            var picked = line < 0 ? null : offered[line];
            suggestions.Cancel();
            search.IsSuggestionListOpen = false;
            switch (picked)
            {
                case SearchSuggestion.Item item:
                    context.Actions.Tap(item.Music);
                    break;
                case SearchSuggestion.Query query:
                    open(new Route.Search(search.Text = query.Suggestion.Text));
                    break;
                default:
                    open(new Route.Search(entry.QueryText.Trim() is { Length: > 0 } words ? words : null));
                    break;
            }
        };
        // A click into the empty field leads to the earlier searches; Tab passing through does not.
        search.GotFocus += (_, focus) =>
        {
            if (search.Text.Length == 0 && focus.OriginalSource is Control { FocusState: FocusState.Pointer }) open(new Route.Search());
        };
        search.Loaded += (_, _) => suggestions.State.Changed += ShowSuggestions;
        search.Unloaded += (_, _) => { if (!search.IsLoaded) suggestions.State.Changed -= ShowSuggestions; };
        View.AutoSuggestBox = search;

        View.MenuItems.Add(Section(new Route.Home(), Glyphs.Home));
        View.MenuItems.Add(Section(new Route.Explore(), Glyphs.Explore));
        View.MenuItems.Add(new NavigationViewItemHeader { Content = "Library" });
        foreach (var section in Enum.GetValues<LibrarySection>())
            View.MenuItems.Add(Section(new Route.Library(section), section switch
            {
                LibrarySection.Playlists => Glyphs.Playlist,
                LibrarySection.Songs => Glyphs.Song,
                LibrarySection.Albums => Glyphs.Album,
                LibrarySection.Artists => Glyphs.Artist,
                _ => Glyphs.Subscriptions,
            }));
        View.MenuItems.Add(Section(new Route.Downloads(), Glyphs.Download));
        View.MenuItems.Add(Section(new Route.TopSongs(), Glyphs.Star));
        View.MenuItems.Add(Section(new Route.History(), Glyphs.History));
        playlistsFrom = View.MenuItems.Count;

        account = new NavigationViewItem { Icon = Ui.Glyph(Glyphs.Account), SelectsOnInvoked = false }.Id("Nav.account");
        View.FooterMenuItems.Add(account);
        View.FooterMenuItems.Add(Section(new Route.Settings(), Glyphs.Settings));

        View.SelectionChanged += (_, change) =>
        {
            if (ReferenceEquals(change.SelectedItem, synced) || change.SelectedItem is not NavigationViewItem { Tag: Route route }) return;
            open(route);
        };
        // The row that is selected already leads back to its own page from the ones opened over it.
        View.ItemInvoked += (sender, chosen) =>
        {
            if (chosen.InvokedItemContainer is { Tag: "new" }) _ = PlaylistDialogs.NewAsync(context, View, []);
            else if (ReferenceEquals(chosen.InvokedItemContainer, account)) AskAccount();
            else if (chosen.InvokedItemContainer is { Tag: Route route } item && ReferenceEquals(item, synced)) open(route);
        };

        View.Follow(context.Services.Session.State, state =>
        {
            Tell(state);
            Ask();
        });
        View.Follow(editing.State, _ => Ask());
        View.Follow(playlists.State, _ => ShowPlaylists());
        View.Follow(context.Services.Listening.State, _ => ShowPlaylists());
    }

    public NavigationView View { get; } = new NavigationView
    {
        IsSettingsVisible = false,
        IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
        IsPaneToggleButtonVisible = false,
        OpenPaneLength = 240,
        CompactModeThresholdWidth = 0,
        ExpandedModeThresholdWidth = 1000,
    }.Id("Shell.Navigation");

    /// Selects the row of the page on top, or else of the section it was opened from.
    public void Select(Route page, Route? section)
    {
        (current, this.section) = (page, section);
        NavigationViewItem? RowOf(Route? route) => route is null ? null : View.MenuItems.Concat(View.FooterMenuItems)
            .OfType<NavigationViewItem>().FirstOrDefault(it => (it.Tag as Route)?.Key == route.Key);
        synced = RowOf(page) ?? RowOf(section);
        View.SelectedItem = synced;
        if (page is Route.Search { Query: { } words } && search.Text != words) search.Text = words;
    }

    public void Search()
    {
        // With icons only the field is hidden until the list is open.
        View.IsPaneOpen = true;
        search.DispatcherQueue.TryEnqueue(() => search.Focus(FocusState.Keyboard));
        if (search.Text.Length == 0) open(new Route.Search());
    }

    /// Reads the playlists again after a change of the account, of the service, or of what one of them holds.
    private void Ask()
    {
        var state = context.Services.Session.State.Value;
        // Also when the service can be reached again; not for each change of a name.
        var wanted = (state.IsSignedIn, state.Revision, state.BackendState, editing.State.Value.Saved);
        if (wanted != asked) _ = playlists.LoadAsync(state.IsSignedIn, state.Revision);
        asked = wanted;
        ShowPlaylists();
    }

    private void ShowSuggestions(SuggestionState state)
    {
        offered = suggestions.Visible(search.Text);
        IReadOnlyList<string> now = [.. offered.Select(it => it switch
        {
            SearchSuggestion.Item item => $"{item.Music.Title}  ·  {item.Music.SecondLine(showsKind: true)}",
            SearchSuggestion.Query query => query.Suggestion.Text,
            _ => "",
        })];
        if (now.SequenceEqual(lines)) return;
        lines = now;
        search.ItemsSource = lines.ToList();
    }

    private static NavigationViewItem Section(Route route, string glyph)
    {
        var item = new NavigationViewItem { Content = Pages.Title(route), Icon = Ui.Glyph(glyph), Tag = route }.Id($"Nav.{route.Name}");
        ToolTipService.SetToolTip(item, Pages.Title(route));
        return item;
    }

    private void ShowPlaylists()
    {
        // My Top 100 lies in the listener's library as a playlist too; it has its own row.
        var hidden = context.Services.Listening.State.Value.SharedPlaylists;
        IReadOnlyList<PlaylistItem> now = context.Services.Session.IsSignedIn
            ? [LikedMusic, .. playlists.State.Value.Where(it => !hidden.Contains(it.Id) && !editing.IsDeleted(it.Id))
                .Select(it => it with { Title = editing.Title(it) })] : [];
        if (now.SequenceEqual(shown)) return;
        shown = now;
        while (View.MenuItems.Count > playlistsFrom) View.MenuItems.RemoveAt(View.MenuItems.Count - 1);
        if (now.Count > 0)
        {
            View.MenuItems.Add(new NavigationViewItemHeader { Content = "Playlists" });
            var make = new NavigationViewItem { Content = "New playlist", Icon = Ui.Glyph(Glyphs.Add), Tag = "new", SelectsOnInvoked = false }.Id("Nav.newPlaylist");
            ToolTipService.SetToolTip(make, "New playlist");
            View.MenuItems.Add(make);
        }
        foreach (var playlist in now)
        {
            var item = new NavigationViewItem
            {
                Content = playlist.Title, Tag = new Route.Playlist(playlist.Id, playlist),
                Icon = Ui.Glyph(playlist.Id == LikedMusic.Id ? Glyphs.Like : Glyphs.Playlist),
            }.Id($"Nav.playlist:{playlist.Id}");
            ToolTipService.SetToolTip(item, playlist.Title);
            item.OpensMenu(() =>
            {
                var menu = ItemMenus.For(new MusicItem.OfPlaylist(playlist), context);
                if (playlist.Id == LikedMusic.Id) return menu;
                menu.Items.Add(new MenuFlyoutSeparator());
                menu.Add("Edit playlist", "\uE70F", () => _ = PlaylistDialogs.EditAsync(context, View, playlist, null), "menu.edit");
                menu.Add("Delete playlist", Glyphs.Delete, () => _ = PlaylistDialogs.DeleteAsync(context, View, playlist), "menu.delete");
                return menu;
            });
            View.MenuItems.Add(item);
        }
        Select(current, section);
    }

    // The account

    private void Tell(SessionState state)
    {
        var name = state.Account?.Name ?? (state.IsSignedIn ? "Signed in" : "Sign in");
        account.Content = name;
        AutomationProperties.SetName(account, name);
        ToolTipService.SetToolTip(account, state.Account?.Handle ?? (state.IsSignedIn ? "Your account" : "To see your library"));
    }

    private void AskAccount()
    {
        var session = context.Services.Session;
        if (!session.IsSignedIn && session.Accounts.Count == 0)
        {
            context.Navigator.SignIn();
            return;
        }
        var menu = new MenuFlyout();
        foreach (var entry in session.Accounts)
        {
            var row = new RadioMenuFlyoutItem
            {
                Text = entry.Account is { } known ? string.Join(" • ", new[] { known.Name, known.Handle }.OfType<string>()) : "Another account",
                IsChecked = entry.IsActive, GroupName = "accounts",
            };
            row.Click += (_, _) => { if (!entry.IsActive) _ = session.SwitchAccountAsync(entry.Id); };
            menu.Items.Add(row);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        if (!session.IsSignedIn) menu.Add("Sign in…", Glyphs.Account, context.Navigator.SignIn, "account.signIn");
        else if (session.CanAddAccount) menu.Add("Add another account…", Glyphs.Add, context.Navigator.SignIn, "account.add");
        if (session.IsSignedIn && session.Accounts.FirstOrDefault(it => it.IsActive) is { } active)
            menu.Add("Sign out…", Glyphs.Close, () => _ = SignOutAsync(active), "account.signOut");
        menu.ShowAt(account);
    }

    private async Task SignOutAsync(SessionAccount entry)
    {
        var question = new ContentDialog
        {
            XamlRoot = View.XamlRoot,
            RequestedTheme = View.ActualTheme,
            Title = entry.Account is { } known ? $"Sign out of {known.Name}?" : "Sign out of this account?",
            Content = context.Services.Session.Accounts.Count > 1
                ? "Its library, likes and history are hidden, and BoomBoom switches to your other account."
                : "Your library, likes and history will be hidden until you sign in again.",
            PrimaryButtonText = "Sign out",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        try
        {
            if (await question.ShowAsync() == ContentDialogResult.Primary) await context.Services.Session.SignOutAsync(entry.Id);
        }
        catch (Exception error)
        {
            // Two dialogs at once are refused, and so may signing out be.
            Trace.Fault("signing out", error);
            context.Navigator.Notify("Couldn't sign out.");
        }
    }
}
