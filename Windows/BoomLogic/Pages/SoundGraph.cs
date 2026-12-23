namespace BoomBoom.Logic.Pages;

public readonly record struct GraphPlace(double X, double Y);

public readonly record struct GraphSize(double Width, double Height);

public readonly record struct GraphBox(double Left, double Top, double Width, double Height)
{
    public double Right => Left + Width;
    public double Bottom => Top + Height;
    public double MiddleX => Left + Width / 2;
    public double MiddleY => Top + Height / 2;

    public static GraphBox Around(GraphPlace middle, double width, double height) =>
        new(middle.X - width / 2, middle.Y - height / 2, width, height);

    public bool Meets(GraphBox other) => Left < other.Right && other.Left < Right && Top < other.Bottom && other.Top < Bottom;
    public bool Holds(GraphBox other) =>
        other.Left >= Left && other.Right <= Right && other.Top >= Top && other.Bottom <= Bottom;
}

/// <summary>Where frequencies and decibels land on the graph, and back.</summary>
/// <param name="Range">The decibels shown above and below the zero line.</param>
/// <param name="TextScale">Windows' text size: the words on the axes need more room with it.</param>
public sealed record GraphScale(double Width, double Height, double Range = 6, double TextScale = 1)
{
    public static readonly IReadOnlyList<double> Ranges = [6, 12, 18];
    private static readonly (double Min, double Max) Heard = LevelMeter.SpectrumFrequencies;

    /// <summary>48 to the octave: enough for the narrowest notch.</summary>
    public static readonly double[] Frequencies =
        [.. Enumerable.Range(0, 480).Select(i => Heard.Min * Math.Pow(Heard.Max / Heard.Min, i / 479.0))];

    /// <summary>The middle of each bar of the spectrum.</summary>
    public static readonly double[] SpectrumFrequencies = [.. Enumerable.Range(0, LevelMeter.SpectrumBands)
        .Select(i => Heard.Min * Math.Pow(Heard.Max / Heard.Min, (i + 0.5) / LevelMeter.SpectrumBands))];

    /// <summary>The part the curve is drawn in: the decibels stand to its left, the frequencies under it.</summary>
    public GraphBox Plot
    {
        get
        {
            var (left, bottom) = (10 + 24 * TextScale, 10 + 16 * TextScale);
            return new(left, 14, Math.Max(Width - left - 14, 1), Math.Max(Height - 14 - bottom, 1));
        }
    }

    public double PerDecibel => Plot.Height / 2 / Range;

    public double X(double frequency) => Plot.Left + Math.Log(frequency / Heard.Min) / Math.Log(Heard.Max / Heard.Min) * Plot.Width;

    public double Frequency(double x) =>
        Heard.Min * Math.Pow(Heard.Max / Heard.Min, Math.Clamp((x - Plot.Left) / Plot.Width, 0, 1));

    /// <summary>Just past the plot's edge at most, so what is beyond the scale runs along it.</summary>
    public double Y(double decibels) => Math.Clamp(Plot.MiddleY - decibels * PerDecibel, Plot.Top - 6, Plot.Bottom + 6);

    public double Decibels(double y) => Math.Clamp((Plot.MiddleY - y) / PerDecibel, -Range, Range);

    /// <summary>The spectrum fills the whole height: its floor at the bottom, full scale at the top.</summary>
    public double SpectrumY(float decibels)
    {
        const double floor = LevelMeter.SpectrumFloor;
        return Plot.Bottom - (Math.Clamp(decibels, floor, 0) - floor) / -floor * Plot.Height;
    }

    /// <summary>The smallest scale that holds the curve and its dots.</summary>
    /// <param name="isEndless">A cut or a notch takes the curve down without end: only what lies above zero and the dots count.</param>
    public static double RangeFor(IEnumerable<double> curve, IEnumerable<double> dots, bool isEndless = false)
    {
        var reach = 0.0;
        foreach (var value in curve) reach = Math.Max(reach, isEndless ? value : Math.Abs(value));
        foreach (var value in dots) reach = Math.Max(reach, Math.Abs(value));
        // The curve swings a trace past its dots: that alone is no reason for a larger scale.
        return Ranges.FirstOrDefault(range => reach <= range + 0.25, Ranges[^1]);
    }

    public int BandAt(double x) => EqualizerStore.Bands.MinBy(band => Math.Abs(X(band.Frequency) - x))!.Id;

    /// <summary>Where a point's dot stands: at its own gain, or on the zero line when its kind has none.</summary>
    public GraphPlace PlaceOf(EqualizerPoint point) => new(X(point.Frequency), Y(point.Kind.HasGain() ? point.Gain : 0));

    /// <summary>The point under a press: the nearest one within reach.</summary>
    public EqualizerPoint? PointAt(GraphPlace place, IEnumerable<EqualizerPoint> points, double reach)
    {
        double Distance(EqualizerPoint point)
        {
            var dot = PlaceOf(point);
            return Math.Sqrt(Math.Pow(dot.X - place.X, 2) + Math.Pow(dot.Y - place.Y, 2));
        }
        return points.Where(point => Distance(point) <= reach).MinBy(Distance);
    }
}

