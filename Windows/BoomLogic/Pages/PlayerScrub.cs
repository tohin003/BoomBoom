namespace BoomBoom.Logic.Pages;

/// <summary>Who says where the position line stands: the clock, the pointer holding it, or a seek still on its way.</summary>
public abstract record Scrub
{
    private Scrub() { }

    public sealed record Idle : Scrub;
    /// <summary>Each case names the queue entry it was for: once another plays, it no longer applies.</summary>
    public sealed record Dragging(Guid Entry, double Seconds) : Scrub;
    /// <summary>Sought. The engine moves a moment later, so the line stays put until the clock is there.</summary>
    public sealed record Landing(Guid Entry, double Seconds, long SinceMillis) : Scrub;

    private const long LandingTimeout = 1500;

    /// <summary>The state after one look at the clock, and the position to show.</summary>
    public (Scrub Next, double Seconds) Look(Guid? current, double clock, long now) => this switch
    {
        Dragging held when held.Entry == current => (held, held.Seconds),
        Landing landing when landing.Entry == current && now - landing.SinceMillis < LandingTimeout
            && Math.Abs(clock - landing.Seconds) > 1 => (landing, landing.Seconds),
        _ => (new Idle(), clock),
    };
}
