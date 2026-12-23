using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace BoomBoom.UI;

/// The cover's own colours behind Now Playing: the picture decoded a few pixels wide and stretched over the window, which
/// the compositor smooths into soft fields, under a dark veil that keeps white text readable. Nothing moves. High
/// contrast has the system's plain ground instead.
internal sealed partial class CoverBackdrop : Grid
{
    private const int Across = 4;

    private readonly Image picture = new() { Stretch = Stretch.UniformToFill };
    private readonly Border veil = new() { Background = new SolidColorBrush(Color.FromArgb(0xB8, 0, 0, 0)) };
    private string? shown;

    public CoverBackdrop()
    {
        this.Themed(BackgroundProperty, "SolidBackgroundFillColorBaseBrush");
        AutomationProperties.SetAccessibilityView(this, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        if (new AccessibilitySettings().HighContrast) return;
        Children.Add(picture);
        Children.Add(veil);
    }

    public void Show(Artwork artwork)
    {
        var address = artwork.Url(96);
        if (address == shown) return;
        shown = address;
        if (address is null) picture.Source = null;
        else if (PreviewArt.Draw(address) is { } drawn) picture.Source = Shrunk(drawn);
        else if (Uri.TryCreate(address, UriKind.Absolute, out var uri))
            picture.Source = new BitmapImage { DecodePixelWidth = Across * 2, UriSource = uri };
    }

    /// The preview's painted covers, averaged down as the decoder does with a real one.
    private static WriteableBitmap Shrunk((int Width, int Height, byte[] Pixels) drawn)
    {
        var small = new byte[Across * Across * 4];
        for (var y = 0; y < Across; y++)
            for (var x = 0; x < Across; x++)
                for (var channel = 0; channel < 4; channel++)
                {
                    long sum = 0;
                    var count = 0;
                    for (var row = y * drawn.Height / Across; row < (y + 1) * drawn.Height / Across; row++)
                        for (var column = x * drawn.Width / Across; column < (x + 1) * drawn.Width / Across; column++, count++)
                            sum += drawn.Pixels[(row * drawn.Width + column) * 4 + channel];
                    small[(y * Across + x) * 4 + channel] = (byte)(sum / Math.Max(1, count));
                }
        var bitmap = new WriteableBitmap(Across, Across);
        using (var stream = bitmap.PixelBuffer.AsStream()) stream.Write(small);
        bitmap.Invalidate();
        return bitmap;
    }
}
