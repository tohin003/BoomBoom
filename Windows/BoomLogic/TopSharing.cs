using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>
/// Keeps "My Top 100" the same on all of the listener's devices, through one private playlist in their own account.
/// <para><see cref="ListeningStore"/> owns the counts and the list; this only reads the other devices' records from the
/// account and writes this device's own. A look that fails up to and including that writing leaves the list and the
/// downloads as they were. The playlist's songs are tidied afterwards, and nothing that happens with them undoes the
/// exchange.</para>
/// <para>It lives on the stores' thread.</para>
/// </summary>
public sealed class TopSharing : IDisposable
{
    private const int MaxSongQuestions = 20;
    private const int MaxPages = 1000;
    private const int RefusedInARow = 5;
    private const long OftenEnough = 29 * 60_000;
    private const long JustNow = 120_000;
    private static readonly TimeSpan Clock = TimeSpan.FromMinutes(10);

    private readonly IMusicApi api;
    private readonly SessionStore session;
    private readonly ListeningStore listening;
    private readonly TimeProvider time;
    private readonly CancellationTokenSource ending = new();
    private bool didStart;
    private bool isLooking;

    /// <summary>When the account was last asked, whatever came of it.</summary>
    private long? lastTry;

    /// <summary>What a change of means a look.</summary>
    private (int Revision, bool IsSignedIn, bool IsKnown, bool SharesTop, string Part)? seen;

    public TopSharing(IMusicApi api, SessionStore session, ListeningStore listening, TimeProvider? time = null)
    {
        this.api = api;
        this.session = session;
        this.listening = listening;
        this.time = time ?? TimeProvider.System;
    }

    /// <summary>How the sharing stands, for the page's footer.</summary>
    public abstract record Status
    {
        private Status() { }

        public sealed record Off : Status;
        public sealed record SignedOut : Status;

        /// <summary>Not looked yet.</summary>
        public sealed record Waiting : Status;

        /// <param name="Checked">Milliseconds since 1970.</param>
        public sealed record Shared(int Devices, long Checked) : Status;

        public sealed record Failed(Problem Problem) : Status;
    }

    public enum Problem
    {
        Unreachable,

        /// <summary>The service does not give our text back: nothing is written for some hours.</summary>
        NotKept,

        /// <summary>A later version of the app wrote the list.</summary>
        NewerApp,
    }

    /// <summary>The account changed, or sharing was switched off.</summary>
    private sealed class ChangedException : Exception;

    private sealed class StopException(Problem problem) : Exception
    {
        public Problem Problem { get; } = problem;
    }

    /// <summary>The account a look began with: its revision and browser profile, and its part of the listening.</summary>
    private sealed record Visit(int Revision, string? Profile, string Part);

    /// <summary>Our playlist as it stands in the account.</summary>
    private sealed record Kept(string Id, IReadOnlyList<TopRecord> Records, IReadOnlyList<Song> Tracks);

    /// <summary>
    /// What a look read: our playlist (null when the account has none and one is to be made), and what the other devices
    /// play, which reaches the list and the downloads only when the whole exchange went well.
    /// </summary>
    private sealed record Reading(Kept? Kept, IReadOnlyList<TopRecord> Others, IReadOnlyDictionary<string, Song> Songs);

    private sealed record Written(string Playlist, IReadOnlyList<TopRecord> Records);

    public static Status StatusOf(ListeningState listening, SessionState session) => (listening, session) switch
    {
        ({ SharesTop: false }, _) => new Status.Off(),
        (_, { IsSignedIn: false }) => new Status.SignedOut(),
        ({ Shared.Problem: { } problem }, _) => new Status.Failed(problem),
        ({ Shared.LookedAt: { } looked }, _) => new Status.Shared(listening.Shared.Others.Count + 1, looked),
        _ => new Status.Waiting(),
    };

    /// <summary>
    /// Looks at every sign-in and change of account, when sharing is switched on, and from time to time while the app runs.
    /// </summary>
    public void Start()
    {
        if (didStart) return;
        didStart = true;
        session.State.Changed += SessionDidChange;
        listening.State.Changed += ListeningDidChange;
        SessionDidChange(session.State.Value);
        _ = WatchAsync();
    }

    public void Dispose()
    {
        session.State.Changed -= SessionDidChange;
        listening.State.Changed -= ListeningDidChange;
        ending.Cancel();
    }

