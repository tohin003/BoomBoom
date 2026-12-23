using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

public class SoundWordsTests
{
    [Fact]
    public void FiguresReadAsAListenerWouldSayThem()
    {
        Assert.Equal("1.23 kHz", SoundWords.Hertz(1234));
        Assert.Equal("1 kHz", SoundWords.Hertz(999.7));
        Assert.Equal("98 Hz", SoundWords.Hertz(98.44));
        Assert.Equal("16 kHz", SoundWords.Hertz(16_000));
        Assert.Equal("−2.0", SoundWords.Gain(-2));
        Assert.Equal("+3.5", SoundWords.Gain(3.5f));
        Assert.Equal("0.0", SoundWords.Gain(-0.04));
        Assert.Equal("plus 3 decibels", SoundWords.SpokenDecibels(3));
        Assert.Equal("minus 1 decibel", SoundWords.SpokenDecibels(-1));
        Assert.Equal(12.3, SoundWords.Tidy(12.3456));
        Assert.Equal(["Deep bass", "Bass", "Warmth", "Voice", "Clarity", "Sparkle"],
            new double[] { 30, 68, 130, 743, 4428, 9000 }.Select(SoundWords.Region));
    }

    [Fact]
    public void TheLoudnessIsWhatWasMeasuredAndNothingElse()
    {
        Assert.Equal("Loudness is measured while music plays", SoundWords.Loudness(null));
        Assert.Equal("Loudness is measured while music plays", SoundWords.Loudness(new(float.NegativeInfinity, float.NegativeInfinity)));
        Assert.Equal("The amplifier adds 5.2 dB", SoundWords.Loudness(new(-14, -8.76f)));
        Assert.Equal("The amplifier adds nothing", SoundWords.Loudness(new(-14, -14.02f)));
        Assert.Equal("0.3 dB taken off to stay clean", SoundWords.Loudness(new(-14, -14.31f)));
    }

    [Fact]
    public void MetersInWords()
    {
        Assert.Equal("Left silent, right silent peak", SoundWords.Output(new MeterState()));
        Assert.Equal("Left −12 dB, right 0 dB peak, clipping", SoundWords.Output(new MeterState(Left: -12.2f, Right: 0, IsClipping: true)));
        Assert.Equal("Nothing held back", SoundWords.HeldBack(0.4f));
        Assert.Equal("3 dB held back", SoundWords.HeldBack(2.6f));
        Assert.Equal(0, SoundWords.MeterPlace(-90));
        Assert.Equal(1, SoundWords.MeterPlace(6));
    }

    [Fact]
    public void EverySliderReadsWhatItWroteAndTurnsTheSoundOn()
    {
        foreach (var control in SoundControl.All)
        {
            var store = Sound.Store();
            Assert.Equal(control.Rest, control.ValueIn(store.Settings));
            var value = SoundControl.Settled(control.Max * 0.5, control.Min, control.Max, 99, control.Step);
            control.Apply(value, store);
            Assert.True(store.Settings.IsEnabled);
            Assert.Equal(value, control.ValueIn(store.Settings), 4);
            control.Apply(control.Rest, store);
            Assert.Equal(control.Rest, control.ValueIn(store.Settings));
        }
    }

    [Fact]
    public void SlidersSayTheirValueAndHoldLightlyAtRest()
    {
        Assert.Equal(["Centre", "L 25%", "R 100%"], new[] { 0, -0.25, 1 }.Select(SoundControl.Balance.Words));
        Assert.Equal(["Mono", "100%", "130%"], new[] { 0, 1, 1.3 }.Select(SoundControl.Width.Words));
        Assert.Equal(["Off", "40%"], new[] { 0, 0.4 }.Select(SoundControl.Air.Words));
        Assert.Equal("+6.0 dB", SoundControl.Boost.Words(6));
        Assert.Equal(0, SoundControl.Settled(0.3, -12, 12, 0, 0.1));
        Assert.Equal(1, SoundControl.Settled(1.02, 0, 2, 1, 0.01));
        // One press of an arrow key always gets away from the resting place.
        foreach (var control in SoundControl.All)
        {
            var next = SoundControl.Settled(control.Rest + control.SmallStep, control.Min, control.Max, control.Rest, control.Step);
            Assert.Equal(control.Rest + control.SmallStep, next, 6);
        }
    }

    [Fact]
    public void TheMadeUpSoundMoves()
    {
        var loop = new TestLoop();
        loop.Run(() =>
        {
            var store = Sound.Store(time: loop);
            SoundPreview.Start(store, loop);
            Assert.True(store.IsOnOwnSpeakers);
            store.StartMetering();
            loop.Advance(200);
            var first = SoundWords.Output(store.Meter.State.Value);
            loop.Advance(300);
            Assert.NotEqual(first, SoundWords.Output(store.Meter.State.Value));
            store.StopMetering();
            Assert.Equal("Left silent, right silent peak", SoundWords.Output(store.Meter.State.Value));
        });
    }
}
