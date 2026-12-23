using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

// The states a page's requests go through, kept free of controls so that plain tests can drive the pages' models.

/// <summary>Where a request for a page's content stands.</summary>
public abstract record LoadState<T>
{
    private LoadState() { }

    public sealed record Loading : LoadState<T>;
    public sealed record Failed(string Message) : LoadState<T>;
    public sealed record Loaded(T Value) : LoadState<T>;

    public bool IsLoaded => this is Loaded;
}

/// <summary>The next part of a list that grows as the listener scrolls.</summary>
public abstract record MoreState
{
    private MoreState() { }

    /// <summary>The list is complete.</summary>
    public sealed record End : MoreState;
    /// <summary>More exists and has not been asked for.</summary>
    public sealed record Ready(string Token) : MoreState;
    /// <summary>The part for this token is on its way.</summary>
    public sealed record Loading(string Token) : MoreState;
    /// <summary>Asking with this token failed; it can be asked again.</summary>
    public sealed record Failed(string Token) : MoreState;

    public static MoreState Of(string? token) => token is null ? new End() : new Ready(token);

    /// <summary>The token to ask with now: none while a part is on its way, or at the end.</summary>
    public string? Askable => this switch { Ready ready => ready.Token, Failed failed => failed.Token, _ => null };
}

/// <summary>A list on screen and where its next part stands.</summary>
public sealed record Paged<T>(T Content, MoreState More);

public static class Loading
{
    /// <summary>Words for the listener when a request fails. The error's own text is for the log only.</summary>
    public static string UserMessage(Exception error) => error switch
    {
        MusicApiException.Network => "Couldn't connect. Check your connection and try again.",
        MusicApiException.SignedOut => "Sign in to see this.",
        MusicApiException.Unauthorized => "Your sign-in has run out. Sign in again to continue.",
        MusicApiException.Unreadable => "Couldn't read this page right now.",
        _ => "Something went wrong. Try again.",
    };

    /// <summary>Drops shelves whose ids are already on the page, so a continuation cannot repeat an identity.</summary>
    public static IReadOnlyList<Shelf> Appending(IReadOnlyList<Shelf> added, IReadOnlyList<Shelf> old)
    {
        var seen = old.Select(it => it.Id).ToHashSet();
        return ValueList.Of(old.Concat(added.Where(it => seen.Add(it.Id))));
    }
}

/// <summary>
/// One kind of request a page makes: its content, or the next part of a list. Starting a request cancels the one out, so
/// only the newest is ever answered, and never after it was cancelled.
/// </summary>
public sealed class RequestSlot
{
    private CancellationTokenSource? request;

    /// <summary>A request is on its way.</summary>
    public bool IsBusy => request is not null;

    /// <returns>Done when the answer was given, or dropped.</returns>
    public async Task StartAsync<T>(Func<CancellationToken, Task<T>> fetch, Action<T> loaded, Action<Exception> failed)
    {
        Cancel();
        var own = request = new CancellationTokenSource();
        T value;
        try
        {
            value = await fetch(own.Token);
        }
        catch (Exception error)
        {
            if (request != own) return;
            request = null;
            failed(error);
            return;
        }
        if (request != own) return;
        request = null;
        loaded(value);
    }

    public void Cancel()
    {
        var old = request;
        request = null;
        old?.Cancel();
    }
}

/// <summary>
/// Something the listener switches on or off (saved to the library, subscribed), shown switched at once. One request is
/// out at a time. Taps made meanwhile are kept as the newest wish and sent after it, so the last tap wins. A refused
/// request puts back what the service last confirmed and drops the wishes made after it.
/// </summary>
/// <param name="Confirmed">What the service last said.</param>
public sealed record OptimisticToggle(bool Confirmed)
{
    /// <summary>A request to switch to <paramref name="Value"/> is out; <paramref name="Then"/> is another wish since.</summary>
    public sealed record Request(bool Value, bool? Then = null);

    /// <summary>Null: nothing is out.</summary>
    public Request? Sending { get; private init; }

    /// <summary>What to show.</summary>
    public bool IsOn => Sending is { } sending ? sending.Then ?? sending.Value : Confirmed;

    /// <summary>A tap: the new toggle, and the value to send now (null when a request is already out).</summary>
    public (OptimisticToggle Toggle, bool? Send) Flip()
    {
        if (Sending is not { } sending) return (this with { Sending = new Request(!Confirmed) }, !Confirmed);
        var wish = !IsOn;
        return (this with { Sending = sending with { Then = wish == sending.Value ? null : wish } }, null);
    }

    /// <summary>The answer to the request out: the new toggle, and the next value to send if the wish has changed.</summary>
    public (OptimisticToggle Toggle, bool? Send) Answered(bool succeeded)
    {
        if (Sending is not { } sending) return (this, null);
        if (!succeeded) return (this with { Sending = null }, null);
        return sending.Then is { } then
            ? (new OptimisticToggle(sending.Value) { Sending = new Request(then) }, then)
            : (new OptimisticToggle(sending.Value), null);
    }

    /// <summary>A freshly loaded page says what the service holds. While a request is out, its answer still decides.</summary>
    public OptimisticToggle Reload(bool value) => this with { Confirmed = value };
}
