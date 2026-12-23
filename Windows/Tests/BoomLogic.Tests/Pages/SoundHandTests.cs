using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

/// <summary>What a hand and the keyboard do on the equaliser's graph.</summary>
public class SoundHandTests
{
    private static readonly GraphScale Scale = new(860, 270, 12);
    private readonly TestLoop loop = new();
    private readonly EqualizerStore store;
    private readonly SoundHand hand;

    public SoundHandTests()
    {
        store = Sound.Store(time: loop);
        hand = new SoundHand(store, loop);
        store.State.Changed += _ => hand.Settle();
    }

    private static GraphPlace OnBand(int band, double decibels) => new(Scale.X(EqualizerStore.Bands[band].Frequency), Scale.Y(decibels));

    private SoundTarget? Tap(GraphPlace place)
    {
        hand.Press(place, Scale);
        return hand.Release(place, Scale);
    }

    private EqualizerPoint Only(PointKind kind = PointKind.Bell, double frequency = 1000, double gain = 3)
    {
        store.SetMode(EqualizerMode.Parametric);
        foreach (var point in store.Settings.Points.ToList()) store.RemovePoint(point.Id);
        return store.AddPoint(EqualizerPoints.New(kind, frequency, gain))!;
    }

    [Fact]
    public void ADragUpwardMovesTheBandFromWhereItIs()
    {
        store.SetGain(2, 3);
        // Pressed far from the dot: it does not jump there.
        var start = OnBand(3, -6);
        hand.Press(start, Scale);
        Assert.Equal(3, hand.ActiveBand);
        hand.Move(start with { Y = start.Y - 2 }, Scale);
        Assert.Equal(2, store.Settings.Gains[3]);
        hand.Move(start with { Y = start.Y - 4 * Scale.PerDecibel }, Scale);
        Assert.Equal(6, store.Settings.Gains[3], 0.051);
        // Sideways after that changes nothing else.
        hand.Move(new(start.X + 300, start.Y - 4 * Scale.PerDecibel), Scale);
        Assert.All(store.Settings.Gains.Where((_, i) => i != 3), gain => Assert.Equal(0, gain));
        hand.Move(start with { Y = -5000 }, Scale);
        Assert.Equal(12, store.Settings.Gains[3]);
        hand.Release(start, Scale);
        Assert.Equal(new SoundTouch.Idle(), hand.Touch.Value);
        Assert.Null(hand.ActiveBand);
    }

    [Fact]
    public void ADragSidewaysDrawsACurveWithoutGaps()
    {
        hand.Press(OnBand(1, 0), Scale);
        hand.Move(OnBand(5, 8), Scale);
        Assert.Equal([0, 0, 2, 4, 6, 8, 0, 0, 0, 0], store.Settings.Gains.Select(gain => Math.Round((double)gain, 1)));
        hand.Move(OnBand(4, -3), Scale);
        Assert.Equal(-3, store.Settings.Gains[4], 0.051);
    }

    [Fact]
    public void ADrawnBandLandsUnderTheHandWithBassOnToo()
    {
        store.SetBass(6);
        hand.Press(OnBand(0, 4), Scale);
        hand.Move(OnBand(1, 4), Scale);
        var dot = SoundPicture.Of(store, null).Dots[1];
        Assert.Equal(4, dot.Decibels, 0.6);
        Assert.True(store.Settings.Gains[1] < 1);
    }

    [Fact]
    public void ADoubleClickSetsABandToZeroAndTwoSlowClicksDoNot()
    {
        store.SetGain(5, 2);
        Tap(OnBand(2, 0));
        loop.Advance(600);
        Tap(OnBand(2, 0));
        Assert.Equal(5, store.Settings.Gains[2]);
        loop.Advance(200);
        Tap(OnBand(2, 0));
        Assert.Equal(0, store.Settings.Gains[2]);
    }

    [Fact]
    public void ADoubleClickOnAnEmptyPlaceAddsAPointAndChoosesIt()
    {
        var point = Only();
        var place = new GraphPlace(Scale.X(5000), Scale.Y(-6));
        Assert.Null(Tap(place));
        loop.Advance(150);
        var added = Assert.IsType<SoundTarget.Point>(Tap(place));
        Assert.Equal(added.Id, hand.Chosen.Value);
        Assert.Equal(2, store.Settings.Points.Count);
        Assert.Equal(5000, hand.ChosenPoint!.Frequency, 0.5);
        Assert.Equal(-6, hand.ChosenPoint.Gain, 6);
        // One click on nothing lets go of it.
        loop.Advance(1000);
        Tap(new(Scale.X(100), Scale.Y(9)));
        Assert.Null(hand.Chosen.Value);
        Assert.Contains(point, store.Settings.Points);
    }

