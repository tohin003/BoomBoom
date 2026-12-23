using System.Text.RegularExpressions;

namespace BoomBoom.Logic;

/// <summary>Takes the ids of songs out of a line for the log.</summary>
public static partial class SongIds
{
    /// <summary>An id is any eleven of these signs, so an ordinary word of that length goes too: better than one id left in.</summary>
    public static string Without(string line) => Id().Replace(line, "…");

    [GeneratedRegex("(?<![A-Za-z0-9_-])[A-Za-z0-9_-]{11}(?![A-Za-z0-9_-])")]
    private static partial Regex Id();
}
