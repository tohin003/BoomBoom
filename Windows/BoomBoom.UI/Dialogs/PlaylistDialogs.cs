namespace BoomBoom.UI;

/// The questions about the listener's playlists: save to one, make one, edit one, delete one. One dialog at a time.
internal static class PlaylistDialogs
{
    private static bool isOpen;

    public static async Task<bool> ConfirmAsync(FrameworkElement from, string title, string message, string action)
    {
        var words = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap };
        var dialog = Make(from, title, words, action);
        dialog.DefaultButton = ContentDialogButton.Close;
        return await ShowAsync(dialog) == ContentDialogResult.Primary;
    }

    public static async Task DeleteAsync(UiContext context, FrameworkElement from, PlaylistItem playlist)
    {
        var editing = PlaylistEditing.Of(context.Services);
        if (await ConfirmAsync(from, $"Delete “{editing.Title(playlist)}”?",
            "The playlist and the order of its songs will be gone. The songs themselves stay on BoomBoom.", "Delete"))
            await editing.DeleteAsync(playlist, context.Navigator.Notify);
    }

    /// Makes a playlist, with the songs in it, and opens it when it is made without any.
    public static async Task NewAsync(UiContext context, FrameworkElement from, IReadOnlyList<Song> songs)
    {
        var form = new PlaylistForm("", "", ["Private", "Unlisted", "Public"]);
        var dialog = Make(from, "New playlist", form, "Create");
        dialog.IsPrimaryButtonEnabled = false;
        form.Name.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = form.Name.Text.Trim().Length > 0;
        string? made = null;
        dialog.PrimaryButtonClick += async (_, click) =>
        {
            var wait = click.GetDeferral();
            dialog.IsPrimaryButtonEnabled = false;
            try
            {
                var privacy = form.Privacy.SelectedIndex switch { 1 => PlaylistPrivacy.Unlisted, 2 => PlaylistPrivacy.Public, _ => PlaylistPrivacy.Private };
                made = await PlaylistEditing.Of(context.Services).CreateAsync(form.Name.Text.Trim(), form.Words, privacy,
                    [.. songs.Select(it => it.VideoId)]);
            }
            catch (Exception error)
            {
                // The dialog stays, with what was typed.
                click.Cancel = true;
                form.Say("Couldn't create the playlist. " + Loading.UserMessage(error));
                dialog.IsPrimaryButtonEnabled = true;
            }
            wait.Complete();
        };
        await ShowAsync(dialog);
        if (made is null) return;
        if (songs.Count > 0) context.Navigator.Notify($"Saved to {form.Name.Text.Trim()}");
        else context.Navigator.Open(new Route.Playlist(made, new PlaylistItem(made, form.Name.Text.Trim())));
    }

    /// <param name="description">Null where the page is not open: an empty field then leaves it as it is.</param>
    public static async Task EditAsync(UiContext context, FrameworkElement from, PlaylistItem playlist, string? description)
    {
        var editing = PlaylistEditing.Of(context.Services);
        var title = editing.Title(playlist);
        var form = new PlaylistForm(title, description ?? "", ["Keep as is", "Private", "Unlisted", "Public"]);
        var dialog = Make(from, "Edit playlist", form, "Save");
        form.Name.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = form.Name.Text.Trim().Length > 0;
        if (await ShowAsync(dialog) != ContentDialogResult.Primary) return;
        var name = form.Name.Text.Trim();
        var words = form.Words;
        PlaylistPrivacy? privacy = form.Privacy.SelectedIndex switch
        {
            1 => PlaylistPrivacy.Private, 2 => PlaylistPrivacy.Unlisted, 3 => PlaylistPrivacy.Public, _ => null,
        };
        var newName = name == title ? null : name;
        var newWords = words == (description ?? "") ? null : words;
        if (newName is null && newWords is null && privacy is null) return;
        await editing.EditAsync(playlist, newName, newWords, privacy, context.Navigator.Notify);
    }

    /// The listener's own playlists, those that hold the songs already marked, and a way to make a new one.
    public static async Task SaveAsync(UiContext context, FrameworkElement from, IReadOnlyList<Song> songs)
    {
        if (songs.Count == 0) return;
        if (!context.Services.Session.IsSignedIn)
        {
            context.Navigator.SignIn();
            return;
        }
        var state = new PageState("save") { MinHeight = 200 };
        var rows = new StackPanel { Spacing = 2 };
        var box = new StackPanel { Spacing = 8, MinWidth = 320, Children = { state } };
        var dialog = Make(from, "Save to playlist", box, null);
        PlaylistItem? chosen = null;
        var isNew = false;
        var fresh = Ui.Pill("New playlist", Glyphs.Add, () => { isNew = true; dialog.Hide(); }).Id("save.New");
        box.Children.Insert(0, fresh);

        async void Load()
        {
            state.Loading();
            try
            {
                var lists = await PlaylistEditing.Of(context.Services).OwnAsync();
                var hidden = context.Services.Listening.State.Value.SharedPlaylists.Select(PlaylistIndex.Plain).ToHashSet();
                rows.Children.Clear();
                foreach (var list in lists.Where(it => !hidden.Contains(PlaylistIndex.Plain(it.Id))))
                {
                    var holds = songs.All(it => context.Services.Playlists.PlaylistsHolding(it.VideoId).Contains(PlaylistIndex.Plain(list.Id)));
                    var line = new Grid { ColumnSpacing = 8 };
                    line.ColumnDefinitions.Add(new ColumnDefinition());
                    line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    line.Children.Add(Ui.Body(list.Title).Trimmed());
                    if (holds)
                    {
                        var mark = Ui.Glyph(Glyphs.Downloaded, 14);
                        ToolTipService.SetToolTip(mark, "Already saved here");
                        Grid.SetColumn(mark, 1);
                        line.Children.Add(mark);
                    }
                    var row = new Button
                    {
                        Content = line, Style = Theme.Style("BoomPlainButton"), HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(8),
                    }.Id("save.Row");
                    AutomationProperties.SetName(row, holds ? $"{list.Title}, already saved here" : list.Title);
                    row.Click += (_, _) => { chosen = list; dialog.Hide(); };
                    rows.Children.Add(row);
                }
                if (rows.Children.Count == 0) state.Empty("No playlists yet. Make one above.", Glyphs.Playlist);
                else state.Show(new ScrollViewer { Content = rows, MaxHeight = 360 });
            }
            catch (Exception)
            {
                state.Failed("Couldn't load your playlists.", Load);
            }
        }

        Load();
        await ShowAsync(dialog);
        if (isNew)
        {
            await NewAsync(context, from, songs);
            return;
        }
        if (chosen is null) return;
        try
        {
            var added = await PlaylistEditing.Of(context.Services).SaveAsync(chosen.Id, songs);
            context.Navigator.Notify(added > 0 ? $"Saved to {chosen.Title}"
                : songs.Count == 1 ? $"Already in {chosen.Title}." : $"All of these are already in {chosen.Title}.");
        }
        catch (Exception)
        {
            context.Navigator.Notify($"Couldn't save to {chosen.Title}.");
        }
    }

    private static ContentDialog Make(FrameworkElement from, string title, object content, string? action)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = from.XamlRoot, RequestedTheme = from.ActualTheme, Title = title, Content = content,
            CloseButtonText = "Cancel", DefaultButton = action is null ? ContentDialogButton.Close : ContentDialogButton.Primary,
        }.Id("Dialog");
        if (action is not null) dialog.PrimaryButtonText = action;
        return dialog;
    }

    private static async Task<ContentDialogResult> ShowAsync(ContentDialog dialog)
    {
        // Windows refuses a second dialog; asking for one while one stands is a double click.
        if (isOpen || dialog.XamlRoot is null) return ContentDialogResult.None;
        isOpen = true;
        try
        {
            return await dialog.ShowAsync();
        }
        catch (Exception error)
        {
            Trace.Fault("showing a dialog", error);
            return ContentDialogResult.None;
        }
        finally
        {
            isOpen = false;
        }
    }

    private sealed partial class PlaylistForm : StackPanel
    {
        private readonly TextBlock trouble = Ui.Secondary("").Id("Dialog.Trouble");

        public PlaylistForm(string name, string description, string[] privacies)
        {
            Spacing = 10;
            MinWidth = 320;
            Name = new TextBox { Header = "Name", Text = name }.Id("Dialog.Name");
            Description = new TextBox { Header = "Description (optional)", Text = description, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true, MaxHeight = 100 }.Id("Dialog.Description");
            Privacy = new ComboBox { Header = "Privacy", HorizontalAlignment = HorizontalAlignment.Stretch }.Id("Dialog.Privacy");
            foreach (var entry in privacies) Privacy.Items.Add(entry);
            Privacy.SelectedIndex = 0;
            trouble.TextWrapping = TextWrapping.Wrap;
            trouble.Visibility = Visibility.Collapsed;
            foreach (var view in new UIElement[] { Name, Description, Privacy, trouble }) Children.Add(view);
        }

        public new TextBox Name { get; }
        public TextBox Description { get; }
        /// A TextBox gives every line's end as \r; the service has \n.
        public string Words => Description.Text.ReplaceLineEndings("\n").Trim();
        public ComboBox Privacy { get; }

        public void Say(string message)
        {
            trouble.Text = message;
            trouble.Visibility = Visibility.Visible;
        }
    }
}
