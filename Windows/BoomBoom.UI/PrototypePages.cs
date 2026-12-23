using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace BoomBoom.UI;

/// Made-up pages which prove that screens work without markup. The real screens replace them.
public static class PrototypePages
{
    public static IReadOnlyList<ShellPage> All { get; } =
    [
        new("home", "Home", Symbol.Home, () => Songs("home", "Home")),
        new("search", "Search", Symbol.Find, () => Songs("search", "Search")),
        new("library", "Library", Symbol.Library, () => Songs("library", "Library")),
    ];

    private sealed record Row(int Number, string Title, string Artist);

    private static FrameworkElement Songs(string name, string title)
    {
        var page = new Grid { Padding = new Thickness(Theme.Margin, Theme.Margin, Theme.Margin, 0), RowSpacing = Theme.RowSpacing }.Id($"Page.{name}");
        page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        page.RowDefinitions.Add(new RowDefinition());

        page.Children.Add(new TextBlock { Text = title, Style = Theme.Style("TitleTextBlockStyle") }.Id($"{name}.Title"));

        var play = new Button { Content = "Play", Style = Theme.Style("AccentButtonStyle") }.Id($"{name}.Play");
        Grid.SetRow(play, 1);
        page.Children.Add(play);

        var rows = Enumerable.Range(1, 200).Select(n => new Row(n, $"Song {n}", $"Artist {n % 17 + 1}")).ToList();
        var list = new ListView
        {
            ItemsSource = rows,
            ItemTemplate = RowTemplate,
            SelectionMode = ListViewSelectionMode.None,
            IsItemClickEnabled = true,
        }.Id($"{name}.List");
        list.ContainerContentChanging += FillRow;
        play.Click += (_, _) => list.ScrollIntoView(rows[0]);
        Grid.SetRow(list, 2);
        page.Children.Add(list);
        return page;
    }

    // A DataTemplate cannot be made in code, only read from text. It stays an empty holder; the row is built below,
    // once for each container on the screen, and filled again when the list reuses it.
    private static DataTemplate RowTemplate => (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(
        """<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><ContentControl HorizontalContentAlignment="Stretch" IsTabStop="False"/></DataTemplate>""");

    private static void FillRow(ListViewBase list, ContainerContentChangingEventArgs change)
    {
        if (change.InRecycleQueue || change.Item is not Row row || change.ItemContainer.ContentTemplateRoot is not ContentControl holder) return;
        if (holder.Content is not SongRow view) holder.Content = view = new SongRow();
        view.Fill(row.Title, row.Artist, Cover(row.Number % 12));
        change.ItemContainer.Id($"Row.{row.Number}");
        AutomationProperties.SetName(change.ItemContainer, $"{row.Title}, {row.Artist}");
        change.Handled = true;
    }

    private sealed partial class SongRow : Grid
    {
        private readonly Image cover = new() { Stretch = Stretch.UniformToFill };
        private readonly TextBlock title = new() { TextTrimming = TextTrimming.CharacterEllipsis };
        private readonly TextBlock artist = new() { TextTrimming = TextTrimming.CharacterEllipsis };

        public SongRow()
        {
            Height = Theme.RowHeight;
            ColumnSpacing = Theme.RowSpacing;
            ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            ColumnDefinitions.Add(new ColumnDefinition());
            Children.Add(new Border
            {
                Width = Theme.RowCover, Height = Theme.RowCover, CornerRadius = new CornerRadius(Theme.CoverRadius), Child = cover,
            });
            artist.Style = Theme.Style("CaptionTextBlockStyle");
            artist.Themed(TextBlock.ForegroundProperty, "TextFillColorSecondaryBrush");
            var lines = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { title, artist } };
            SetColumn(lines, 1);
            Children.Add(lines);
        }

        public void Fill(string songTitle, string songArtist, ImageSource image)
        {
            title.Text = songTitle;
            artist.Text = songArtist;
            cover.Source = image;
        }
    }

    private static readonly Dictionary<int, WriteableBitmap> Covers = [];

    private static WriteableBitmap Cover(int kind)
    {
        if (Covers.TryGetValue(kind, out var known)) return known;
        const int side = 80;
        var pixels = new byte[side * side * 4];
        for (var y = 0; y < side; y++)
            for (var x = 0; x < side; x++)
            {
                var at = (y * side + x) * 4;
                pixels[at] = (byte)(kind * 20);
                pixels[at + 1] = (byte)(80 + y * 2);
                pixels[at + 2] = (byte)(255 - x * 2);
                pixels[at + 3] = 255;
            }
        var bitmap = new WriteableBitmap(side, side);
        using (var stream = bitmap.PixelBuffer.AsStream()) stream.Write(pixels);
        bitmap.Invalidate();
        return Covers[kind] = bitmap;
    }
}
