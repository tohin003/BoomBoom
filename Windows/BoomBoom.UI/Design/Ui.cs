using Microsoft.UI.Xaml.Automation.Peers;
using Windows.UI.ViewManagement;

namespace BoomBoom.UI.Design;

/// The small pieces every page is made of.
public static class Ui
{
    private static readonly UISettings System = new();

    /// Windows' "text size" setting, 1 to 2.25. Text grows by itself; heights that are fixed have to ask.
    public static double TextScale => System.TextScaleFactor;
    /// Windows' "animation effects" switch.
    public static bool HasAnimations => System.AnimationsEnabled;
    public static double RowHeight => Math.Max(Theme.RowHeight, 12 + 36 * TextScale);

    public static TextBlock Title(string text) => Heading(text, "TitleTextBlockStyle", AutomationHeadingLevel.Level1);
    public static TextBlock Header(string text) => Heading(text, "SubtitleTextBlockStyle", AutomationHeadingLevel.Level2);
    public static TextBlock Body(string text) => new() { Text = text, Style = Theme.Style("BodyTextBlockStyle") };
    public static TextBlock Secondary(string text) => new() { Text = text, Style = Theme.Style("BoomSecondary") };
    public static TextBlock Caption(string text) => new() { Text = text, Style = Theme.Style("CaptionTextBlockStyle") };

    private static TextBlock Heading(string text, string style, AutomationHeadingLevel level)
    {
        var block = new TextBlock { Text = text, Style = Theme.Style(style) }.Trimmed();
        AutomationProperties.SetHeadingLevel(block, level);
        return block;
    }

    /// Ends in "…" where the room ends, and then a tooltip has the whole text.
    public static TextBlock Trimmed(this TextBlock block, int lines = 1)
    {
        block.TextTrimming = TextTrimming.CharacterEllipsis;
        block.TextWrapping = lines == 1 ? TextWrapping.NoWrap : TextWrapping.Wrap;
        block.MaxLines = lines;
        void Tell() => ToolTipService.SetToolTip(block, block.IsTextTrimmed ? block.Text : null);
        block.IsTextTrimmedChanged += (_, _) => Tell();
        block.RegisterPropertyChangedCallback(TextBlock.TextProperty, (_, _) => Tell());
        return block;
    }

    public static FontIcon Glyph(string glyph, double size = 16) => new() { Glyph = glyph, FontSize = size };

    /// A button with a sign and a word.
    public static Button Pill(string text, string glyph, Action action, bool isAccent = false)
    {
        var button = new Button
        {
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 8,
                Children = { Glyph(glyph, 14), new TextBlock { Text = text } },
            },
            CornerRadius = new CornerRadius(16),
            Padding = new Thickness(14, 5, 16, 6),
        };
        if (isAccent) button.Style = Theme.Style("AccentButtonStyle");
        AutomationProperties.SetName(button, text);
        button.Click += (_, _) => action();
        return button;
    }

    /// A button that is only a sign: its name is read out and shown under the pointer.
    public static Button Icon(string glyph, string name, Action action, double size = 32)
    {
        var button = new Button
        {
            Style = Theme.Style("BoomPlainButton"),
            Content = Glyph(glyph),
            Width = size,
            Height = size,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
        };
        button.Named(name);
        button.Click += (_, _) => action();
        return button;
    }

    /// The yellow round Play button.
    public static Button PlayButton(string name, Action action, double size = 40)
    {
        var button = new Button
        {
            Style = Theme.Style("AccentButtonStyle"),
            Content = Glyph(Glyphs.Play, size * 0.4),
            Width = size,
            Height = size,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(size / 2),
        };
        button.Named(name);
        button.Click += (_, _) => action();
        return button;
    }

    public static void Named(this Button button, string name)
    {
        AutomationProperties.SetName(button, name);
        ToolTipService.SetToolTip(button, name);
    }

    /// Reads a text out to those who do not see it appear.
    public static void Announce(FrameworkElement view, string text) =>
        FrameworkElementAutomationPeer.FromElement(view)?.RaiseNotificationEvent(
            AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.MostRecent, text, "BoomBoom");
}
