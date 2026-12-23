namespace BoomBoom.Logic;

/// <summary>Whose a part is. Nobody's (neither known) was counted before any sign-in: the first account that signs in gets it.</summary>
/// <param name="Profile">The browser profile the account is signed in to. Null while it is signed out.</param>
/// <param name="IsGone">The account signed out before its handle was known. No later one can be told to be the same.</param>
internal sealed record ListeningOwner(string? Handle = null, string? Profile = null, bool IsGone = false);

/// <summary>What was played with one of the listener's accounts: the counts, the songs kept out, what is known of its list.</summary>
/// <param name="Id">Also the id of the collection its songs are kept in on this computer.</param>
/// <param name="Listens">Every song counted, most recently played first.</param>
internal sealed record ListeningPart(
    string Id, ListeningOwner Owner, IReadOnlyList<Listen> Listens, IReadOnlySet<string> KeptOut, SharedTop Shared)
{
    public const int MostListens = 2000;

    public static ListeningPart Empty(string id) => new(id, new ListeningOwner(), [], new HashSet<string>(), SharedTop.New());

    /// <summary>Past <see cref="MostListens"/> songs, the least played (oldest first) are forgotten.</summary>
    public ListeningPart Bounded()
    {
        if (Listens.Count <= MostListens) return this;
        var forgotten = Listens.OrderBy(it => it.Plays).ThenBy(it => it.LastPlayed)
            .Take(Listens.Count - MostListens).Select(it => it.Id).ToHashSet();
        return this with { Listens = [.. Listens.Where(it => !forgotten.Contains(it.Id))] };
    }

    /// <summary>With what was counted before the account turned out to be this one.</summary>
    public ListeningPart With(ListeningPart late) => (this with
    {
        Listens = [.. Listens.Concat(late.Listens).GroupBy(it => it.Id)
            .Select(same => same.MaxBy(it => it.LastPlayed)! with { Plays = same.Sum(it => it.Plays) })
            .OrderByDescending(it => it.LastPlayed).ThenBy(it => it.Id, StringComparer.Ordinal)],
        KeptOut = KeptOut.Concat(late.KeptOut).ToHashSet(),
    }).Bounded();
}

/// <summary>The part that is shown and counted in, and the other accounts' parts. Changes hands only in <see cref="Follow"/>.</summary>
internal sealed record ListeningBook(ListeningPart Part, IReadOnlyList<ListeningPart> Others)
{
    public IEnumerable<ListeningPart> Parts => Others.Prepend(Part);

    /// <summary>Changes the part with this id. One that is gone by now stays gone.</summary>
    public ListeningBook Change(string id, Func<ListeningPart, ListeningPart> change) =>
        new(Part.Id == id ? change(Part) : Part, [.. Others.Select(it => it.Id == id ? change(it) : it)]);

    public bool IsSameAs(ListeningBook other) => Part == other.Part && Others.SequenceEqual(other.Others);

    /// <summary>
    /// Turns to the part of the account that is active now. Without one, the last account's part stays.
    /// </summary>
    /// <param name="accounts">Every signed-in account.</param>
    /// <param name="left">The browser profiles that were signed out since the last call.</param>
    /// <returns>The book, and the ids of the parts that were added to another one.</returns>
    public (ListeningBook Book, IReadOnlyList<string> Added) Follow(IReadOnlyList<SessionAccount> accounts, IReadOnlySet<string> left)
    {
        var parts = Parts.Select(part => part.Owner.Profile is not { } profile || !left.Contains(profile) ? part
            : part with { Owner = part.Owner.Handle is null ? new ListeningOwner(IsGone: true) : part.Owner with { Profile = null } })
            .ToList();
        var current = Part.Id;
        var added = new List<string>();
        foreach (var account in accounts)
        {
            if (HandleOf(account) is not { } handle) continue;
            for (var i = 0; i < parts.Count; i++)
            {
                var owner = parts[i].Owner;
                if (owner.Profile == account.Id && owner.Handle is not null && owner.Handle != handle)
                    parts[i] = parts[i] with { Owner = owner with { Profile = null } };
            }
            var index = parts.FindIndex(it => it.Owner == new ListeningOwner(Profile: account.Id));
            if (index < 0) continue;
            var known = parts.FindIndex(it => it.Owner.Handle == handle);
            if (known < 0)
            {
                parts[index] = parts[index] with { Owner = new ListeningOwner(handle, account.Id) };
                continue;
            }
            var late = parts[index];
            parts[known] = parts[known].With(late);
            if (current == late.Id) current = parts[known].Id;
            added.Add(late.Id);
            parts.RemoveAt(index);
        }
        if (accounts.FirstOrDefault(it => it.IsActive) is { } active)
        {
            var handle = HandleOf(active);
            var index = parts.FindIndex(it => handle is not null ? it.Owner.Handle == handle : it.Owner.Profile == active.Id);
            if (index < 0) index = parts.FindIndex(it => it.Owner == new ListeningOwner());
            if (index < 0)
            {
                parts.Add(ListeningPart.Empty($"{ListeningStore.TopCollectionId}.{Guid.NewGuid().ToString("N")[..8]}"));
                index = parts.Count - 1;
            }
            var part = parts[index];
            parts[index] = part with { Owner = new ListeningOwner(handle ?? part.Owner.Handle, active.Id) };
            current = parts[index].Id;
        }
        var book = new ListeningBook(parts.First(it => it.Id == current), [.. parts.Where(it => it.Id != current)]);
        return (book, added);
    }

    /// <summary>Null while it is not known, and for an account without one.</summary>
    private static string? HandleOf(SessionAccount account) =>
        account.Account?.Handle?.Trim() is { Length: > 0 } handle ? handle : null;
}
