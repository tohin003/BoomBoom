using System.Buffers;
using System.Text;
using System.Text.Json;

namespace BoomBoom.Logic;

/// <summary>
/// One song's audio on its way in: the native packet store the player reads from, and what is known about the stream.
/// <para>The store is native memory (a few megabytes), so it is let go of explicitly: each holder (the broker's memory, the
/// fetch under way, the engine's current and next song, a write to disk) takes a hold with <see cref="Retain"/> and gives it
/// back with <see cref="Release"/>; the last release closes the store. The audio engine keeps its own reference to a store
/// it is playing, so a close never cuts a song off.</para>
/// <para>Everything but these two is used on the UI thread.</para>
/// </summary>
public sealed class CapturedTrack(string videoId, ITrack track, bool isFromCache = false)
{
    private readonly Lock gate = new();
    private int holds;
    private bool isClosed;

    public string VideoId => videoId;
    public ITrack Track => track;
    public bool IsFromCache => isFromCache;

    /// <summary>How much louder than the service's reference level the song is, in decibels (negative: quieter).</summary>
    public double? LoudnessDb { get; set; }

    /// <summary>The audio format being captured ("Opus", 141 kbps).</summary>
    public AudioOffer? Format { get; set; }

    /// <summary>Set when the song cannot be fetched. The text is for the listener.</summary>
    public string? Failure { get; set; }

    /// <summary>Called when <see cref="LoudnessDb"/>, <see cref="Format"/> or <see cref="Failure"/> changes.</summary>
    public Action? OnUpdate { get; set; }

    public void Retain()
    {
        lock (gate)
        {
            if (isClosed) throw new InvalidOperationException($"The track of {videoId} was let go of.");
            holds++;
        }
    }

    public void Release()
    {
        lock (gate)
        {
            if (--holds > 0 || isClosed) return;
            isClosed = true;
        }
        track.Dispose();
    }
}

/// <summary>What is remembered about a kept song besides its audio.</summary>
/// <param name="SavedAt">Milliseconds since 1970.</param>
public sealed record CachedTrackDetails(double? LoudnessDb, AudioOffer? Format, long SavedAt)
{
    public string ToJson()
    {
        var buffer = new ArrayBufferWriter<byte>();
        using (var json = new Utf8JsonWriter(buffer))
        {
            json.WriteStartObject();
            if (LoudnessDb is { } loudness) json.WriteNumber("loudnessDb", loudness);
            if (Format is not null)
            {
                json.WritePropertyName("format");
                json.WriteRawValue(Format.ToJson());
            }
            json.WriteNumber("savedAt", SavedAt);
            json.WriteEndObject();
        }
        return Encoding.UTF8.GetString(buffer.WrittenSpan);
    }

    public static CachedTrackDetails? FromJson(string text)
    {
        try
        {
            using var document = JsonDocument.Parse(text);
            var json = document.RootElement;
            if (json.ValueKind != JsonValueKind.Object) return null;
            return new CachedTrackDetails(
                TapEvent.Number(json, "loudnessDb"),
                json.TryGetProperty("format", out var format) ? AudioOffer.FromJson(format) : null,
                (long)(TapEvent.Number(json, "savedAt") ?? 0));
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException)
        {
            return null;
        }
    }
}

/// <summary>A song read back from disk.</summary>
public sealed record KeptTrack(ITrack Track, CachedTrackDetails? Details);

/// <summary>A folder of songs, each its audio (<c>.boomtrk</c>) and its details (<c>.json</c>). No fault of the disk leaves it.</summary>
internal sealed class TrackFolder
{
    public const string AudioEnding = ".boomtrk";

    private readonly Lock gate = new();
    private Task tail = Task.CompletedTask;

    public TrackFolder(string path)
    {
        Path = path;
        Try(() => Directory.CreateDirectory(path));
    }

    public string Path { get; }

    public string AudioFile(string videoId) => System.IO.Path.Combine(Path, SafeName(videoId) + AudioEnding);
    public string DetailsFile(string videoId) => System.IO.Path.Combine(Path, SafeName(videoId) + ".json");

    /// <summary>Video ids are letters, digits, "-" and "_"; anything else never reaches a file name or an address.</summary>
    public static string SafeName(string videoId) =>
        string.Concat(videoId.Where(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_'));

    public CachedTrackDetails? Details(string videoId)
    {
        try
        {
            return CachedTrackDetails.FromJson(File.ReadAllText(DetailsFile(videoId)));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    /// <summary>Writes both files, or leaves neither. Answers the audio's size, null when there was no room.</summary>
    public long? Write(CapturedTrack captured, CachedTrackDetails details)
    {
        var audio = AudioFile(captured.VideoId);
        if (!captured.Track.WriteTo(audio)) return null;
        if (SafeFile.TryWrite(DetailsFile(captured.VideoId), details.ToJson())) return Size(audio);
        Delete(captured.VideoId);
        return null;
    }

    public void Delete(string videoId)
    {
        Try(() => File.Delete(AudioFile(videoId)));
        Try(() => File.Delete(DetailsFile(videoId)));
    }

    public static long Size(string file)
    {
        try
        {
            return new FileInfo(file).Length;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return 0;
        }
    }

    public static bool Try(Action work)
    {
        try
        {
            work();
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>
    /// Runs work on this folder away from the UI thread, one piece after another in the order asked for. Whoever awaits a piece
    /// is told of it before the next one begins.
    /// </summary>
    public Task<T> Run<T>(Func<T> work)
    {
        var done = new TaskCompletionSource<T>();
        lock (gate)
        {
            tail = tail.ContinueWith(_ =>
            {
                try
                {
                    done.SetResult(work());
                }
                catch (Exception e)
                {
                    done.TrySetException(e);
                }
            }, CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
        }
        return done.Task;
    }
}