    /// <summary>
    /// The app came to the front, or the page opened: looks unless that was done in the last two minutes. The look goes on
    /// when the page closes.
    /// </summary>
    public void LookSoon()
    {
        if (lastTry is { } last && time.Now() - last < JustNow) return;
        _ = LookAndStartAsync();
    }

    /// <summary>At a turn of the ten-minute clock: something was played or went wrong since, or half an hour has gone by.</summary>
    internal bool IsDue => listening.HasNewsForAccount || lastTry is not { } last || time.Now() - last >= OftenEnough;

    private void SessionDidChange(SessionState state)
    {
        listening.Follow(state.Accounts);
        LookAtAnother();
    }

    private void ListeningDidChange(ListeningState state) => LookAtAnother();

    /// <summary>Every look changes the listening's state: only what a look depends on may start the next one.</summary>
    private void LookAtAnother()
    {
        var now = (session.Revision, session.IsSignedIn, session.Account is not null, listening.SharesTop, listening.CollectionId);
        if (now == seen) return;
        seen = now;
        // Not awaited: a look that runs notices the change itself and starts over.
        _ = LookAndStartAsync();
    }

    private async Task WatchAsync()
    {
        try
        {
            while (true)
            {
                await Task.Delay(Clock, time, ending.Token);
                if (IsDue) await LookAndStartAsync();
            }
        }
        catch (OperationCanceledException)
        {
            // The app is closing.
        }
    }

    private async Task LookAndStartAsync()
    {
        // A store tells of a change in the middle of it: the look waits until the whole of it is in place.
        await Task.Yield();
        await LookAsync();
        await StartFromHistoryAsync();
    }

    /// <summary>
    /// On an account's first day its list starts from its history. Only once it is known that no other device has a list
    /// for it: the made-up plays would count on all of them.
    /// </summary>
    internal async Task StartFromHistoryAsync()
    {
        if (isLooking || ending.IsCancellationRequested || session.Account is null) return;
        if (listening.Listens.Count > 0 || listening.Top.Count > 0) return;
        if (StatusOf(listening.State.Value, session.State.Value)
            is Status.SignedOut or Status.Waiting or Status.Failed { Problem: Problem.Unreachable }) return;
        var visit = CurrentVisit();
        // With the sharing off no look says when it was, and the clock would ask for the history at every turn.
        lastTry = time.Now();
        BrowsePage history;
        try
        {
            history = await api.HistoryAsync(ending.Token);
        }
        catch (Exception)
        {
            // The clock asks again.
            return;
        }
        if (CurrentVisit() != visit) return;
        listening.Seed([.. history.Shelves.SelectMany(it => it.Items).OfType<MusicItem.OfSong>().Select(it => it.Song)]);
        // With nothing to seed there is nothing to write either.
        if (listening.Listens.Count > 0) await LookAsync();
    }

    /// <summary>Reads the other devices' records from the account and writes what differs. Never throws.</summary>
    public async Task LookAsync()
    {
        // Before the early return: a sign-out while a look hangs must not be missed.
        listening.Follow(session.Accounts);
        if (isLooking) return;
        isLooking = true;
        try
        {
            Visit began;
            do
            {
                began = CurrentVisit();
                await LookOnceAsync();
            } while (began != CurrentVisit());
        }
        finally
        {
            isLooking = false;
        }
    }

    private Visit CurrentVisit() =>
        new(session.Revision, session.Accounts.FirstOrDefault(it => it.IsActive)?.Id, listening.CollectionId);

    private async Task LookOnceAsync()
    {
        if (!listening.SharesTop || !session.IsSignedIn || ending.IsCancellationRequested) return;
        lastTry = time.Now();
        var revision = session.Revision;
        // Only a known account may be written to: what is counted here may belong to a part this computer has already.
        if (session.Account is null) await session.RefreshAccountAsync(ending.Token);
        listening.Follow(session.Accounts);
        var visit = CurrentVisit();
        if (visit.Revision != revision) return;
        try
        {
            Check(visit);
            if (session.Account is null) throw new StopException(Problem.Unreachable);
            var reading = await ReadAsync(visit);
            listening.HasNewsForAccount = false;
            var written = await WriteAsync(reading, visit);
            Remember(visit, it => it with { Others = reading.Others, Songs = reading.Songs, LookedAt = time.Now(), Problem = null });
            if (written is null) return;
            try
            {
                await TidyAsync(written, reading.Kept, visit);
            }
            catch (Exception)
            {
                // The lists are exchanged: the songs wait for the next look.
                listening.HasNewsForAccount = true;
            }
        }
        catch (Exception failure)
        {
            listening.HasNewsForAccount = true;
            if (failure is ChangedException or OperationCanceledException) return;
            Remember(visit, it => it with { Problem = (failure as StopException)?.Problem ?? Problem.Unreachable });
        }
    }

