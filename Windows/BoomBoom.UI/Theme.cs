using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace BoomBoom.UI;

/// BoomBoom's own colours and sizes (from BoomDesign/Theme.swift). Everything else is Windows' own.
public static class Theme
{
    public static readonly Color Accent = Color.FromArgb(255, 0xFF, 0xD6, 0x0A);
    public static readonly Color AccentDeep = Color.FromArgb(255, 0xFF, 0xB8, 0x00);
    public static readonly Color OnAccent = Colors.Black;

    public const double Margin = 20;
    public const double CoverRadius = 6;
    public const double CardRadius = 8;
    public const double RowCover = 40;
    public const double RowHeight = 48;
    public const double CardCover = 160;
    public const double RowSpacing = 10;
    public const double ShelfSpacing = 28;

    /// A style of Windows' own, such as "TitleTextBlockStyle" or "AccentButtonStyle".
    public static Style Style(string key) => (Style)Application.Current.Resources[key];

    /// A property that keeps following the theme: `text.Themed(TextBlock.ForegroundProperty, "TextFillColorSecondaryBrush")`.
    /// Reading Application.Current.Resources[key] once would keep the colour of the theme the app started in,
    /// and code has no {ThemeResource}; so the brush is looked up again whenever the element's theme changes.
    public static T Themed<T>(this T element, DependencyProperty property, string brushKey) where T : FrameworkElement
    {
        void Apply() => element.SetValue(property, Brush(brushKey, element.ActualTheme));
        element.ActualThemeChanged += (_, _) => Apply();
        element.Loaded += (_, _) => Apply();
        Apply();
        return element;
    }

    private static readonly Windows.UI.ViewManagement.AccessibilitySettings Accessibility = new();
    /// Every row asks for the same few. Not in high contrast, where the listener can change the colours.
    private static readonly Dictionary<(string Key, string Theme), Brush> Found = [];

    public static Brush Brush(string key, ElementTheme theme)
    {
        var name = Accessibility.HighContrast ? "HighContrast" : theme == ElementTheme.Light ? "Light" : "Default";
        if (name != "HighContrast" && Found.TryGetValue((key, name), out var known)) return known;
        return Found[(key, name)] = Find(Application.Current.Resources, key, name) ?? (Brush)Application.Current.Resources[key];
    }

    private static Brush? Find(ResourceDictionary dictionary, string key, string theme)
    {
        if (dictionary.ThemeDictionaries.TryGetValue(theme, out var themed)
            && themed is ResourceDictionary colours)
        {
            // WinUI's brushes take their colour by {StaticResource}, which answers with the app's theme and not with the
            // dictionary's: a dark window on a light Windows got light cards. The colours themselves are plain values.
            if (theme != "HighContrast" && key.EndsWith("Brush", StringComparison.Ordinal)
                && colours.TryGetValue(key[..^5], out var plain) && plain is Windows.UI.Color colour) return new SolidColorBrush(colour);
            if (colours.TryGetValue(key, out var found) && found is Brush brush) return brush;
        }
        for (var i = dictionary.MergedDictionaries.Count - 1; i >= 0; i--)
            if (Find(dictionary.MergedDictionaries[i], key, theme) is { } inner) return inner;
        return null;
    }

    public static T Id<T>(this T element, string automationId) where T : DependencyObject
    {
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(element, automationId);
        return element;
    }
}
