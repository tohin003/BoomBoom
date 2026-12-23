using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace BoomBoom.Logic;

/// <summary>
/// The settings in one JSON file. A change is on disk within a second, or at once with <see cref="Flush"/>.
/// It lives on the thread that made it, as the stores do.
/// </summary>
public sealed class FileKeyValueStore : IKeyValueStore
{
    private static readonly TimeSpan Pause = TimeSpan.FromSeconds(1);

    private readonly string path;
    private readonly TimeProvider time;
    private readonly JsonObject values = [];
    private readonly bool canWrite = true;
    private bool isDirty;
    private bool isScheduled;

    public FileKeyValueStore(string path, TimeProvider? time = null)
    {
        this.path = path;
        this.time = time ?? TimeProvider.System;
        try
        {
            if (!File.Exists(path)) return;
            var root = JsonNode.Parse(File.ReadAllBytes(path)) as JsonObject ?? throw new JsonException("Not an object.");
            _ = root.Count; // A name written twice is only found when the object is first looked through.
            values = root;
        }
        catch (Exception e) when (e is JsonException or ArgumentException or IOException or UnauthorizedAccessException)
        {
            canWrite = SafeFile.PutAside(path);
        }
    }

    public string? GetString(string key) => values[key] is JsonValue value && value.TryGetValue(out string? text) ? text : null;

    public bool? GetBoolean(string key) => values[key] is JsonValue value && value.TryGetValue(out bool flag) ? flag : null;

    public long? GetLong(string key) => values[key] is JsonValue value && value.TryGetValue(out long number) ? number : null;

    public void Set(string key, string value) => Put(key, JsonValue.Create(value)!);

    public void Set(string key, bool value) => Put(key, JsonValue.Create(value));

    public void Set(string key, long value) => Put(key, JsonValue.Create(value));

    public void Remove(string key)
    {
        if (values.Remove(key)) Changed();
    }

    public void Flush()
    {
        if (isDirty && canWrite && SafeFile.TryWrite(path, values.ToJsonString())) isDirty = false;
    }

    private void Put(string key, JsonValue value)
    {
        if (values[key] is { } old && old.ToJsonString() == value.ToJsonString()) return;
        values[key] = value;
        Changed();
    }

    private void Changed()
    {
        isDirty = true;
        if (!isScheduled) _ = WriteLaterAsync();
    }

    private async Task WriteLaterAsync()
    {
        isScheduled = true;
        await Task.Delay(Pause, time);
        isScheduled = false;
        Flush();
    }
}

/// <summary>What could not be read since the start, for the log and for a word to the listener.</summary>
public static class DamagedFiles
{
    public static System.Collections.Concurrent.ConcurrentQueue<string> Found { get; } = [];

    /// <summary>What the listener is told; null when nothing of theirs was lost.</summary>
    public static string? Words(IEnumerable<string> names)
    {
        string[] lost = [.. names.Distinct().Select(name => name switch
        {
            "settings.json" => "your settings",
            "Listening.json" => "what you have listened to",
            "index.json" => "the list of your downloads",
            _ => null,
        }).OfType<string>()];
        return lost.Length == 0 ? null
            : $"BoomBoom couldn't read {string.Join(" and ", lost)} and started afresh there. The damaged file is kept in the data folder.";
    }
}

/// <summary>Files that hold what the listener made: replaced whole or not at all, and kept when they cannot be read.</summary>
internal static class SafeFile
{
    public static bool TryWrite(string path, string text)
    {
        try
        {
            var full = Path.GetFullPath(path);
            Directory.CreateDirectory(Path.GetDirectoryName(full)!);
            using (var stream = new FileStream(full + ".tmp", FileMode.Create))
            {
                stream.Write(Encoding.UTF8.GetBytes(text));
                // On the disk before it takes the old file's place, or a power cut can leave an empty one.
                stream.Flush(flushToDisk: true);
            }
            File.Move(full + ".tmp", full, overwrite: true);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>False when it could not be moved: then it must not be written over.</summary>
    public static bool PutAside(string path)
    {
        DamagedFiles.Found.Enqueue(Path.GetFileName(path));
        try
        {
            File.Move(path, path + ".damaged", overwrite: true);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }
}
