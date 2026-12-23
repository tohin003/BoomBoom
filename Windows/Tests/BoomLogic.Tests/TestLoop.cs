using System.Diagnostics;
using BoomBoom.Logic;

namespace BoomBoom.Logic.Tests;

/// <summary>
/// The stores' thread and clock in tests: a <see cref="TimeProvider"/> to hand to a store, and the
/// <see cref="SynchronizationContext"/> in place while <see cref="Run"/> runs. Timers and posted continuations run on the
/// test's thread, by the moment they are due and then in the order they came, as kotlinx's runTest does. Time starts at 0
/// (1970) and moves only by <see cref="Advance"/>, or by itself while the test's body awaits something.
/// </summary>
public sealed class TestLoop : TimeProvider
{
    private readonly PriorityQueue<Action, (long Due, long Order)> queue = new();
    private readonly Context context;
    private long now;
    private long order;

    public TestLoop() => context = new Context(this);

    /// <summary>Virtual milliseconds since the start.</summary>
    public long Now => now / TimeSpan.TicksPerMillisecond;

    public override DateTimeOffset GetUtcNow() => DateTimeOffset.UnixEpoch.AddTicks(now);
    public override long GetTimestamp() => now;
    public override long TimestampFrequency => TimeSpan.TicksPerSecond;
    public override TimeZoneInfo LocalTimeZone => TimeZoneInfo.Utc;

    /// <summary>How many timers and waits were ever started: a thing at rest starts none.</summary>
    public int TimersStarted { get; private set; }

    public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
    {
        TimersStarted++;
        var timer = new Timer(this, callback, state);
        timer.Change(dueTime, period);
        return timer;
    }

    /// <summary>Runs a test: makes the loop current, runs the body and lets time run on for as long as the body awaits.</summary>
    public void Run(Func<Task> body)
    {
        var before = SynchronizationContext.Current;
        SynchronizationContext.SetSynchronizationContext(context);
        try
        {
            var task = body();
            while (!task.IsCompleted)
            {
                if (!RunNext(long.MaxValue)) WaitForAnotherThread();
            }
            task.GetAwaiter().GetResult();
        }
        finally
        {
            SynchronizationContext.SetSynchronizationContext(before);
        }
    }

    /// <summary>The same for a body that awaits nothing.</summary>
    public void Run(Action body) => Run(() =>
    {
        body();
        return Task.CompletedTask;
    });

    /// <summary>Lets time run on, and runs in order everything that falls due up to and including its end.</summary>
    public void Advance(TimeSpan span)
    {
        var target = now + span.Ticks;
        while (RunNext(target)) { }
        now = target;
    }

    public void Advance(long milliseconds) => Advance(TimeSpan.FromMilliseconds(milliseconds));

    /// <summary>Runs everything that is due now, and what that leads to, without letting time pass.</summary>
    public void RunPending()
    {
        while (RunNext(now)) { }
    }

    /// <summary>Waits until <paramref name="condition"/> holds, for at most this much virtual time, looking every 10 ms.</summary>
    public bool Eventually(Func<bool> condition, double seconds = 3)
    {
        var deadline = Now + (long)(seconds * 1000);
        RunPending();
        while (Now < deadline)
        {
            if (condition()) return true;
            Advance(10);
        }
        return condition();
    }

    private bool RunNext(long until)
    {
        Action work;
        lock (queue)
        {
            if (!queue.TryPeek(out _, out var priority) || priority.Due > until) return false;
            work = queue.Dequeue();
            now = Math.Max(now, priority.Due);
        }
        work();
        return true;
    }

    private void Add(long due, Action work)
    {
        lock (queue)
        {
            queue.Enqueue(work, (due, order++));
            Monitor.PulseAll(queue);
        }
    }

    /// <summary>The body waits for real work elsewhere (a file): that has ten real seconds to come back.</summary>
    private void WaitForAnotherThread()
    {
        var waited = Stopwatch.StartNew();
        lock (queue)
        {
            while (queue.Count == 0)
            {
                var left = TimeSpan.FromSeconds(10) - waited.Elapsed;
                if (left <= TimeSpan.Zero || !Monitor.Wait(queue, left))
                {
                    throw new TimeoutException("The test awaits something that nothing left to run will finish.");
                }
            }
        }
    }

    private sealed class Context(TestLoop loop) : SynchronizationContext
    {
        public override void Post(SendOrPostCallback callback, object? state) => loop.Add(loop.now, () => callback(state));
        public override void Send(SendOrPostCallback callback, object? state) => callback(state);
        public override SynchronizationContext CreateCopy() => this;
    }

    private sealed class Timer(TestLoop loop, TimerCallback callback, object? state) : ITimer
    {
        /// <summary>Goes up with each change, so a time set earlier no longer fires.</summary>
        private int version;

        public bool Change(TimeSpan dueTime, TimeSpan period)
        {
            version++;
            if (dueTime != Timeout.InfiniteTimeSpan) Schedule(version, loop.now + dueTime.Ticks, period);
            return true;
        }

        private void Schedule(int wanted, long due, TimeSpan period) => loop.Add(due, () =>
        {
            if (wanted != version) return;
            if (period > TimeSpan.Zero) Schedule(wanted, due + period.Ticks, period);
            // As in the app, a timer fires off the stores' thread: what awaits it is posted, never run inside the callback.
            var before = SynchronizationContext.Current;
            SynchronizationContext.SetSynchronizationContext(null);
            try
            {
                callback(state);
            }
            finally
            {
                SynchronizationContext.SetSynchronizationContext(before);
            }
        });

        public void Dispose() => version++;

        public ValueTask DisposeAsync()
        {
            Dispose();
            return ValueTask.CompletedTask;
        }
    }
}
