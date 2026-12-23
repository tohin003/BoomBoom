using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>From Android's SeparationTests.</summary>
public class SeparationTests
{
    private sealed class SeparationSink : ISoundProcessing
    {
        public List<float> Told { get; } = [];
        public void Apply(SoundProfile profile) { }
        public void SetSeparation(float amount) => Told.Add(amount);
        public SoundLevels TakeLevels() => default;
        public SoundLoudness? Loudness => null;
        public float[] Spectrum(int bands) => new float[bands];
    }

    private static void GoToLaptop(EqualizerStore store) => store.OutputChanged("Speakers", isOwnSpeaker: true);

    [Theory]
    [InlineData("Headphones")]
    // One endpoint for loudspeakers and jack: the same name.
    [InlineData("Speakers")]
    [InlineData(null)]
    public void OnlyTheComputersOwnLoudspeakersAreSeparated(string? other)
    {
        var sink = new SeparationSink();
        var store = Sound.Store(sink: sink);
        store.OutputChanged(other);
        Assert.Equal([0f], sink.Told);
        GoToLaptop(store);
        Assert.Equal(1f, sink.Told[^1]);
        Assert.True(store.IsOnOwnSpeakers);
        store.OutputChanged(other);
        Assert.Equal(0f, sink.Told[^1]);
        Assert.False(store.IsOnOwnSpeakers);
    }

    [Fact]
    public void SwitchedOffStaysOffAndIsRemembered()
    {
        var storage = new InMemoryKeyValueStore();
        var sink = new SeparationSink();
        var store = Sound.Store(storage, sink);
        Assert.True(store.IsSeparationEnabled);
        GoToLaptop(store);
        store.SetSeparationEnabled(false);
        Assert.Equal(0f, sink.Told[^1]);

        var later = new SeparationSink();
        var again = Sound.Store(storage, later);
        GoToLaptop(again);
        Assert.False(again.IsSeparationEnabled);
        Assert.Equal([0f], later.Told);

        again.OutputChanged("Buds");
        again.SetSeparationEnabled(true);
        Assert.Equal([0f], later.Told);
        GoToLaptop(again);
        Assert.Equal([0f, 1f], later.Told);
    }

    [Fact]
    public void OriginalIsHeardWithoutItAlsoAfterASettingChangedWhileHeld()
    {
        var sink = new SeparationSink();
        var store = Sound.Store(sink: sink);
        GoToLaptop(store);
        store.SetComparing(true);
        Assert.Equal(0f, sink.Told[^1]);
        store.SetComparing(false);
        Assert.Equal(1f, sink.Told[^1]);
        store.SetComparing(true);
        store.SetBass(3);
        Assert.Equal(1f, sink.Told[^1]);
    }

    [Fact]
    public void ASinkAttachedLaterIsToldAndTheSameAmountNotTwice()
    {
        var store = Sound.Store();
        GoToLaptop(store);
        var sink = new SeparationSink();
        store.Attach(sink);
        Assert.Equal([1f], sink.Told);
        store.SetBass(2);
        store.OutputChanged("Speakers (2)", isOwnSpeaker: true);
        store.SetSeparationEnabled(true);
        Assert.Equal([1f], sink.Told);
        var next = new SeparationSink();
        store.Attach(next);
        Assert.Equal([1f], next.Told);
    }

    [Fact]
    public void PresetsResetAndTheSoundOfEachOutputLeaveTheSwitchAlone()
    {
        var sink = new SeparationSink();
        var store = Sound.Store(sink: sink);
        GoToLaptop(store);
        store.SetKeepsSoundPerOutput(true);
        store.SetSeparationEnabled(false);
        store.Select(EqualizerPreset.BuiltIn[1]);
        store.OutputChanged("Buds");
        store.SetBass(4);
        GoToLaptop(store);
        store.Reset();
        Assert.False(store.IsSeparationEnabled);
        Assert.Equal([0f, 1f, 0f], sink.Told);
    }

    [Theory]
    [InlineData(290.0, 13.4)] // 13 inch
    [InlineData(309.0, 14.3)] // 14 inch
    [InlineData(345.0, 16.0)] // 16 inch
    [InlineData(null, 14.0)]
    [InlineData(0.0, 14.0)]
    [InlineData(520.0, 14.0)] // not a laptop's
    [InlineData(double.NaN, 14.0)]
    public void TheAngleComesFromTheScreensWidth(double? millimetres, double degrees) =>
        Assert.Equal(degrees, EqualizerStore.SpeakerDegrees(millimetres), 0.1);
}