    /// <summary>What a look learnt goes to the account it began with.</summary>
    private void Remember(Visit visit, Func<SharedTop, SharedTop> change) => listening.UpdateShared(visit.Part, change);

    /// <summary>Before every request and after every answer: still the same account, and still wanted.</summary>
    private void Check(Visit visit)
    {
        ending.Token.ThrowIfCancellationRequested();
        if (!listening.SharesTop || !session.IsSignedIn || CurrentVisit() != visit) throw new ChangedException();
    }

    /// <summary>The service for this visit's account alone: the listener may switch between our check and the sending.</summary>
    private IMusicApi ApiOf(Visit visit) => visit.Profile is { } profile ? api.ForProfile(profile) : throw new ChangedException();

    private async Task<T> AskAsync<T>(Visit visit, Func<IMusicApi, Task<T>> request)
    {
        Check(visit);
        var answer = await request(ApiOf(visit));
        Check(visit);
        return answer;
    }

    private Task AskAsync(Visit visit, Func<IMusicApi, Task> request) => AskAsync(visit, async account =>
    {
        await request(account);
        return true;
    });

    /// <summary>Reads everything the look needs, and remembers what the next look needs of it.</summary>
    private async Task<Reading> ReadAsync(Visit visit)
    {
        var next = listening.State.Value.Shared;
        var listed = await ApiOf(visit).OwnPlaylistsAsync(ending.Token, () => Check(visit));
        var listedIds = listed.Select(it => PlaylistIndex.Plain(it.Id)).ToHashSet();
        var pages = new List<(string Id, PlaylistPage Page)>();
        var isReadable = false;
        var remembered = next.Playlist?.Id;
        IEnumerable<string> candidates = listed.Where(it => it.Title.Trim() == ListeningStore.TopTitle)
            .Select(it => PlaylistIndex.Plain(it.Id)).Order(StringComparer.Ordinal);
        // The remembered one comes last when it was renamed, so that the devices do not stay apart.
        if (remembered is not null) candidates = candidates.Append(remembered);
        foreach (var id in candidates.Distinct().ToList())
        {
            PlaylistPage page;
            try
            {
                page = await AskAsync(visit, it => it.PlaylistAsync(id, ending.Token));
            }
            catch (MusicApiException failure) when (IsRefusal(failure) && !(id == remembered && listedIds.Contains(id)))
            {
                continue;
            }
            if (id == remembered) isReadable = true;
            if (!page.IsEditable || !SharedTopText.IsOurs(page.Description)) continue;
            if (SharedTopText.IsNewer(page.Description)) throw new StopException(Problem.NewerApp);
            pages.Add((id, page));
        }

        var kept = pages.Count == 0 ? null
            : new Kept(pages[0].Id, SharedTopText.Read(pages[0].Page.Description), await AllTracksAsync(pages[0].Page, visit));

        var found = SharedTopText.Newest(pages.SelectMany(it => SharedTopText.Read(it.Page.Description)));
        var holdsOwn = listening.HasOwnRecord([.. found.Where(it => it.Device != next.Device)]);
        next = next.Take(found, kept?.Records, holdsOwn, time.Now());
        if (kept?.Records.FirstOrDefault(it => it.Device == next.Device) is { } copy) next = next with { Named = copy.Out };
        (next, var problem) = next.Settle(kept?.Id, isReadable);
        IEnumerable<string> ours = pages.Select(it => it.Id);
        if (next.Playlist is { } playlist) ours = ours.Append(playlist.Id);
        next = next with { Ours = [.. ours.Distinct()] };
        next = await WithTitlesAsync(next, [.. pages.SelectMany(it => it.Page.Tracks), .. kept?.Tracks ?? []], visit);

        Check(visit);
        var reading = new Reading(kept, next.Others, next.Songs);
        var isPaused = next.PausedUntil > time.Now();
        // With nothing to write, the look ends here, and what it read counts.
        Remember(visit, it => problem is null && !isPaused ? next with { Others = it.Others, Songs = it.Songs } : next);
        if (problem is { } reason) throw new StopException(reason);
        if (isPaused) throw new StopException(Problem.NotKept);
        return reading;
    }

