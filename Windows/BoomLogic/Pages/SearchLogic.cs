using System.Text.Json;
using System.Text.Json.Serialization;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

// Search: the suggestions under the sidebar's field, the results of the search page and the earlier searches.

/// <param name="Text">The words the suggestions answer.</param>
/// <param name="Pending">The words a request is out for (waiting out the pause, or asked); null when none is.</param>
public sealed record SuggestionState(string Text, IReadOnlyList<SearchSuggestion> Suggestions, string? Pending);

/// <summary>
/// Suggestions while typing: each keystroke cancels the previous request, waits a moment, then asks. An answer is shown
/// only if the field still holds the words it was asked for, so slow or out-of-order answers never appear.
/// </summary>
public sealed class SuggestionLoader(IMusicApi api, TimeProvider? time = null)
{
    private static readonly TimeSpan Pause = TimeSpan.FromMilliseconds(180);
    private readonly TimeProvider time = time ?? TimeProvider.System;
    private CancellationTokenSource? request;

    public Observable<SuggestionState> State { get; } = new(new SuggestionState("", [], null));

    public void Update(string text)
    {
        Stop();
        var words = text.Trim(' ', '\t');
        if (words.Length == 0)
        {
            State.Value = new SuggestionState("", [], null);
            return;
        }
        State.Value = State.Value with { Pending = text };
        _ = AskAsync(text, words, (request = new CancellationTokenSource()).Token);
    }

    public void Cancel()
    {
        Stop();
        State.Value = State.Value with { Pending = null };
    }

    /// <summary>
    /// What to show for these words right now: the answer for these exact words, or, while the next answer is on its way,
    /// the earlier word suggestions that still begin with what is typed (never items or unrelated lines).
    /// </summary>
    public IReadOnlyList<SearchSuggestion> Visible(string current)
    {
        var (text, suggestions, _) = State.Value;
        if (text == current) return suggestions;
        var typed = current.Trim(' ', '\t');
        if (typed.Length == 0) return [];
        return
        [
            .. suggestions.OfType<SearchSuggestion.Query>()
                .Select(it => it.Suggestion)
                .Where(it => it.Text.Length > typed.Length && it.Text.StartsWith(typed, StringComparison.OrdinalIgnoreCase))
                .Select(it => new SearchSuggestion.Query(new SuggestedQuery(it.Text,
                    [new(it.Text[..typed.Length], false), new(it.Text[typed.Length..], true)], it.IsFromHistory))),
        ];
    }

    private void Stop()
    {
        var old = request;
        request = null;
        old?.Cancel();
    }

    private async Task AskAsync(string text, string words, CancellationToken cancel)
    {
        IReadOnlyList<SearchSuggestion>? found = null;
        try
        {
            await Task.Delay(Pause, time, cancel);
            found = await api.SearchSuggestionsAsync(words, cancel);
        }
        catch (Exception)
        {
            // Suggestions that fail are only missing.
        }
        // A client that does not stop when cancelled still answers: the words decide whether it shows.
        if (cancel.IsCancellationRequested || State.Value.Pending != text) return;
        State.Value = found is null ? State.Value with { Pending = null } : new SuggestionState(text, found, null);
    }
}

public abstract record ResultsPhase
{
    private ResultsPhase() { }

    public sealed record Idle : ResultsPhase;
    public sealed record Loading : ResultsPhase;
    public sealed record Failed(string Message) : ResultsPhase;
    /// <summary>Without a filter: the shelves.</summary>
    public sealed record Loaded(SearchResults Page) : ResultsPhase;
    /// <summary>With a filter: one list that loads more as it scrolls.</summary>
    public sealed record InList(SearchResults Page, Paged<IReadOnlyList<MusicItem>> List) : ResultsPhase;
}

/// <summary>What was searched for, and how it stands. The filter shows as selected while its results load.</summary>
public sealed record ResultsState(string Query, SearchFilter? Filter, ResultsPhase Phase)
{
    public MoreState More => Phase is ResultsPhase.InList list ? list.List.More : new MoreState.End();
}

