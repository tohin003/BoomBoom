using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

/// <summary>Where things stand on the equaliser's graph.</summary>
public class SoundGraphTests
{
    private static readonly GraphSize[] Sizes = [new(860, 270), new(343, 170)];

    [Fact]
    public void AFrequencyComesBackFromItsPlace()
    {
        foreach (var size in Sizes)
        {
            var scale = new GraphScale(size.Width, size.Height);
            foreach (var frequency in new double[] { 20, 32, 440, 1000, 16_000, 20_000 })
                Assert.Equal(1, scale.Frequency(scale.X(frequency)) / frequency, 6);
            Assert.Equal(scale.Plot.Left, scale.X(20), 6);
            Assert.Equal(scale.Plot.Right, scale.X(20_000), 6);
            Assert.Equal(20, scale.Frequency(-50), 6);
            Assert.Equal(20_000, scale.Frequency(size.Width + 50), 3);
        }
    }

    [Fact]
    public void AGainComesBackFromItsPlaceOnEveryScale()
    {
        foreach (var size in Sizes)
        foreach (var range in GraphScale.Ranges)
        {
            var scale = new GraphScale(size.Width, size.Height, range);
            foreach (var gain in new[] { -range, -2.5, 0, 1, range }) Assert.Equal(gain, scale.Decibels(scale.Y(gain)), 6);
            Assert.Equal(scale.Plot.Top, scale.Y(range), 6);
            Assert.InRange(scale.Y(100), 0, size.Height);
            Assert.InRange(scale.Y(double.NegativeInfinity), 0, size.Height);
        }
    }

    [Fact]
    public void TheScaleIsTheSmallestThatHoldsTheCurve()
    {
        Assert.Equal(6, GraphScale.RangeFor([0, 0], [0]));
        Assert.Equal(6, GraphScale.RangeFor([6.1, -3], [6]));
        Assert.Equal(12, GraphScale.RangeFor([2, -7], [0]));
        Assert.Equal(12, GraphScale.RangeFor([3, 1], [-9]));
        Assert.Equal(18, GraphScale.RangeFor([12.5], []));
        Assert.Equal(18, GraphScale.RangeFor([24], []));
        // A notch goes down without end; the scale stays with the rest.
        Assert.Equal(6, GraphScale.RangeFor([2, -90], [0, 2], isEndless: true));
    }

    [Fact]
    public void APressFindsTheNearestPointWithinReach()
    {
        var scale = new GraphScale(860, 270);
        EqualizerPoint[] points =
            [EqualizerPoints.New(frequency: 1000, gain: 3), EqualizerPoints.New(frequency: 1100, gain: 3), EqualizerPoints.New(PointKind.LowCut, 40, 5)];
        var second = scale.PlaceOf(points[1]);
        Assert.Equal(points[1], scale.PointAt(second with { X = second.X + 6 }, points, 26));
        Assert.Equal(points[0], scale.PointAt(second with { X = second.X - 9 }, points, 26));
        Assert.Null(scale.PointAt(second with { Y = second.Y + 40 }, points, 26));
        // A cut has no gain: its dot stands on the zero line.
        Assert.Equal(scale.Y(0), scale.PlaceOf(points[2]).Y);
    }

    [Fact]
    public void APressBetweenTheBandsTakesTheNearerOne()
    {
        var scale = new GraphScale(343, 170);
        foreach (var band in EqualizerStore.Bands)
        {
            Assert.Equal(band.Id, scale.BandAt(scale.X(band.Frequency) + 5));
            Assert.Equal(band.Id, scale.BandAt(scale.X(band.Frequency) - 5));
        }
        Assert.Equal(0, scale.BandAt(-20));
        Assert.Equal(9, scale.BandAt(999));
    }

    [Fact]
    public void TheCurveOfAnEqualiserThatIsOffIsDrawnGreyAndNotFlat()
    {
        var store = Sound.Store();
        store.Select(Sound.BuiltIn("rock"));
        var on = SoundPicture.Of(store, null);
        store.SetEnabled(false);
        var off = SoundPicture.Of(store, null);
        Assert.True(on.IsLive);
        Assert.False(off.IsLive);
        Assert.Equal(on.Curve, off.Curve);
        Assert.Equal(5, off.Dots[0].Decibels, 1);
    }

    [Fact]
    public void TheDotsOfTheBandsStandOnTheCurveWithBassAdded()
    {
        var store = Sound.Store();
        store.Select(Sound.BuiltIn("rock"));
        store.SetBass(4);
        var picture = SoundPicture.Of(store, null);
        Assert.Equal(12, picture.Range);
        foreach (var dot in picture.Dots)
        {
            var nearest = Enumerable.Range(0, 480).MinBy(i => Math.Abs(Math.Log(GraphScale.Frequencies[i] / dot.Frequency)));
            Assert.Equal(picture.Curve[nearest], dot.Decibels, 0.15);
        }
        Assert.True(picture.Dots[0].Decibels > store.Settings.Gains[0] + 3);
    }

    [Fact]
    public void AChosenPointShowsItsOwnPart()
    {
        var store = Sound.Store();
        store.SetMode(EqualizerMode.Parametric);
        foreach (var point in store.Settings.Points.ToList()) store.RemovePoint(point.Id);
        var bell = store.AddPoint(EqualizerPoints.New(frequency: 1000, gain: 6))!;
        Assert.Null(SoundPicture.Of(store, bell.Id).Share);
        store.AddPoint(EqualizerPoints.New(PointKind.Notch, 5000));
        var picture = SoundPicture.Of(store, bell.Id);
        Assert.Equal(6, picture.Share!.Max(), 1);
        Assert.Null(SoundPicture.Of(store, null).Share);
        // The notch goes far down and does not stretch the scale.
        Assert.Equal(6, picture.Range);
        Assert.Equal(["Voice", "Clarity"], picture.Dots.Select(dot => dot.Name));
    }

    /// <summary>Every built-in sound on a wide and a narrow graph: no name on another, on a dot, on the figures or past the edge.</summary>
    [Fact]
    public void NamesKeepClearOfEachOther()
    {
        foreach (var size in Sizes)
        foreach (var preset in EqualizerPreset.BuiltIn)
        {
            var store = Sound.Store();
            store.Select(preset);
            store.SetMode(EqualizerMode.Parametric);
            var picture = SoundPicture.Of(store, null);
            var scale = new GraphScale(size.Width, size.Height, picture.Range);
            GraphPlace[] dots = [.. store.Settings.Points.Select(scale.PlaceOf)];
            GraphSize[] names = [.. dots.Select(_ => new GraphSize(40, 13))];
            var bounds = new GraphBox(scale.Plot.Left, 0, scale.Plot.Width + 10, scale.Plot.Bottom + 6);
            var figure = new GraphBox(dots[2].X - 50, dots[2].Y - 32, 100, 18);
            var places = DotNames.Places(dots, names, 10, 2, bounds, [figure],
                x => scale.Y(picture.Curve[Math.Clamp((int)((x - scale.Plot.Left) / scale.Plot.Width * 479), 0, 479)]));
            Assert.All(places.Take(5), place => Assert.NotNull(place));
            GraphBox[] frames = [.. places.OfType<GraphPlace>().Select(place => GraphBox.Around(place, 40, 13))];
            for (var i = 0; i < frames.Length; i++)
            {
                Assert.True(bounds.Holds(frames[i]) && !frames[i].Meets(figure));
                Assert.DoesNotContain(dots, dot => frames[i].Meets(GraphBox.Around(dot, 18, 18)));
                Assert.DoesNotContain(frames.Skip(i + 1), frames[i].Meets);
            }
        }
    }
}
