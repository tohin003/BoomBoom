using Microsoft.Windows.Storage.Pickers;
using Windows.ApplicationModel.DataTransfer;

namespace BoomBoom.UI;

/// The sounds: the starred ones, the built-in ones, the listener's own, and what can be done with them.
internal sealed class SoundMenu(UiContext context, FrameworkElement page)
{
    private readonly EqualizerStore equalizer = context.Services.Equalizer;
    private bool isAsking;

    public void Fill(MenuFlyout menu)
    {
        var state = equalizer.State.Value;
        IReadOnlyList<EqualizerPreset> own = [.. state.Presets.Where(it => !it.IsBuiltIn)];
        menu.Items.Clear();
        foreach (var preset in state.FavoritePresets) menu.Items.Add(Choice(preset, state, "favourites"));
        if (state.FavoritePresets.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Group("Built in", Glyphs.Equalizer, state.Presets.Where(it => it.IsBuiltIn).Select(it => Choice(it, state)), "sound.presets.builtIn"));
        if (own.Count > 0) menu.Items.Add(Group("My sounds", Glyphs.Account, own.Select(it => Choice(it, state)), "sound.presets.own"));

        menu.Items.Add(new MenuFlyoutSeparator());
        if (state.Presets.FirstOrDefault(it => it.Id == state.SelectedPresetId) is { } selected) menu.Items.Add(Star(selected, state));
        menu.Add("Save as…", Glyphs.Add, () => _ = SaveAsync(), "sound.preset.save");
        if (own.Count > 0) menu.Items.Add(Group("Edit my sounds", SoundGlyphs.Edit, own.Select(it => Edit(it, state))));

        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Group("Import", SoundGlyphs.Import,
        [
            Entry("From a ParametricEQ file…", SoundGlyphs.File, () => _ = ImportFileAsync()),
            Entry("Paste", SoundGlyphs.Paste, () => _ = PasteAsync()),
            new MenuFlyoutSeparator(),
            Entry("Find your headphones at autoeq.app", Glyphs.Link, () => context.Shell.OpenUrl("https://autoeq.app")),
        ]));
        var export = Group("Export", SoundGlyphs.Export,
        [
            Entry("To a file…", SoundGlyphs.File, () => _ = ExportFileAsync()),
            Entry("Copy", SoundGlyphs.Copy, Copy),
        ]);
        // Only points can be written as such a text; the bands get theirs when Parametric is opened.
        export.IsEnabled = state.Settings.Points.Count > 0;
        menu.Items.Add(export);

