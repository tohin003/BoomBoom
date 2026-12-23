namespace BoomBoom.UI;

/// The question about a newer version. It waits while another dialog stands, and a missing answer is "Later".
internal static class UpdatePrompt
{
    public static void Watch(FrameworkElement from, UiContext context)
    {
        if (context.Updates is not { } updates) return;
        var isShowing = false;
        var again = from.DispatcherQueue.CreateTimer();
        again.Interval = TimeSpan.FromSeconds(3);
        again.IsRepeating = false;

        async void Ask()
        {
            // Without a root the view is not in the window yet: following the value asks again when it is.
            if (isShowing || updates.Prompt.Value is not { } release || from.XamlRoot is null) return;
            if (VisualTreeHelper.GetOpenPopupsForXamlRoot(from.XamlRoot).Any(it => it.Child is ContentDialog))
            {
                again.Start();
                return;
            }
            var words = new StackPanel { Spacing = 6, MinWidth = 320 }.Id("update.Notes");
            words.Children.Add(Ui.Secondary(SettingsLogic.ReleaseDate(release.Date)));
            foreach (var note in release.Notes)
            {
                var line = Ui.Body("• " + note);
                line.TextWrapping = TextWrapping.Wrap;
                words.Children.Add(line);
            }
            var dialog = new ContentDialog
            {
                XamlRoot = from.XamlRoot, RequestedTheme = from.ActualTheme, Title = $"BoomBoom {release.Version} is here",
                Content = new ScrollViewer { Content = words, MaxHeight = 320 },
                PrimaryButtonText = "Download", CloseButtonText = "Later", DefaultButton = ContentDialogButton.Primary,
            }.Id("Dialog");
            isShowing = true;
            try
            {
                var answer = await dialog.ShowAsync();
                if (answer == ContentDialogResult.Primary) context.Shell.OpenUrl(release.Page);
                updates.Later();
            }
            catch (Exception error)
            {
                // Another dialog got there first.
                Trace.Fault("showing the news of a version", error);
                again.Start();
            }
            finally
            {
                isShowing = false;
            }
        }

        again.Tick += (_, _) => Ask();
        from.Follow(updates.Prompt, _ => Ask());
    }
}
