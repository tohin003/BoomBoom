using BoomBoom.Core;
using BoomBoom.Logic;
using BoomBoom.UI;

namespace BoomBoom;

/// <summary>
/// For <c>--play-file</c>: a WebM or MP4 audio file through the whole engine and the real player, without the service. The file is
/// taken apart as a song from the service is, kept among the cached songs, and played twice from there.
/// </summary>
internal static class FilePlayer
{
    private const string VideoId = "played-file";

    public static async Task PlayAsync(BoomRuntime runtime, INativeEngine engine, string dataFolder, string file)
    {
        try
        {
            var captured = new CapturedTrack(VideoId, engine.CreateTrack());
            captured.Retain();
            try
            {
                var packets = await Task.Run(() => Read(engine, captured.Track, file));
                var isWhole = captured.Track.IsComplete;
                Trace.Write($"file: {packets} packets, {(isWhole ? "whole" : "not whole")}");
                if (!isWhole) return;
                await new AudioCache(Path.Combine(dataFolder, "Cache"), engine).StoreAsync(captured, new CachedTrackDetails(null, null, 0));
            }
            finally
            {
                captured.Release();
            }
            // Nothing is asked of the service when the second one ends.
            runtime.Player.IsAutoplayEnabled = false;
            var song = new Song(VideoId, "Test tone", [new ArtistRef("BoomBoom")]);
            runtime.Player.Play([song, song]);
        }
        catch (Exception error)
        {
            Trace.Fault("playing a file", error);
        }
    }

    private static int Read(INativeEngine engine, ITrack track, string file)
    {
        var bytes = File.ReadAllBytes(file);
        var isWebM = bytes.AsSpan().StartsWith((ReadOnlySpan<byte>)[0x1A, 0x45, 0xDF, 0xA3]);
        using var demuxer = engine.CreateDemuxer(isWebM ? "audio/webm; codecs=\"opus\"" : "audio/mp4; codecs=\"mp4a.40.2\"")
            ?? throw new NotSupportedException();
        var packets = demuxer.Feed(bytes, track);
        track.Seal();
        return packets;
    }
}
