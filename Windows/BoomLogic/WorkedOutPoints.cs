namespace BoomBoom.Logic;

/// <summary>
/// The dots that sound as the ten sliders do, for a listener who opens the parametric equaliser with a sound already made.
/// </summary>
public static class WorkedOutPoints
{
    private const int Most = 10;
    private const double Tolerance = 0.6;

    private static readonly (PointKind Kind, double Frequency, double Q)[] Handles =
    [
        (PointKind.LowShelf, 68, 0.77), (PointKind.Bell, 130, 0.67), (PointKind.Bell, 743, 0.42),
        (PointKind.Bell, 4428, 0.54), (PointKind.HighShelf, 9000, 0.77),
    ];

    private static readonly double[] Places = [.. Enumerable.Range(0, 74).Select(i => 30 * Math.Pow(16_000.0 / 30, i / 73.0))];

    public static IReadOnlyList<EqualizerPoint> For(IReadOnlyList<float> gains, ISoundMath math)
    {
        var wanted = math.Response(new SoundProfile { IsEnabled = true, BandGains = gains }, Places);
        var shapes = Handles.ToList();
        while (true)
        {
            var (points, sum) = Fitted(shapes, wanted, math);
            var worst = 0;
            for (var i = 1; i < Places.Length; i++)
            {
                if (Math.Abs(wanted[i] - sum[i]) > Math.Abs(wanted[worst] - sum[worst])) worst = i;
            }
            if (shapes.Count >= Most || Math.Abs(wanted[worst] - sum[worst]) <= Tolerance)
            {
                return [.. points.Select(p => p with { Gain = Math.Round(p.Gain * 10, MidpointRounding.AwayFromZero) / 10 })];
            }
            shapes.Add((PointKind.Bell, Math.Round(Places[worst], MidpointRounding.AwayFromZero), 1.4));
        }
    }

    /// <summary>The working-out of an untouched set of bands: the points, and what they were made from.</summary>
    public static SoundSettings WorkOutPoints(this SoundSettings settings, ISoundMath math) =>
        settings with { Points = For(settings.Gains, math), PointsFrom = settings.Gains };

    /// <summary>Points the listener has not touched follow the sliders.</summary>
    public static SoundSettings BringPointsUpToDate(this SoundSettings settings, ISoundMath math) =>
        settings.Mode == EqualizerMode.Parametric
        && (settings.Points.Count == 0 || (settings.PointsFrom is { } from && !from.SequenceEqual(settings.Gains)))
            ? settings.WorkOutPoints(math)
            : settings;

    /// <summary>The gains for these shapes that come closest, by a few rounds of least squares.</summary>
    private static (EqualizerPoint[] Points, double[] Sum) Fitted(
        List<(PointKind Kind, double Frequency, double Q)> shapes, double[] wanted, ISoundMath math)
    {
        var points = shapes.Select((s, i) => new EqualizerPoint((ulong)i + 1, s.Kind, true, s.Frequency, 0, s.Q)).ToArray();
        double[] Response(EqualizerPoint point) =>
            math.Response(new SoundProfile { IsEnabled = true, Mode = EqualizerMode.Parametric, Points = [point] }, Places);
        double[] Sum(double[][] each) => [.. Places.Select((_, i) => each.Sum(one => one[i]))];

        for (var round = 0; round < 4; round++)
        {
            var now = points.Select(Response).ToArray();
            var sum = Sum(now);
            double[] missing = [.. wanted.Select((value, i) => value - sum[i])];
            var slopes = points.Select((point, index) =>
            {
                var step = point.Gain < 17 ? 0.1 : -0.1;
                var more = Response(point with { Gain = point.Gain + step });
                return more.Select((value, i) => (value - now[index][i]) / step).ToArray();
            }).ToArray();
            var change = Solve(slopes, missing);
            for (var i = 0; i < points.Length; i++)
            {
                if (double.IsFinite(change[i])) points[i] = EqualizerPoints.Clamped(points[i] with { Gain = points[i].Gain + change[i] });
            }
        }
        return (points, Sum(points.Select(Response).ToArray()));
    }

    /// <summary>The normal equations, barely damped, by Gauss-Jordan.</summary>
    private static double[] Solve(double[][] slopes, double[] missing)
    {
        static double Dot(double[] a, double[] b) => a.Zip(b, (x, y) => x * y).Sum();
        var count = slopes.Length;
        var rows = slopes.Select((row, i) =>
            slopes.Select((other, j) => Dot(row, other) + (i == j ? 1e-6 : 0)).Append(Dot(row, missing)).ToArray()).ToArray();
        for (var column = 0; column < count; column++)
        {
            for (var row = 0; row < count; row++)
            {
                if (row == column) continue;
                var factor = rows[row][column] / rows[column][column];
                for (var k = column; k <= count; k++) rows[row][k] -= factor * rows[column][k];
            }
        }
        return [.. rows.Select((row, i) => row[count] / row[i])];
    }
}
