using System.Text;
using BoomBoom.Logic;

namespace BoomBoom.Engine;

/// <summary>A song's packets, held by boomcore. May be disposed while the engine still plays it.</summary>
internal sealed class NativeTrack(TrackHandle handle) : ITrack
{
    internal TrackHandle Handle => handle;

    public unsafe TrackInfo? Info
    {
        get
        {
            NativeMethods.TrackInfoData data;
            if (!NativeMethods.TrackInfo(handle, &data)) return null;
            return new TrackInfo(
                (AudioCodec)data.Codec, data.Timescale, data.SampleRate, data.Channels, data.LeadIn,
                data.StatedPacketDuration > 0 ? data.StatedPacketDuration : null,
                double.IsNaN(data.Duration) ? null : data.Duration,
                data.PacketDuration,
                data.ExpectedPacketCount >= 0 ? data.ExpectedPacketCount : null);
        }
    }

    public int HeldPackets => NativeMethods.TrackHeldPackets(handle);
    public long HeldBytes => NativeMethods.TrackHeldBytes(handle);
    public bool IsComplete => NativeMethods.TrackIsComplete(handle);
    public double CoveredFraction => NativeMethods.TrackCoveredFraction(handle);
    public int? FirstGap(int index) => NativeMethods.TrackFirstGap(handle, index) is >= 0 and var gap ? gap : null;
    public double? FirstGapAt(double seconds) =>
        NativeMethods.TrackFirstGapAt(handle, seconds) is >= 0 and var gap ? gap : null;
    public int ContiguousEnd(int index) => NativeMethods.TrackContiguousEnd(handle, index);
    public bool HasReachedEnd(int index) => NativeMethods.TrackHasReachedEnd(handle, index);
    public int PacketIndexAt(double seconds) => NativeMethods.TrackPacketIndexAt(handle, seconds);
    public double TimeOfPacket(int index) => NativeMethods.TrackTimeOfPacket(handle, index);
    public void Seal() => NativeMethods.TrackSeal(handle);
    public void SetDuration(double seconds) => NativeMethods.TrackSetDuration(handle, seconds);

    public bool WriteTo(string path)
    {
        var bytes = Encoding.UTF8.GetBytes(path);
        return NativeMethods.TrackWrite(handle, bytes, bytes.Length);
    }

    public void Dispose() => handle.Dispose();
}

internal sealed class NativeDemuxer(DemuxerHandle handle) : IDemuxer
{
    public int Feed(ReadOnlySpan<byte> bytes, ITrack track) =>
        NativeMethods.DemuxerFeed(handle, NativeEngine.HandleOf(track), bytes, bytes.Length) switch
        {
            >= 0 and var packets => packets,
            -1 => throw new DemuxException(DemuxException.Reason.Corrupt),
            -2 => throw new DemuxException(DemuxException.Reason.MissingHeader),
            -3 => throw new DemuxException(DemuxException.Reason.Unsupported),
            var code => throw new InvalidOperationException($"boom_demuxer_feed answered {code}."),
        };

    public void Reset() => NativeMethods.DemuxerReset(handle);
    public void Dispose() => handle.Dispose();
}