    private async Task<IReadOnlyList<Song>> AllTracksAsync(PlaylistPage page, Visit visit)
    {
        List<Song> tracks = [.. page.Tracks];
        var tokens = new HashSet<string>();
        var token = page.Continuation;
        while (token is { } current)
        {
            if (!tokens.Add(current) || tokens.Count > MaxPages)
                throw new MusicApiException.Unreadable("playlist continuation does not end");
            var more = await AskAsync(visit, it => it.PlaylistContinuationAsync(current, ending.Token));
            tracks.AddRange(more.Songs);
            token = more.Continuation;
        }
        return tracks;
    }

    /// <summary>Titles and covers of the songs only the other devices know: from the playlist, a few more from the service.</summary>
    private async Task<SharedTop> WithTitlesAsync(SharedTop shared, IReadOnlyList<Song> tracks, Visit visit)
    {
        var mentioned = shared.Others.SelectMany(it => it.Songs).Select(it => it.Id).ToHashSet();
        mentioned.ExceptWith(listening.Listens.Where(it => it.Song.IsAvailable).Select(it => it.Id));
        var songs = shared.Songs.Where(it => mentioned.Contains(it.Key)).ToDictionary();
        foreach (var track in tracks) if (mentioned.Contains(track.VideoId)) songs[track.VideoId] = Plain(track);
        var asked = shared.Asked.Where(it => mentioned.Contains(it.Key) && !songs.ContainsKey(it.Key)).ToDictionary();
        var own = listening.OwnRecord(shared.Others) with { Device = shared.Device };
        var unknown = SharedTopMerge.List([.. shared.Others, own]).Select(it => it.Id)
            .Where(it => mentioned.Contains(it) && !songs.ContainsKey(it) && asked.GetValueOrDefault(it) < SharedTop.MaxTries);
        foreach (var id in unknown.Take(MaxSongQuestions).ToList())
        {
            Song? song = null;
            try
            {
                var queue = await AskAsync(visit, it => it.WatchQueueAsync(new WatchEndpoint(id), ending.Token));
                song = queue.Songs.FirstOrDefault(it => it.VideoId == id);
            }
            catch (MusicApiException failure) when (IsRefusal(failure))
            {
                // Counted below.
            }
            if (song is not null) songs[id] = Plain(song);
            else asked[id] = asked.GetValueOrDefault(id) + 1;
        }
        return shared with { Songs = songs, Asked = asked };
    }

    /// <summary>
    /// Writes the text when it differs, or makes the playlist with it. The songs come after, in <see cref="TidyAsync"/>.
    /// Null when there is no record at all.
    /// </summary>
    private async Task<Written?> WriteAsync(Reading reading, Visit visit)
    {
        var shared = listening.State.Value.Shared;
        var copy = reading.Kept?.Records.FirstOrDefault(it => it.Device == shared.Device);
        var fresh = listening.OwnRecord(reading.Others);
        var version = Math.Max(time.Now() / 1000, Math.Max(shared.Tried + 1, (copy?.Version ?? 0) + 1));
        var own = copy is not null && copy.HasSameContent(fresh) ? copy : fresh with { Version = version };
        IReadOnlyList<TopRecord> records =
            copy is null && !listening.HasOwnRecord(reading.Others) ? reading.Others : [own, .. reading.Others];
        if (records.Count == 0) return null;
        var text = SharedTopText.Write(records);
        var versions = records.ToDictionary(it => it.Device, it => it.Version);

        if (reading.Kept is not { } kept)
        {
            Remember(visit, it => it with { Tried = Math.Max(it.Tried, own.Version) });
            var id = PlaylistIndex.Plain(await AskAsync(visit, it =>
                it.CreatePlaylistAsync(ListeningStore.TopTitle, text, PlaylistPrivacy.Private, [], ending.Token)));
            Remember(visit, it => it with
            {
                Playlist = new SharedTopPlaylist(id, WasSeen: false), Ours = [.. it.Ours.Append(id).Distinct()], Wrote = versions,
            });
            return new Written(id, records);
        }
        if (!kept.Records.Select(it => it.Text).ToHashSet().SetEquals(records.Select(it => it.Text)))
        {
            Remember(visit, it => it with { Tried = Math.Max(it.Tried, own.Version) });
            await AskAsync(visit, it => it.EditPlaylistAsync(kept.Id, null, text, null, ending.Token));
            Remember(visit, it => it with { Wrote = versions });
        }
        return new Written(kept.Id, records);
    }

