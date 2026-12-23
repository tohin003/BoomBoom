namespace BoomBoom.UI;

internal static class SignedOutView
{
    /// Instead of a page that is the listener's own, while nobody is signed in.
    public static UIElement Make(UiContext context, string name, string title, string message)
    {
        var button = Ui.Pill("Sign in", Glyphs.Account, context.Navigator.SignIn, isAccent: true).Id($"{name}.SignIn");
        button.HorizontalAlignment = HorizontalAlignment.Center;
        var head = Ui.Header(title).Id($"{name}.SignedOut");
        head.HorizontalAlignment = HorizontalAlignment.Center;
        var words = Ui.Secondary(message);
        words.TextWrapping = TextWrapping.Wrap;
        words.TextAlignment = TextAlignment.Center;
        return new StackPanel
        {
            Spacing = 12, MaxWidth = 420, Margin = new Thickness(Theme.Margin, 60, Theme.Margin, 60),
            HorizontalAlignment = HorizontalAlignment.Center, Children = { head, words, button },
        };
    }
}
