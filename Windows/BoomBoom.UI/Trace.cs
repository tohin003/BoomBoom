using System.Globalization;
using BoomBoom.Logic;

namespace BoomBoom.UI;

/// The app's log: `--trace`'s file, otherwise boomboom.log in the data folder. Any thread may write.
public static class Trace
{
    private const long Largest = 1_000_000;
    private static readonly Lock Gate = new();
    private static string? path;
    private static bool isAskedFor;

    /// Where it is written, once opened.
    public static string? Written => path;

    public static void Open(AppOptions options)
    {
        isAskedFor = options.TraceFile is not null;
        path = options.TraceFile ?? Path.Combine(options.DataFolder, "boomboom.log");
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            if (options.TraceFile is null && File.Exists(path) && new FileInfo(path).Length > Largest) File.Delete(path);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    /// Without `--trace` no song's id goes into the file: people send it around, and it would tell what they listen to.
    public static void Write(string line) => Append(isAskedFor ? line : SongIds.Without(line));

    private static void Append(string line)
    {
        if (path is null) return;
        var stamp = DateTime.UtcNow.ToString("yyyy-MM-dd HH:mm:ss.fff", CultureInfo.InvariantCulture);
        lock (Gate)
        {
            // A log that cannot be written must never be what stops the music.
            try { File.AppendAllText(path, $"{stamp} {line}{Environment.NewLine}"); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    /// The kind of the fault and where it happened. Never its message: that can hold a path, an address or a title.
    public static void Fault(string where, Exception? error)
    {
        for (; error is not null; error = error.InnerException)
            Append($"fault in {where}: {error.GetType().FullName} 0x{error.HResult:X8}{Environment.NewLine}{error.StackTrace}");
    }
}