        menu.Items.Add(new MenuFlyoutSeparator());
        if (state.Settings.HasOwnPoints) menu.Add("Start again from the bands", SoundGlyphs.Undo, equalizer.StartAgainFromBands, "sound.startAgain");
        menu.Add("Reset…", Glyphs.Refresh, () => _ = ResetAsync(), "sound.reset");
    }

    /// <param name="list">A starred sound stands in two lists, with a mark in each.</param>
    private MenuFlyoutItem Choice(EqualizerPreset preset, EqualizerState state, string list = "sounds")
    {
        var choice = new RadioMenuFlyoutItem { Text = preset.Name, GroupName = list, IsChecked = preset.Id == state.SelectedPresetId }.Id($"sound.preset.{preset.Id}");
        choice.Click += (_, _) => equalizer.Select(preset);
        return choice;
    }

    private MenuFlyoutItem Star(EqualizerPreset preset, EqualizerState state)
    {
        var isStarred = state.IsFavorite(preset.Id);
        return Entry(isStarred ? "Remove from favourites" : "Add to favourites", Glyphs.Star, () => equalizer.SetFavorite(!isStarred, preset.Id)).Id("sound.preset.star");
    }

    private MenuFlyoutSubItem Edit(EqualizerPreset preset, EqualizerState state) => Group(preset.Name, null,
    [
        Star(preset, state),
        Entry("Rename…", SoundGlyphs.Edit, () => _ = RenameAsync(preset)),
        Entry("Replace with the current sound", SoundGlyphs.Import, () => equalizer.OverwritePreset(preset.Id)),
        Entry("Delete", Glyphs.Delete, () => equalizer.DeletePreset(preset.Id)),
    ]);

    private static MenuFlyoutItem Entry(string text, string glyph, Action action)
    {
        var entry = new MenuFlyoutItem { Text = text, Icon = Ui.Glyph(glyph) };
        entry.Click += (_, _) => action();
        return entry;
    }

    private static MenuFlyoutSubItem Group(string text, string? glyph, IEnumerable<MenuFlyoutItemBase> items, string? id = null)
    {
        var group = new MenuFlyoutSubItem { Text = text };
        if (glyph is not null) group.Icon = Ui.Glyph(glyph);
        if (id is not null) group.Id(id);
        foreach (var item in items) group.Items.Add(item);
        return group;
    }

    // Import and export

    private async Task ImportFileAsync()
    {
        try
        {
            if (Window is not { } window) return;
            var picker = new FileOpenPicker(window) { SuggestedStartLocation = PickerLocationId.Downloads };
            picker.FileTypeFilter.Add(".txt");
            picker.FileTypeFilter.Add("*");
            if (await picker.PickSingleFileAsync() is { Path: { Length: > 0 } path }) await ImportAsync(path);
        }
        catch (Exception error)
        {
            await FailedAsync("The file could not be opened", error);
        }
    }

    /// Also for a file that was dropped on the page.
    public async Task ImportAsync(string path)
    {
        byte[] data;
        try
        {
            data = await Task.Run(() => ReadStart(path));
        }
        catch (Exception error)
        {
            await FailedAsync("The file could not be opened", error);
            return;
        }
        await TakeAsync(data, Path.GetFileName(path));
    }

    /// One byte more than a setting may have is enough to know that it is too large.
    private static byte[] ReadStart(string path)
    {
        using var file = File.OpenRead(path);
        var start = new byte[EqualizerText.LargestBytes + 1];
        return start[..file.ReadAtLeast(start, start.Length, throwOnEndOfStream: false)];
    }

    private async Task PasteAsync()
    {
        var text = "";
        try
        {
            var held = Clipboard.GetContent();
            if (held.Contains(StandardDataFormats.Text)) text = await held.GetTextAsync();
        }
        catch (Exception error)
        {
            // Another app holds the clipboard.
            Trace.Fault("reading the clipboard", error);
        }
        if (string.IsNullOrWhiteSpace(text)) await TellAsync("Nothing to paste", "Copy the text of a ParametricEQ file first.");
        else await TakeAsync(System.Text.Encoding.UTF8.GetBytes(text), null);
    }

    private async Task TakeAsync(byte[] data, string? name)
    {
        try
        {
            var taken = equalizer.ImportPreset(data, name);
            if (taken.Note is { } note) await TellAsync($"Imported “{taken.Preset.Name}”", note);
            else context.Navigator.Notify($"Imported “{taken.Preset.Name}”");
        }
        catch (EqualizerTextException problem)
        {
            await TellAsync("This could not be imported", problem.Message);
        }
    }

    private async Task ExportFileAsync()
    {
        // The sound as it is now, not as it is when the panel closes.
        var (text, name) = (equalizer.PointsAsText, equalizer.Presets.FirstOrDefault(it => it.Id == equalizer.SelectedPresetId)?.Name ?? "BoomBoom");
        try
        {
            if (Window is not { } window) return;
            var picker = new FileSavePicker(window)
            {
                SuggestedStartLocation = PickerLocationId.DocumentsLibrary, DefaultFileExtension = ".txt",
                SuggestedFileName = string.Concat($"{name} ParametricEQ".Split(Path.GetInvalidFileNameChars())),
            };
            picker.FileTypeChoices.Add("Text", [".txt"]);
            if (await picker.PickSaveFileAsync() is not { Path: { Length: > 0 } path }) return;
            await File.WriteAllTextAsync(path, text);
            context.Navigator.Notify("The sound was saved to a file");
        }
        catch (Exception error)
        {
            await FailedAsync("The file could not be saved", error);
        }
    }

    private void Copy()
    {
        try
        {
            var text = new DataPackage();
            text.SetText(equalizer.PointsAsText);
            Clipboard.SetContent(text);
            context.Navigator.Notify("The sound was copied as text");
        }
        catch (Exception error)
        {
            Trace.Fault("writing the clipboard", error);
            context.Navigator.Notify("The sound could not be copied. Try again.");
        }
    }

    private Microsoft.UI.WindowId? Window => page.XamlRoot?.ContentIslandEnvironment.AppWindowId;

    // Questions

    private async Task SaveAsync()
    {
        if (await NameAsync("Save this sound", "Keeps the whole sound as it is now: the curve, amplifier, tone, enhance and stereo.", "", "Save") is { } name)
            equalizer.SaveCurrentAsPreset(name);
    }

    private async Task RenameAsync(EqualizerPreset preset)
    {
        if (await NameAsync("Rename this sound", null, preset.Name, "Rename") is { } name) equalizer.RenamePreset(preset.Id, name);
    }

    private async Task ResetAsync()
    {
        var dialog = Dialog("Reset the sound?", SoundRows.Words("The curve, amplifier, tone, enhance and stereo go back to their defaults. Saved sounds stay."));
        dialog.PrimaryButtonText = "Reset everything";
        dialog.CloseButtonText = "Cancel";
        if (await AskAsync(dialog)) equalizer.Reset();
    }

    private async Task<string?> NameAsync(string title, string? message, string name, string action)
    {
        var field = new TextBox { Header = "Name", Text = name, MaxLength = 80 }.Id("Dialog.Name");
        field.Loaded += (_, _) => field.SelectAll();
        var content = new StackPanel { Spacing = 12, MinWidth = 320 };
        if (message is not null) content.Children.Add(SoundRows.Words(message));
        content.Children.Add(field);
        var dialog = Dialog(title, content);
        dialog.PrimaryButtonText = action;
        dialog.CloseButtonText = "Cancel";
        dialog.DefaultButton = ContentDialogButton.Primary;
        void Look() => dialog.IsPrimaryButtonEnabled = field.Text.Trim().Length > 0;
        field.TextChanged += (_, _) => Look();
        Look();
        return await AskAsync(dialog) ? field.Text : null;
    }

    private Task FailedAsync(string title, Exception error)
    {
        Trace.Fault("a sound's file", error);
        return TellAsync(title, "Look whether the file is still there and may be opened, and try again.");
    }

    private Task TellAsync(string title, string message)
    {
        var dialog = Dialog(title, SoundRows.Words(message));
        dialog.CloseButtonText = "OK";
        return AskAsync(dialog);
    }

    private ContentDialog Dialog(string title, object content) =>
        new ContentDialog { XamlRoot = page.XamlRoot, RequestedTheme = page.ActualTheme, Title = title, Content = content }.Id("Dialog");

    /// Windows refuses a second dialog while one stands.
    private async Task<bool> AskAsync(ContentDialog dialog)
    {
        if (isAsking || dialog.XamlRoot is null) return false;
        isAsking = true;
        try
        {
            return await dialog.ShowAsync() == ContentDialogResult.Primary;
        }
        catch (Exception error)
        {
            Trace.Fault("showing a dialog", error);
            return false;
        }
        finally
        {
            isAsking = false;
        }
    }
}

/// The signs the sounds' menu needs beyond the shared ones.
internal static class SoundGlyphs
{
    public const string Edit = "\uE70F";
    public const string Import = "\uE8B5";
    public const string Export = "\uEDE1";
    public const string File = "\uE8A5";
    public const string Paste = "\uE77F";
    public const string Copy = "\uE8C8";
    public const string Undo = "\uE7A7";
}
