using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using BoomBoom.Logic;
using Microsoft.Win32.SafeHandles;

namespace BoomBoom.Engine;

/// <summary>One count of a track. The engine holds its own while it plays, so this may go at any time.</summary>
internal sealed class TrackHandle() : SafeHandleZeroOrMinusOneIsInvalid(ownsHandle: true)
{
    protected override bool ReleaseHandle()
    {
        NativeMethods.TrackRelease(handle);
        return true;
    }
}

internal sealed class DemuxerHandle() : SafeHandleZeroOrMinusOneIsInvalid(ownsHandle: true)
{
    protected override bool ReleaseHandle()
    {
        NativeMethods.DemuxerRelease(handle);
        return true;
    }
}

/// <summary>The functions of Android/core/src/c_api.rs, which says what each answers. The structs are laid out as
/// there; <see cref="Check"/> compares the sizes when the engine is made.</summary>
internal static unsafe partial class NativeMethods
{
    // Not "boomcore": Windows would take it for BoomCore.dll, the app's own library beside it.
    private const string Library = "boomengine";
    private const uint Version = 2;
    internal const int MostEvents = 512;

    [StructLayout(LayoutKind.Sequential)]
    internal struct TrackInfoData
    {
        public double SampleRate;
        public double Duration;
        public long LeadIn;
        public int Codec;
        public int Timescale;
        public int Channels;
        public int StatedPacketDuration;
        public int PacketDuration;
        public int ExpectedPacketCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct OutputInfoData
    {
        public long Underruns;
        public long Frames;
        public long SoundingFrames;
        public long Reopens;
        public int SampleRate;
        public int NativeRate;
        public int Channels;
        public int BufferFrames;
        public int Running;
        public int HasDevice;
        public int Resampled;
        public int OwnSpeakers;
        public int NameLength;
        public fixed byte Name[256];
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct EventData
    {
        public long Item;
        public int Kind;
        public int Reserved;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct PointData
    {
        public ulong Id;
        public int Kind;
        public byte Enabled;
        public double Frequency;
        public double Gain;
        public double Q;
    }

    [InlineArray(EqualizerPoint.Limit)]
    internal struct PointsData
    {
        private PointData first;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct SoundData
    {
        public byte Enabled;
        public fixed float BandGains[SoundProfile.BandCount];
        public float Preamp;
        public float Headroom;
        public float Bass;
        public float Treble;
        public float Boost;
        public byte Limiter;
        public float Balance;
        public float Width;
        public float DeepBass;
        public float Air;
        public float Crossfeed;
        public float Spatial;
        public int Mode;
        public uint PointCount;
        public PointsData Points;
        public byte Full;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct LevelsData
    {
        public float PeakLeft;
        public float PeakRight;
        public float RmsLeft;
        public float RmsRight;
        public float GainReduction;
    }

    /// <summary>Refuses a library that was built from another version of c_api.rs: it would read the wrong memory.</summary>
    internal static void Check()
    {
        ReadOnlySpan<int> sizes =
        [
            sizeof(TrackInfoData), sizeof(OutputInfoData), sizeof(EventData),
            sizeof(SoundData), sizeof(PointData), sizeof(LevelsData),
        ];
        var fits = AbiVersion() == Version;
        for (var kind = 0; fits && kind < sizes.Length; kind++) fits = SizeOf(kind) == sizes[kind];
        if (!fits) throw new InvalidOperationException("boomengine.dll belongs to another version of the app.");
    }

    [LibraryImport(Library, EntryPoint = "boom_abi_version")]
    private static partial uint AbiVersion();

    [LibraryImport(Library, EntryPoint = "boom_sizeof")]
    private static partial int SizeOf(int kind);

    [LibraryImport(Library, EntryPoint = "boom_track_create")]
    internal static partial TrackHandle TrackCreate();

    [LibraryImport(Library, EntryPoint = "boom_track_load")]
    internal static partial TrackHandle TrackLoad(ReadOnlySpan<byte> path, int length);

    [LibraryImport(Library, EntryPoint = "boom_track_release")]
    internal static partial void TrackRelease(nint track);

    [LibraryImport(Library, EntryPoint = "boom_track_info")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool TrackInfo(TrackHandle track, TrackInfoData* info);

    [LibraryImport(Library, EntryPoint = "boom_track_held_packets")]
    internal static partial int TrackHeldPackets(TrackHandle track);

    [LibraryImport(Library, EntryPoint = "boom_track_held_bytes")]
    internal static partial long TrackHeldBytes(TrackHandle track);

    [LibraryImport(Library, EntryPoint = "boom_track_is_complete")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool TrackIsComplete(TrackHandle track);

    [LibraryImport(Library, EntryPoint = "boom_track_covered_fraction")]
    internal static partial double TrackCoveredFraction(TrackHandle track);

    [LibraryImport(Library, EntryPoint = "boom_track_first_gap")]
    internal static partial int TrackFirstGap(TrackHandle track, int index);

    [LibraryImport(Library, EntryPoint = "boom_track_first_gap_at")]
    internal static partial double TrackFirstGapAt(TrackHandle track, double seconds);

    [LibraryImport(Library, EntryPoint = "boom_track_contiguous_end")]
    internal static partial int TrackContiguousEnd(TrackHandle track, int index);

    [LibraryImport(Library, EntryPoint = "boom_track_has_reached_end")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool TrackHasReachedEnd(TrackHandle track, int index);

    [LibraryImport(Library, EntryPoint = "boom_track_packet_index_at")]
    internal static partial int TrackPacketIndexAt(TrackHandle track, double seconds);

    [LibraryImport(Library, EntryPoint = "boom_track_time_of_packet")]
    internal static partial double TrackTimeOfPacket(TrackHandle track, int index);

    [LibraryImport(Library, EntryPoint = "boom_track_seal")]
    internal static partial void TrackSeal(TrackHandle track);

    [LibraryImport(Library, EntryPoint = "boom_track_set_duration")]
    internal static partial void TrackSetDuration(TrackHandle track, double seconds);

    [LibraryImport(Library, EntryPoint = "boom_track_write")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool TrackWrite(TrackHandle track, ReadOnlySpan<byte> path, int length);

    [LibraryImport(Library, EntryPoint = "boom_demuxer_create")]
    internal static partial DemuxerHandle DemuxerCreate(ReadOnlySpan<byte> mimeType, int length);

    [LibraryImport(Library, EntryPoint = "boom_demuxer_release")]
    internal static partial void DemuxerRelease(nint demuxer);

    [LibraryImport(Library, EntryPoint = "boom_demuxer_reset")]
    internal static partial void DemuxerReset(DemuxerHandle demuxer);

    [LibraryImport(Library, EntryPoint = "boom_demuxer_feed")]
    internal static partial int DemuxerFeed(DemuxerHandle demuxer, TrackHandle track, ReadOnlySpan<byte> bytes, int length);

    [LibraryImport(Library, EntryPoint = "boom_engine_start_output")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool StartOutput();

    [LibraryImport(Library, EntryPoint = "boom_engine_stop_output")]
    internal static partial void StopOutput();

    [LibraryImport(Library, EntryPoint = "boom_engine_load")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool Load(
        TrackHandle track, long item, double seconds, [MarshalAs(UnmanagedType.U1)] bool autoplay, float gain);

    [LibraryImport(Library, EntryPoint = "boom_engine_set_next")]
    internal static partial void SetNext(TrackHandle track, long item, float gain);

    /// <summary>With 0 for the track: no song comes next.</summary>
    [LibraryImport(Library, EntryPoint = "boom_engine_set_next")]
    internal static partial void ClearNext(nint track, long item, float gain);

    [LibraryImport(Library, EntryPoint = "boom_engine_play")]
    internal static partial void Play();

    [LibraryImport(Library, EntryPoint = "boom_engine_pause")]
    internal static partial void Pause();

    [LibraryImport(Library, EntryPoint = "boom_engine_seek")]
    internal static partial void Seek(double seconds);

    [LibraryImport(Library, EntryPoint = "boom_engine_stop")]
    internal static partial void Stop();

    [LibraryImport(Library, EntryPoint = "boom_engine_set_item_gain")]
    internal static partial void SetItemGain(long item, float gain);

    [LibraryImport(Library, EntryPoint = "boom_engine_set_level")]
    internal static partial void SetLevel(float gain);

    [LibraryImport(Library, EntryPoint = "boom_engine_position")]
    internal static partial double Position();

    [LibraryImport(Library, EntryPoint = "boom_engine_output_info")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool OutputInfo(OutputInfoData* info);

    [LibraryImport(Library, EntryPoint = "boom_engine_poll_events")]
    internal static partial int PollEvents(int timeoutMilliseconds, EventData* events, int capacity);

    [LibraryImport(Library, EntryPoint = "boom_engine_apply_sound")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool ApplySound(SoundData* sound);

    [LibraryImport(Library, EntryPoint = "boom_engine_set_separation")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool SetSeparation(float amount, float degrees);

    [LibraryImport(Library, EntryPoint = "boom_engine_take_levels")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool TakeLevels(LevelsData* levels);

    [LibraryImport(Library, EntryPoint = "boom_engine_loudness")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool Loudness(float* before, float* after);

    [LibraryImport(Library, EntryPoint = "boom_engine_spectrum")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool Spectrum(Span<float> decibels, int bands);

    [LibraryImport(Library, EntryPoint = "boom_curve_response")]
    [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool CurveResponse(
        SoundData* sound, ReadOnlySpan<double> frequencies, Span<double> decibels, int count);

    [LibraryImport(Library, EntryPoint = "boom_curve_peak")]
    internal static partial double CurvePeak(SoundData* sound);
}
