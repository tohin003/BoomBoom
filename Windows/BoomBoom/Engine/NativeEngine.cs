using System.Text;
using BoomBoom.Logic;

namespace BoomBoom.Engine;

/// <summary>The engine in boomengine.dll. There is one in the process, whichever object asks; any thread may.</summary>
public sealed unsafe class NativeEngine : INativeEngine
{
    /// <summary>Throws when boomengine.dll is missing or was built for another version of the app.</summary>
    public NativeEngine() => NativeMethods.Check();

    public ITrack CreateTrack()
    {
        var handle = NativeMethods.TrackCreate();
        return handle.IsInvalid ? throw new OutOfMemoryException() : new NativeTrack(handle);
    }

    public ITrack? LoadTrack(string path)
    {
        var bytes = Encoding.UTF8.GetBytes(path);
        var handle = NativeMethods.TrackLoad(bytes, bytes.Length);
        return handle.IsInvalid ? null : new NativeTrack(handle);
    }

    public IDemuxer? CreateDemuxer(string mimeType)
    {
        var bytes = Encoding.UTF8.GetBytes(mimeType);
        var handle = NativeMethods.DemuxerCreate(bytes, bytes.Length);
        return handle.IsInvalid ? null : new NativeDemuxer(handle);
    }

    public bool StartOutput() => NativeMethods.StartOutput();
    public void StopOutput() => NativeMethods.StopOutput();

    public void Load(ITrack track, long item, double seconds, bool autoplay, float gain) =>
        NativeMethods.Load(HandleOf(track), item, seconds, autoplay, gain);

    public void SetNext(ITrack? track, long item, float gain)
    {
        if (track is null) NativeMethods.ClearNext(0, item, gain);
        else NativeMethods.SetNext(HandleOf(track), item, gain);
    }

    public void Play() => NativeMethods.Play();
    public void Pause() => NativeMethods.Pause();
    public void Seek(double seconds) => NativeMethods.Seek(seconds);
    public void Stop() => NativeMethods.Stop();
    public void SetItemGain(long item, float gain) => NativeMethods.SetItemGain(item, gain);
    public void SetLevel(float gain) => NativeMethods.SetLevel(gain);
    public double Position => NativeMethods.Position();

    public OutputInfo OutputInfo
    {
        get
        {
            NativeMethods.OutputInfoData data = default;
            NativeMethods.OutputInfo(&data);
            var name = data.NameLength > 0 ? Encoding.UTF8.GetString(data.Name, data.NameLength) : null;
            return new OutputInfo(
                data.Running != 0, data.HasDevice != 0, name, data.SampleRate, data.NativeRate, data.Resampled != 0,
                data.Channels, data.BufferFrames, data.Underruns, data.Frames, data.SoundingFrames, data.Reopens,
                data.OwnSpeakers != 0);
        }
    }

    public IReadOnlyList<PipelineEvent> PollEvents(int timeoutMilliseconds)
    {
        var data = stackalloc NativeMethods.EventData[NativeMethods.MostEvents];
        var count = NativeMethods.PollEvents(timeoutMilliseconds, data, NativeMethods.MostEvents);
        if (count <= 0) return [];
        var events = new PipelineEvent[count];
        for (var i = 0; i < count; i++)
        {
            var item = data[i].Item;
            events[i] = data[i].Kind switch
            {
                1 => new PipelineEvent.Playing(item),
                2 => new PipelineEvent.Advanced(item),
                3 => new PipelineEvent.Waiting(item),
                4 => new PipelineEvent.Ended(item),
                5 => new PipelineEvent.Failed(item, "This song's audio format isn't supported."),
                _ => new PipelineEvent.Failed(item, "This song's audio couldn't be decoded."),
            };
        }
        return events;
    }

    public void ApplySound(SoundProfile profile)
    {
        var sound = DataOf(profile);
        NativeMethods.ApplySound(&sound);
    }

    /// <summary>Heard only while the output says <c>IsOwnSpeaker</c>, whatever is asked for here.</summary>
    public void SetSeparation(float amount, float degrees) => NativeMethods.SetSeparation(amount, degrees);

    public SoundLevels TakeLevels()
    {
        NativeMethods.LevelsData data = default;
        NativeMethods.TakeLevels(&data);
        return new SoundLevels(data.PeakLeft, data.PeakRight, data.RmsLeft, data.RmsRight, data.GainReduction);
    }

    public SoundLoudness? Loudness
    {
        get
        {
            float before, after;
            return NativeMethods.Loudness(&before, &after) ? new SoundLoudness(before, after) : null;
        }
    }

    public float[] Spectrum(int bands)
    {
        var decibels = new float[bands];
        NativeMethods.Spectrum(decibels, bands);
        return decibels;
    }

    public double[] Response(SoundProfile profile, double[] frequencies)
    {
        var sound = DataOf(profile);
        var decibels = new double[frequencies.Length];
        NativeMethods.CurveResponse(&sound, frequencies, decibels, frequencies.Length);
        return decibels;
    }

    public double PeakResponse(SoundProfile profile)
    {
        var sound = DataOf(profile);
        return NativeMethods.CurvePeak(&sound);
    }

    internal static TrackHandle HandleOf(ITrack track) =>
        track is NativeTrack native ? native.Handle : throw new ArgumentException("Not a track of this engine.", nameof(track));

    private static byte Byte(bool value) => value ? (byte)1 : (byte)0;

    private static NativeMethods.SoundData DataOf(SoundProfile profile)
    {
        var points = Math.Min(profile.Points.Count, EqualizerPoint.Limit);
        var sound = new NativeMethods.SoundData
        {
            Enabled = Byte(profile.IsEnabled),
            Preamp = profile.Preamp,
            Headroom = profile.Headroom,
            Bass = profile.BassGain,
            Treble = profile.TrebleGain,
            Boost = profile.Boost,
            Limiter = Byte(profile.IsLimiterEnabled),
            Balance = profile.Balance,
            Width = profile.Width,
            DeepBass = profile.DeepBass,
            Air = profile.Air,
            Crossfeed = profile.Crossfeed,
            Spatial = profile.IsSpatial ? 1 : 0,
            Mode = profile.Mode == EqualizerMode.Parametric ? 1 : 0,
            PointCount = (uint)points,
            Full = Byte(profile.IsFullSound),
        };
        for (var band = 0; band < Math.Min(profile.BandGains.Count, SoundProfile.BandCount); band++)
            sound.BandGains[band] = profile.BandGains[band];
        for (var i = 0; i < points; i++)
        {
            var point = profile.Points[i];
            sound.Points[i] = new NativeMethods.PointData
            {
                Id = point.Id,
                Kind = (int)point.Kind,
                Enabled = Byte(point.IsEnabled),
                Frequency = point.Frequency,
                Gain = point.Gain,
                Q = point.Q,
            };
        }
        return sound;
    }
}