    /// <summary>
    /// Sends the missing songs, then takes away what left the list. Which songs belong comes from the records alone, or two
    /// devices would undo each other's work for ever.
    /// </summary>
    private async Task TidyAsync(Written written, Kept? kept, Visit visit)
    {
        string[] wanted = [.. SharedTopMerge.List(written.Records).Select(it => it.Id)];
        var tracks = kept?.Tracks ?? [];
        // Suggested songs under a short playlist have no place in it. (Without any place given, all count as in it.)
        Song[] placed = [.. tracks.Where(it => it.SetVideoId is not null)];
        var present = (placed.Length == 0 ? tracks : placed).Select(it => it.VideoId).ToHashSet();
        string[] missing = [.. wanted.Where(it => !present.Contains(it))];
        Remember(visit, it => it with { Adds = it.Adds.Where(add => missing.Contains(add.Key)).ToDictionary() });
        await AddAsync(missing, written.Playlist, visit);

        // Only songs of a list go: any other track may be an official video under its other id, or put in by hand.
        // shortcut: such a video that leaves the list stays in the playlist, until we learn its other id.
        var known = written.Records.Concat(kept?.Records ?? []).SelectMany(it => it.Songs.Select(song => song.Id).Concat(it.Out))
            .Concat(listening.KeptOut).Concat(listening.Listens.Select(it => it.Id)).ToHashSet();
        var staying = wanted.ToHashSet();
        Song[] surplus = [.. placed.Where(it => known.Contains(it.VideoId) && !staying.Remove(it.VideoId))];
        if (surplus.Length > 0)
            await AskAsync(visit, it => it.RemoveFromPlaylistAsync(written.Playlist, surplus, ending.Token));
    }

    /// <summary>
    /// Sends songs to the playlist. A batch the service refuses is halved until the refused song is alone; that one is
    /// remembered and left.
    /// </summary>
    private async Task AddAsync(IReadOnlyList<string> ids, string playlist, Visit visit)
    {
        var tries = listening.State.Value.Shared.Adds;
        string[] first = [.. ids.Where(it => tries.GetValueOrDefault(it) < SharedTop.MaxTries)];
        if (first.Length == 0) return;
        var batches = new Stack<string[]>([first]);
        var sent = new List<string>();
        var refused = new List<string>();
        try
        {
            while (batches.TryPop(out var batch))
            {
                try
                {
                    await AskAsync(visit, it => it.AddToPlaylistAsync(playlist, batch, ending.Token));
                    sent.AddRange(batch);
                }
                catch (MusicApiException failure) when (IsRefusal(failure))
                {
                    if (batch.Length == 1)
                    {
                        refused.Add(batch[0]);
                        if (sent.Count == 0 && refused.Count >= RefusedInARow) throw;
                        continue;
                    }
                    batches.Push(batch[(batch.Length / 2)..]);
                    batches.Push(batch[..(batch.Length / 2)]);
                }
            }
        }
        finally
        {
            // When a request fails too: what was sent stays known. When the service refuses everything, the fault may not
            // be the songs': they get another chance.
            var strikes = sent.Count == 0 && first.Length > 1 ? 1 : SharedTop.MaxTries;
            Remember(visit, it =>
            {
                var adds = it.Adds.ToDictionary();
                foreach (var id in sent) adds[id] = adds.GetValueOrDefault(id) + 1;
                foreach (var id in refused) adds[id] = adds.GetValueOrDefault(id) + strikes;
                return it with { Adds = adds };
            });
        }
    }

    /// <summary>The service understood the request and said no, or has nothing there: asking again gives the same answer.</summary>
    private static bool IsRefusal(MusicApiException failure) => failure switch
    {
        MusicApiException.Unreadable => true,
        MusicApiException.Network { Detail: var detail } =>
            detail.Contains("HTTP 400", StringComparison.Ordinal) || detail.Contains("HTTP 404", StringComparison.Ordinal),
        _ => false,
    };

    /// <summary>A track without what belongs to its place in the playlist.</summary>
    private static Song Plain(Song track) => track with { SetVideoId = null, PlaysText = null };
}
