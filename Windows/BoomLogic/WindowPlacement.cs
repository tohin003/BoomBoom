using System.Globalization;

namespace BoomBoom.Logic;

/// <summary>The part of a screen that windows may use, in its own pixels.</summary>
/// <param name="Scale">1 at 100 percent, 2 at 200.</param>
public sealed record ScreenArea(int Left, int Top, int Width, int Height, double Scale);

/// <summary>Where the window stood, how large it was and at which scale. While it is maximised: where it goes back to.</summary>
public sealed record WindowPlacement(int Left, int Top, int Width, int Height, double Scale, bool IsMaximised)
{
    /// <summary>Before scaling. Smaller than any window the app allows by itself; it only keeps nonsense out.</summary>
    private const int LeastWidth = 500, LeastHeight = 400;

    /// <summary>How far a window's invisible border may reach over the screen's edge, before scaling.</summary>
    private const int Border = 8;

    private const int Furthest = 100_000;

    public string ToText() => string.Create(CultureInfo.InvariantCulture,
        $"{Left} {Top} {Width} {Height} {Scale:0.####} {(IsMaximised ? "maximised" : "normal")}");

    /// <summary>Null for anything this class did not write.</summary>
    public static WindowPlacement? FromText(string? text)
    {
        if (text?.Split(' ') is not { Length: 6 } parts || parts[5] is not ("maximised" or "normal")) return null;
        Span<int> numbers = stackalloc int[4];
        for (var i = 0; i < 4; i++)
        {
            if (!int.TryParse(parts[i], NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out numbers[i])
                || numbers[i] is < -Furthest or > Furthest) return null;
        }
        if (numbers[2] <= 0 || numbers[3] <= 0
            || !double.TryParse(parts[4], NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out var scale)
            || scale is not (>= 0.5 and <= 10)) return null;
        return new WindowPlacement(numbers[0], numbers[1], numbers[2], numbers[3], scale, parts[5] == "maximised");
    }

    /// <summary>
    /// The place on the screens there are now: the screen that shows most of the window, as large to the eye as it was, and
    /// all of it on that screen. When its screen is gone, the middle of the first one.
    /// </summary>
    /// <param name="screens">The main screen first.</param>
    public WindowPlacement? On(IReadOnlyList<ScreenArea> screens)
    {
        if (screens.Count == 0) return null;
        var screen = screens.MaxBy(Shared)!;
        var isGone = Shared(screen) == 0;
        if (isGone) screen = screens[0];

        var border = Pixels(Border, screen.Scale);
        var width = Size(Width, LeastWidth, screen.Width);
        var height = Size(Height, LeastHeight, screen.Height);
        return new WindowPlacement(
            Place(Left, width, screen.Left, screen.Width),
            Place(Top, height, screen.Top, screen.Height),
            width, height, screen.Scale, IsMaximised);

        int Size(int saved, int least, int room) =>
            Math.Min(Math.Max(Pixels(saved, screen.Scale / Scale), Pixels(least, screen.Scale)), room + 2 * border);

        int Place(int saved, int size, int start, int room) =>
            isGone || size > room ? start + (room - size) / 2 : Math.Clamp(saved, start - border, start + room + border - size);
    }

    private long Shared(ScreenArea screen) =>
        (long)Math.Max(0, Math.Min(Left + Width, screen.Left + screen.Width) - Math.Max(Left, screen.Left))
        * Math.Max(0, Math.Min(Top + Height, screen.Top + screen.Height) - Math.Max(Top, screen.Top));

    private static int Pixels(int size, double scale) => (int)Math.Round(size * scale);
}
