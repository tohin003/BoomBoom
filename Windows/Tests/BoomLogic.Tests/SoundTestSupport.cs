using System.Globalization;
using System.Text;
using BoomBoom.Logic;

namespace BoomBoom.Logic.Tests;

internal sealed class RecordingSink : ISoundProcessing
{
    public List<SoundProfile> All { get; } = [];
    public SoundProfile Last => All[^1];
    public SoundLevels Levels { get; set; }
    public SoundLoudness? Loudness { get; set; }
    public float SpectrumValue { get; set; } = -30;
    public void Apply(SoundProfile profile) => All.Add(profile);
    public SoundLevels TakeLevels() => Levels;
    public float[] Spectrum(int bands) => [.. Enumerable.Repeat(SpectrumValue, bands)];
}

/// <summary>A key-value store that can say which keys it holds.</summary>
internal sealed class RecordingStorage : IKeyValueStore
{
    private readonly InMemoryKeyValueStore inner = new();
    public HashSet<string> Keys { get; } = [];
    public string? GetString(string key) => inner.GetString(key);
    public bool? GetBoolean(string key) => inner.GetBoolean(key);
    public long? GetLong(string key) => inner.GetLong(key);
    public void Set(string key, string value) { Keys.Add(key); inner.Set(key, value); }
    public void Set(string key, bool value) { Keys.Add(key); inner.Set(key, value); }
    public void Set(string key, long value) { Keys.Add(key); inner.Set(key, value); }
    public void Remove(string key) { Keys.Remove(key); inner.Remove(key); }
}

internal static class Sound
{
    public static readonly ISoundMath Math = new ManagedSoundMath();

    public static EqualizerStore Store(IKeyValueStore? storage = null, ISoundProcessing? sink = null, TimeProvider? time = null)
    {
        var store = new EqualizerStore(storage ?? new InMemoryKeyValueStore(), Math, time);
        if (sink is not null) store.Attach(sink);
        return store;
    }

    public static EqualizerPreset BuiltIn(string id) => EqualizerPreset.BuiltIn.First(p => p.Id == id);

    public static string[] Content(IEnumerable<EqualizerPoint> points) => [.. points.Select(p => string.Create(
        CultureInfo.InvariantCulture, $"{p.Kind} {p.Frequency:0.0########} {p.Gain:0.0########} {p.Q:0.0#######} {p.IsEnabled}"))];

    public static byte[] Utf8(string text) => Encoding.UTF8.GetBytes(text);
}
