namespace BoomBoom.Logic.Pages;

/// <summary>Up next's moves, as the arguments of <see cref="PlayerStore.MoveQueue"/> (the target counted before the move).</summary>
public static class PlayerQueueMoves
{
    /// <summary>More than this many places changed at once (a shuffle, another list): the list is made anew.</summary>
    private const int MostPatched = 60;

    /// <summary>The entry at <paramref name="from"/> now stands at <paramref name="to"/> (a finished drag). Null: nothing moved.</summary>
    public static (int From, int ToOffset)? Dragged(int from, int to) =>
        from < 0 || to < 0 || from == to ? null : (from, to > from ? to + 1 : to);

    /// <summary>Alt+Up (-1) or Alt+Down (+1). Null at either end.</summary>
    public static (int From, int ToOffset)? Keyed(int index, int direction, int count) =>
        index + direction < 0 || index + direction >= count ? null : Dragged(index, index + direction);

    /// <summary>"Play next": right behind the current song. Null for the current song itself.</summary>
    public static (int From, int ToOffset)? Next(int index, int current) =>
        index < 0 || current < 0 || index == current || index == current + 1 ? null : (index, current + 1);

    /// <summary>
    /// Makes <paramref name="shown"/> equal to the queue by taking out, putting in and replacing, so that the list keeps
    /// its place. False, and nothing changed, when so much differs that a new list is quicker.
    /// </summary>
    public static bool TryPatch(IList<QueueEntry> shown, IReadOnlyList<QueueEntry> queue)
    {
        var start = 0;
        while (start < shown.Count && start < queue.Count && shown[start].Id == queue[start].Id) start++;
        var end = 0;
        while (end < shown.Count - start && end < queue.Count - start && shown[^(end + 1)].Id == queue[^(end + 1)].Id) end++;
        var (old, now) = (shown.Count - start - end, queue.Count - start - end);
        if (old > MostPatched || now > MostPatched) return false;
        for (var i = 0; i < old; i++) shown.RemoveAt(start);
        for (var i = 0; i < now; i++) shown.Insert(start + i, queue[start + i]);
        // The same places can hold a song that changed (a like).
        for (var i = 0; i < queue.Count; i++)
            if (!ReferenceEquals(shown[i], queue[i])) shown[i] = queue[i];
        return true;
    }
}
