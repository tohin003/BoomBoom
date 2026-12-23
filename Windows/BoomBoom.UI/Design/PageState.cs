using Microsoft.UI.Dispatching;

namespace BoomBoom.UI.Design;

/// What stands in a page's place: a quiet ring while it loads, a sentence when it is empty or failed, or its content.
/// The ids are "<name>.Loading", "<name>.Retry", "<name>.Failed" and "<name>.Empty".
public sealed partial class PageState : ContentControl
{
    private readonly string name;
    private readonly DispatcherQueueTimer patience;

    public PageState(string name)
    {
        this.name = name;
        IsTabStop = false;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        VerticalAlignment = VerticalAlignment.Stretch;
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        VerticalContentAlignment = VerticalAlignment.Stretch;
        patience = DispatcherQueue.CreateTimer();
        patience.Interval = TimeSpan.FromMilliseconds(300);
        patience.IsRepeating = false;
        patience.Tick += (_, _) => Content = Ring();
    }

    public new void Loading()
    {
        if (patience.IsRunning || Content is ProgressRing) return;
        Content = null;
        patience.Start();
    }

    /// The first sentence says what happened; what follows it, what to do.
    public void Failed(string message, Action retry)
    {
        var end = message.IndexOf(". ", StringComparison.Ordinal);
        var (what, advice) = end < 0 ? (message, null) : (message[..(end + 1)], message[(end + 2)..]);
        var button = new Button { Content = "Retry", HorizontalAlignment = HorizontalAlignment.Center }.Id($"{name}.Retry");
        button.Click += (_, _) => retry();
        Say(Glyphs.Warning, what, advice, button, "Failed");
    }

    public void Empty(string message, string glyph) => Say(glyph, message, null, null, "Empty");

    public void Show(UIElement content)
    {
        patience.Stop();
        if (!ReferenceEquals(Content, content)) Content = content;
    }

    private ProgressRing Ring()
    {
        var ring = new ProgressRing
        {
            Width = 32, Height = 32, Margin = new Thickness(0, 80, 0, 80),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        }.Id($"{name}.Loading");
        AutomationProperties.SetName(ring, "Loading");
        return ring;
    }

    private void Say(string glyph, string what, string? advice, Button? button, string id)
    {
        var sign = Ui.Glyph(glyph, 32).Themed(IconElement.ForegroundProperty, "TextFillColorTertiaryBrush");
        var words = new TextBlock
        {
            Text = what, Style = Theme.Style("BodyStrongTextBlockStyle"),
            TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center,
        }.Id($"{name}.{id}");
        var panel = new StackPanel
        {
            Spacing = 12, MaxWidth = 420, Margin = new Thickness(Theme.Margin, 60, Theme.Margin, 60),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            Children = { sign, words },
        };
        if (advice is not null)
        {
            var more = Ui.Secondary(advice);
            more.TextWrapping = TextWrapping.Wrap;
            more.TextAlignment = TextAlignment.Center;
            panel.Children.Add(more);
        }
        if (button is not null) panel.Children.Add(button);
        Show(panel);
        Ui.Announce(this, advice is null ? what : $"{what} {advice}");
    }
}