    [Fact]
    public void ADragMovesAPointWithoutAJump()
    {
        var point = Only();
        var dot = Scale.PlaceOf(point);
        var start = new GraphPlace(dot.X + 8, dot.Y + 6);
        Assert.Equal(new SoundTarget.Point(point.Id), hand.Press(start, Scale));
        hand.Move(new(start.X + Scale.X(2000) - Scale.X(1000), start.Y + 5 * Scale.PerDecibel), Scale);
        var moved = store.Settings.Points[0];
        Assert.Equal(2000, moved.Frequency, 1.0);
        Assert.Equal(-2, moved.Gain, 0.051);
        Assert.Equal(point.Id, hand.Chosen.Value);
        // Gone while it is held: the hand holds nothing.
        store.RemovePoint(point.Id);
        Assert.Equal(new SoundTouch.Idle(), hand.Touch.Value);
        Assert.Null(hand.Chosen.Value);
        hand.Move(start, Scale);
        Assert.Empty(store.Settings.Points);
    }

    [Fact]
    public void ACutKeepsToTheZeroLine()
    {
        var point = Only(PointKind.LowCut, 60, 0);
        var dot = Scale.PlaceOf(point);
        hand.Press(dot, Scale);
        hand.Move(new(dot.X + 80, dot.Y - 60), Scale);
        Assert.True(store.Settings.Points[0].Frequency > 60);
        Assert.Equal(0, store.Settings.Points[0].Gain);
        hand.Key(new SoundTarget.Point(point.Id), SoundKey.Up);
        Assert.Equal(0, store.Settings.Points[0].Gain);
    }

    [Fact]
    public void ThereAreNeverMoreThanSixteen()
    {
        Only();
        for (var i = 0; i < 30; i++) hand.AddPoint();
        Assert.Equal(16, store.Settings.Points.Count);
        Assert.Null(hand.AddPoint());
        // Each in the widest gap: no two lie on each other.
        var places = store.Settings.Points.Select(point => Scale.X(point.Frequency)).Order().ToList();
        Assert.All(places.Zip(places.Skip(1)), pair => Assert.True(pair.Second - pair.First > 16));
        // Neither does a double click.
        var empty = new GraphPlace(places[3] + 20, Scale.Y(10));
        Tap(empty);
        Assert.Null(Tap(empty));
        Assert.Equal(16, store.Settings.Points.Count);
    }

    [Fact]
    public void TheKeyboardDoesAllOfItOnTheBands()
    {
        var band = new SoundTarget.Band(8);
        Assert.Equal(new SoundTarget.Band(9), hand.Key(band, SoundKey.Right).Next);
        Assert.Equal(new SoundTarget.Band(9), hand.Key(new SoundTarget.Band(9), SoundKey.Right).Next);
        hand.Key(band, SoundKey.Up);
        hand.Key(band, SoundKey.PageUp);
        Assert.Equal(3.5f, store.Settings.Gains[8]);
        for (var i = 0; i < 9; i++) hand.Key(band, SoundKey.PageUp);
        Assert.Equal(12, store.Settings.Gains[8]);
        hand.Key(band, SoundKey.Zero);
        Assert.Equal(0, store.Settings.Gains[8]);
        Assert.False(hand.Key(band, SoundKey.Add).IsHandled);
    }

    [Fact]
    public void TheKeyboardDoesAllOfItOnThePoints()
    {
        var point = Only();
        var target = new SoundTarget.Point(point.Id);
        hand.Key(target, SoundKey.Up);
        hand.Key(target, SoundKey.Right);
        hand.Key(target, SoundKey.PageUp);
        var moved = store.Settings.Points[0];
        Assert.Equal((3.5, 1060.0, 1.2), (moved.Gain, moved.Frequency, moved.Q));

        var added = Assert.IsType<SoundTarget.Point>(hand.Key(target, SoundKey.Add).Next);
        Assert.NotEqual(target, added);
        var isLeft = store.Settings.Points.First(it => it.Id == added.Id).Frequency < 1060;
        Assert.Equal(target, hand.Key(added, isLeft ? SoundKey.Right : SoundKey.Left, isControl: true).Next);
        Assert.Equal(target, hand.Key(added, SoundKey.Remove).Next);
        Assert.Null(hand.Key(target, SoundKey.Remove).Next);
        Assert.Empty(store.Settings.Points);
        Assert.False(hand.Key(target, SoundKey.Up).IsHandled);
    }

    [Fact]
    public void WritingTheSameValueAgainDoesNotTurnTheSoundOn()
    {
        var point = Only();
        store.SetEnabled(false);
        hand.SetPoint(point);
        hand.SetPoint(point with { Q = double.NaN });
        Assert.False(store.Settings.IsEnabled);
        hand.SetPoint(point with { Gain = 4 });
        Assert.True(store.Settings.IsEnabled);
    }

    [Fact]
    public void TheWheelStaysWithinTheRange()
    {
        var point = Only();
        for (var i = 0; i < 60; i++) hand.Sharpen(point.Id, 1.12);
        Assert.Equal(EqualizerPoints.QRange.Max, store.Settings.Points[0].Q);
        for (var i = 0; i < 90; i++) hand.Sharpen(point.Id, 1 / 1.12);
        Assert.Equal(EqualizerPoints.QRange.Min, store.Settings.Points[0].Q);
        Assert.Equal(point.Id, hand.Chosen.Value);
    }

    [Fact]
    public void AnotherModeEndsTheHold()
    {
        hand.Press(OnBand(3, 0), Scale);
        store.SetMode(EqualizerMode.Parametric);
        Assert.Equal(new SoundTouch.Idle(), hand.Touch.Value);
    }
}