/// <summary>One band's or one point's dot on the graph.</summary>
/// <param name="Name">What a point is called there. A band's dot has none: its label stands under it.</param>
public sealed record SoundDot(SoundTarget Target, double Frequency, double Decibels, bool IsOn, string? Name);

/// <summary>All that the graph draws of the settings. Shown as set even while the equaliser is off: grey then.</summary>
/// <param name="Curve">The response at <see cref="GraphScale.Frequencies"/>, by the engine's own arithmetic.</param>
/// <param name="Share">The chosen point's own part of it.</param>
/// <param name="Range">The scale it needs.</param>
public sealed record SoundPicture(double[] Curve, IReadOnlyList<SoundDot> Dots, double[]? Share, double Range, bool IsLive)
{
    private static readonly double[] BandFrequencies = [.. SoundProfile.BandFrequencies];

    public static SoundPicture Of(EqualizerStore equalizer, ulong? chosen)
    {
        var settings = equalizer.Settings with { IsEnabled = true };
        var curve = equalizer.Response(settings, GraphScale.Frequencies);
        var isLive = equalizer.Settings.IsEnabled && !equalizer.IsComparing;
        if (settings.Mode == EqualizerMode.Graphic)
        {
            // Bass and treble lift the curve, and the dots with it.
            var places = equalizer.Response(settings, BandFrequencies);
            return new(curve, [.. places.Select((at, i) => new SoundDot(new SoundTarget.Band(i), BandFrequencies[i], at, true, null))],
                null, GraphScale.RangeFor(curve, places), isLive);
        }
        var dots = settings.Points.Select(point => new SoundDot(new SoundTarget.Point(point.Id), point.Frequency,
            point.Kind.HasGain() ? point.Gain : 0, point.IsEnabled, SoundWords.Region(point.Frequency))).ToList();
        var alone = settings.Points.Count > 1 ? settings.Points.FirstOrDefault(point => point.Id == chosen && point.IsEnabled) : null;
        return new(curve, dots,
            alone is null ? null : equalizer.Response(new SoundSettings(IsEnabled: true, Mode: EqualizerMode.Parametric, Points: [alone]), GraphScale.Frequencies),
            GraphScale.RangeFor(curve, dots.Select(dot => dot.Decibels), settings.Points.Any(point => point.IsEnabled && !point.Kind.HasGain())),
            isLive);
    }
}

/// <summary>
/// Where the points' names stand: beside their dot, clear of the other dots, the other names, the figures and the edge, and off
/// the curve where there is room.
/// </summary>
public static class DotNames
{
    /// <summary>The middle of each name, null for one that fits nowhere. <paramref name="first"/> chooses before the others do.</summary>
    public static GraphPlace?[] Places(IReadOnlyList<GraphPlace> dots, IReadOnlyList<GraphSize> sizes, double radius, int? first,
        GraphBox within, IEnumerable<GraphBox> taken, Func<double, double> curve)
    {
        List<GraphBox> full = [.. taken, .. dots.Select(dot => GraphBox.Around(dot, radius * 2, radius * 2))];
        var places = new GraphPlace?[dots.Count];
        foreach (var index in Enumerable.Range(0, dots.Count).OrderBy(i => i == first ? 0 : 1).ThenBy(i => dots[i].X))
        {
            var (dot, size) = (dots[index], sizes[index]);
            if (size.Width > within.Width) continue;
            var (up, aside) = (radius + 2 + size.Height / 2, radius + 4 + size.Width / 2);
            (double X, double Y)[] offsets =
            [
                (0, -up), (0, up), (aside, 0), (-aside, 0), (aside * 0.7, -up), (-aside * 0.7, -up), (aside * 0.7, up), (-aside * 0.7, up),
                (0, -up - size.Height), (0, up + size.Height), (0, -up - size.Height * 2), (0, up + size.Height * 2),
            ];
            (int Cost, GraphBox Frame)? best = null;
            for (var order = 0; order < offsets.Length; order++)
            {
                var frame = GraphBox.Around(new(dot.X + offsets[order].X, dot.Y + offsets[order].Y), size.Width, size.Height);
                // At the edge a name slides along it.
                frame = frame with { Left = Math.Clamp(frame.Left, within.Left, within.Right - size.Width) };
                if (frame.Top < within.Top || frame.Bottom > within.Bottom || full.Any(frame.Meets)) continue;
                var isCrossed = false;
                for (var x = frame.Left; x <= frame.Right && !isCrossed; x += 4)
                {
                    var y = curve(x);
                    isCrossed = frame.Top - 1 < y && y < frame.Bottom + 1;
                }
                var cost = order + (isCrossed ? 12 : 0);
                if (best is null || cost < best.Value.Cost) best = (cost, frame);
            }
            if (best is not { Frame: var found }) continue;
            full.Add(found with { Left = found.Left - 3, Width = found.Width + 6 });
            places[index] = new(found.MiddleX, found.MiddleY);
        }
        return places;
    }
}