/// <summary>
/// Search results: the unfiltered shelves, or one filtered list that loads more as it scrolls. A newer search replaces an
/// older one, and answers to the older one are dropped.
/// </summary>
public sealed class ResultsLoader(IMusicApi api)
{
    private readonly RequestSlot search = new();
    /// <summary>The next part of the list on screen; dropped whenever the list is replaced.</summary>
    private readonly RequestSlot more = new();

    public Observable<ResultsState> State { get; } = new(new ResultsState("", null, new ResultsPhase.Idle()));

    public void Search(string query, SearchFilter? filter)
    {
        Show(new ResultsState(query, filter, new ResultsPhase.Loading()));
        _ = search.StartAsync(cancel => api.SearchAsync(query, filter, cancel), page =>
        {
            ResultsPhase phase = filter is null
                ? new ResultsPhase.Loaded(page)
                : new ResultsPhase.InList(page, new(Unique(page.Shelves.SelectMany(it => it.Items), []), MoreState.Of(page.Continuation)));
            Show(State.Value with { Phase = phase });
        }, error => Show(State.Value with { Phase = new ResultsPhase.Failed(Loading.UserMessage(error)) }));
    }

    public void Retry() => Search(State.Value.Query, State.Value.Filter);

    /// <summary>A filter: applies it, or clears it when it is the selected one.</summary>
    public void Select(SearchFilter filter) => Search(State.Value.Query, State.Value.Filter == filter ? null : filter);

    public void LoadMore()
    {
        if (State.Value.Phase is not ResultsPhase.InList shown || shown.List.More.Askable is not { } token) return;
        State.Value = State.Value with { Phase = shown with { List = shown.List with { More = new MoreState.Loading(token) } } };
        _ = more.StartAsync(cancel => api.SearchContinuationAsync(token, cancel), next => Add(token, list =>
        {
            var old = list.Content;
            return new(ValueList.Of(old.Concat(Unique(next.Items, old))), MoreState.Of(next.Continuation));
        }), _ => Add(token, list => list with { More = new MoreState.Failed(token) }));
    }

    private void Add(string token, Func<Paged<IReadOnlyList<MusicItem>>, Paged<IReadOnlyList<MusicItem>>> change)
    {
        if (State.Value.Phase is ResultsPhase.InList now && now.List.More == new MoreState.Loading(token))
            State.Value = State.Value with { Phase = now with { List = change(now.List) } };
    }

    /// <summary>The only place the results are replaced. A load-more for the old list goes with them.</summary>
    private void Show(ResultsState next)
    {
        more.Cancel();
        State.Value = next;
    }

    /// <summary>The new items without the ones already listed.</summary>
    private static IReadOnlyList<MusicItem> Unique(IEnumerable<MusicItem> added, IReadOnlyList<MusicItem> old)
    {
        var seen = old.Select(it => it.Id).ToHashSet();
        return ValueList.Of(added.Where(it => seen.Add(it.Id)));
    }
}

/// <summary>The listener's earlier searches, newest first, kept on this computer.</summary>
public sealed class RecentSearches
{
    public const int Limit = 20;
    private const string Key = "search.recent";
    private readonly IKeyValueStore storage;

    public RecentSearches(IKeyValueStore storage)
    {
        this.storage = storage;
        All = new(Load());
    }

    public Observable<IReadOnlyList<string>> All { get; }

    public void Add(string query)
    {
        var words = query.Trim();
        if (words.Length == 0) return;
        Save([words, .. All.Value.Where(it => !it.Equals(words, StringComparison.OrdinalIgnoreCase)).Take(Limit - 1)]);
    }

    public void Remove(string query) => Save([.. All.Value.Where(it => it != query)]);

    public void Clear() => Save([]);

    private IReadOnlyList<string> Load()
    {
        try
        {
            return storage.GetString(Key) is { } text && JsonSerializer.Deserialize(text, SearchJson.Default.ListString) is { } list
                ? [.. list.OfType<string>().Take(Limit)] : [];
        }
        catch (JsonException)
        {
            return [];
        }
    }

    private void Save(IReadOnlyList<string> all)
    {
        storage.Set(Key, JsonSerializer.Serialize([.. all], SearchJson.Default.ListString));
        All.Value = all;
    }
}

[JsonSerializable(typeof(List<string>))]
internal sealed partial class SearchJson : JsonSerializerContext;
