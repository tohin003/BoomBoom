using System.Diagnostics;
using System.Globalization;
using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml.Input;

namespace BoomBoom.UI;

/// `--frames`: how the screen's thread keeps up while something scrolls, one line in the trace each time it rests.
/// `CompositionTarget.Rendering` tells when the UI thread was free, not what the screen showed.
internal sealed class FrameWatch
{
    private static readonly TimeSpan Rest = TimeSpan.FromSeconds(1);
    // A frame that begins this soon after the last movement still belongs to it: the hitch after it counts.
    private static readonly TimeSpan Tail = TimeSpan.FromMilliseconds(250);

    private readonly ConditionalWeakTable<ScrollViewer, object> followed = [];
    private readonly List<double> gaps = [];
    private long moved;
    private long last;
    private bool isFollowing;

    public static void Follow(UIElement root)
    {
        var watch = new FrameWatch();
        // There is no routed event for scrolling: the lists under the wheel are followed from their first turn on.
        root.AddHandler(UIElement.PointerWheelChangedEvent, new PointerEventHandler((_, turn) =>
        {
            for (var view = turn.OriginalSource as DependencyObject; view is not null; view = VisualTreeHelper.GetParent(view))
                if (view is ScrollViewer list) watch.Watch(list);
            watch.Moved();
        }), handledEventsToo: true);
    }

    private void Watch(ScrollViewer list)
    {
        if (!followed.TryAdd(list, list)) return;
        list.ViewChanging += (_, _) => Moved();
        list.ViewChanged += (_, _) => Moved();
    }

    private void Moved()
    {
        moved = Stopwatch.GetTimestamp();
        if (isFollowing) return;
        isFollowing = true;
        last = moved;
        gaps.Clear();
        CompositionTarget.Rendering += Frame;
    }

    private void Frame(object? sender, object args)
    {
        var now = Stopwatch.GetTimestamp();
        if (Stopwatch.GetElapsedTime(moved, last) <= Tail) gaps.Add(Stopwatch.GetElapsedTime(last, now).TotalMilliseconds);
        last = now;
        if (Stopwatch.GetElapsedTime(moved, now) < Rest) return;
        CompositionTarget.Rendering -= Frame;
        isFollowing = false;
        if (gaps.Count == 0) return;
        var seconds = gaps.Sum() / 1000;
        gaps.Sort();
        Trace.Write(string.Create(CultureInfo.InvariantCulture,
            $"frames: {gaps.Count} in {seconds:F1} s, median {gaps[gaps.Count / 2]:F1} ms, 95th {gaps[(int)Math.Ceiling(gaps.Count * 0.95) - 1]:F1} ms, longest {gaps[^1]:F1} ms, over 33 ms: {gaps.Count(it => it > 33)}, over 100 ms: {gaps.Count(it => it > 100)}"));
    }
}
