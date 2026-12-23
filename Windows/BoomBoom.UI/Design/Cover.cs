using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml.Media.Imaging;

namespace BoomBoom.UI.Design;

/// The one way a cover gets on the screen: fetched and decoded at the size it is drawn at, off the UI thread.
public sealed partial class Cover : Grid
{
    /// How many of the screen's pixels one point has. The window keeps it.
    public static double ScreenScale { get; set; } = 1;

    private readonly ImageBrush brush = new() { Stretch = Stretch.UniformToFill };
    private readonly FontIcon note = Ui.Glyph(Glyphs.Song);
    private string? shown;

    public Cover()
    {
        this.Themed(BackgroundProperty, "ControlFillColorSecondaryBrush");
        note.Themed(IconElement.ForegroundProperty, "TextFillColorTertiaryBrush");
        note.HorizontalAlignment = HorizontalAlignment.Center;
        note.VerticalAlignment = VerticalAlignment.Center;
        Children.Add(note);
        Children.Add(new Border { Background = brush });
        AutomationProperties.SetAccessibilityView(this, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
    }

    /// <param name="width">Stills of videos are wider than high; without it the picture is square.</param>
    public void Show(Artwork artwork, double side, double radius, bool isRound = false, double? width = null)
    {
        var across = width ?? side;
        Width = across;
        Height = side;
        CornerRadius = new CornerRadius(isRound ? side / 2 : radius);
        note.FontSize = Math.Clamp(side * 0.3, 12, 48);
        // In steps, so that a window being resized does not fetch every cover again for each pixel.
        var pixels = (int)(Math.Ceiling(Math.Max(across, side * artwork.AspectRatio) * ScreenScale / 40) * 40);
        var address = artwork.Url(pixels);
        if (address is not null && address == shown) return;
        shown = address;
        var picture = address is null ? null : Covers.Get(address, pixels, () =>
        {
            if (shown != address) return;
            shown = null;
            note!.Visibility = Visibility.Visible;
        });
        note.Visibility = picture is null ? Visibility.Visible : Visibility.Collapsed;
        brush.ImageSource = picture;
    }

    /// The covers used last. Pictures on the screen stay alive without it.
    private static class Covers
    {
        private const long MostBytes = 48_000_000;

        private sealed record Entry(string Address, ImageSource Picture, long Bytes);

        private static readonly Dictionary<string, LinkedListNode<Entry>> Known = [];
        private static readonly LinkedList<Entry> Order = [];
        private static long bytes;

        public static ImageSource? Get(string address, int pixels, Action failed)
        {
            if (Known.TryGetValue(address, out var node))
            {
                Order.Remove(node);
                Order.AddFirst(node);
                return node.Value.Picture;
            }
            ImageSource picture;
            if (PreviewArt.Draw(address) is { } drawn) picture = Painted(drawn);
            else
            {
                if (!Uri.TryCreate(address, UriKind.Absolute, out var uri)) return null;
                var bitmap = new BitmapImage { DecodePixelWidth = pixels };
                // One that could not be fetched is asked for again the next time it is shown.
                bitmap.ImageFailed += (_, _) => { Drop(address); failed(); };
                bitmap.UriSource = uri;
                picture = bitmap;
            }
            var entry = new Entry(address, picture, 4L * pixels * pixels);
            Known[address] = Order.AddFirst(entry);
            bytes += entry.Bytes;
            while (bytes > MostBytes && Order.Last is { } oldest && oldest.Value != entry) Drop(oldest.Value.Address);
            return picture;
        }

        private static void Drop(string address)
        {
            if (!Known.Remove(address, out var node)) return;
            Order.Remove(node);
            bytes -= node.Value.Bytes;
        }

        private static WriteableBitmap Painted((int Width, int Height, byte[] Pixels) drawn)
        {
            var bitmap = new WriteableBitmap(drawn.Width, drawn.Height);
            using (var stream = bitmap.PixelBuffer.AsStream()) stream.Write(drawn.Pixels);
            bitmap.Invalidate();
            return bitmap;
        }
    }
}
