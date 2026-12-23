using System.Globalization;
using System.Text.Json;

namespace BoomBoom.Logic;

/// <summary>
/// Gets songs' audio out of the hidden tab: a port of the phones' <c>StreamBroker</c>.
/// <para>For each song it tells the page's player to load it, takes the audio the player appends to the browser's media
/// pipeline (passed on by <c>boom-tap.js</c>), demuxes it into the song's <see cref="ITrack"/>, and keeps moving the
/// player's paused playhead forward so the whole song arrives in seconds rather than at listening speed. The page fetches
/// one song at a time; which one is decided afresh whenever something changes (see <see cref="MostUrgent"/>). Finished songs
/// go to the cache, or to the downloads when the listener asked to keep them.</para>
/// <para>Everything here runs on the UI thread.</para>
/// </summary>
public sealed class StreamBroker : IDisposable
{
    /// <summary>How soon a song is needed: being played, next in line, or further up the queue.</summary>
    public enum Purpose { Playing, Upcoming, Later }

    /// <summary>Where one song's fetch stands. A job is in exactly one of these; <see cref="FetchJob.Move"/> is the only way to change.</summary>
    private abstract class Phase
    {
        /// <summary>Not asked of the page yet: the tab is loading, or its player has not appeared.</summary>
        public sealed class WaitingForTab : Phase;

        /// <summary>The page's player was told to load the song; no audio buffer has opened yet.</summary>
        public sealed class Requested(long at) : Phase
        {
            public long At => at;
        }

        /// <summary>The tab had no player, so the song's own page is being opened in it. The song is claimed in the new page
        /// as soon as the script is there.</summary>
        public sealed class OpeningPage(long at) : Phase
        {
            public long At => at;
        }

        /// <summary>Audio is arriving.</summary>
        public sealed class Receiving(int bufferId, string mimeType, Probe probe, int held, long now) : Phase
        {
            public int BufferId => bufferId;
            public string MimeType => mimeType;

            /// <summary>Feeds the song's own store, once the stream is known to be the song.</summary>
            public IDemuxer? Demuxer { get; set; }
            public Probe? Probe { get; set; } = probe;

            /// <summary>The number of packets in hand, and when it last went up.</summary>
            public int Held { get; set; } = held;
            public long GrewAt { get; set; } = now;

            /// <summary>The last move of the page's playhead: not repeated for the same place within half a second.</summary>
            public (double Target, long At)? LastNudge { get; set; }

            /// <summary>What the page has passed on for this buffer: for the trace.</summary>
            public int Pieces { get; set; }
            public long Bytes { get; set; }

            public void Close()
            {
                Demuxer?.Dispose();
                Demuxer = null;
                Probe?.Dispose();
                Probe = null;
            }
        }
    }

    /// <summary>What has been tried for a fetch whose audio stopped arriving. Each step is tried once, in this order.</summary>
    private enum Recovery
    {
        None,

        /// <summary>The page's player was told to load the song again.</summary>
        AskedAgain,

        /// <summary>The song's own page was opened afresh in the tab.</summary>
        ReopenedPage,
    }

    /// <summary>
    /// A new buffer's stream is read into a scratch store until its header is in, to check that it is the song asked for (an
    /// advert or another video has a different length) before anything of it reaches the song's own store.
    /// </summary>
    private sealed class Probe(IDemuxer demuxer, ITrack track) : IDisposable
    {
        public IDemuxer Demuxer => demuxer;
        public ITrack Track => track;
        public List<byte[]> Pieces { get; } = [];

        public void Dispose()
        {
            demuxer.Dispose();
            track.Dispose();
        }
    }

    private sealed class FetchJob(CapturedTrack captured, double playhead, long now)
    {
        public CapturedTrack Captured => captured;
        public string VideoId => captured.VideoId;
        public string Token { get; } = Guid.NewGuid().ToString().ToUpperInvariant();
        public long StartedAt => now;
        public double Playhead { get; set; } = playhead;
        public Phase Phase { get; private set; } = new Phase.WaitingForTab();
        public Phase.Receiving? Receiving => Phase as Phase.Receiving;

        /// <summary>The song's length as the player's answer states it.</summary>
        public double? ExpectedSeconds { get; set; }

        /// <summary>Buffers whose stream turned out not to be the song (wrong length): their bytes are ignored.</summary>
        public HashSet<int> Rejected { get; } = [];

        /// <summary>The listener jumped: move the page's playhead at the next look, without waiting for a lull.</summary>
        public bool NeedsNudge { get; set; } = playhead > 5;

        /// <summary>The song's own page has been opened once for this job; it is not tried twice.</summary>
        public bool HasOpenedPage { get; set; }

        /// <summary>The tab had failed to load when this job needed it, and was loaded again for it once.</summary>
        public bool HasReloadedTab { get; set; }

        /// <summary>How far the job has gone in getting a stalled fetch moving again.</summary>
        public Recovery Recovery { get; set; }

        public void Move(Phase next)
        {
            Receiving?.Close();
            Phase = next;
        }
    }

    private const int SongsKeptInMemory = 9;
    private const int BeatMilliseconds = 250;
    private const string LastSongKey = "capture.lastVideoId";
    private const string BestBitrateKey = "capture.bestBitrate";
    private const string NotLoaded = "Couldn't load this song. Check your connection.";

    private readonly ICaptureTab tab;
    private readonly INativeEngine engine;
    private readonly AudioCache cache;
    private readonly DownloadLibrary downloads;
    private readonly INetworkWatch network;
    private readonly IKeyValueStore storage;
    private readonly Action<string>? trace;
    private readonly TimeProvider time;

    /// <summary>
    /// The songs the listener asked to keep that are not kept yet, in the order to fetch them. They are fetched only when
    /// nothing the listener is hearing or about to hear needs the page.
    /// </summary>
    private readonly List<string> downloadIds = [];

    /// <summary>A short rest after each finished download, so a long playlist does not hammer the service.</summary>
    private long downloadsRestUntil;
    private (string VideoId, double Fraction)? lastDownloadProgress;

    /// <summary>Songs in memory, and their ids, most recently asked for last.</summary>
    private readonly Dictionary<string, CapturedTrack> tracks = [];
    private readonly List<string> recency = [];

    // What the engine has said it needs.
    private string? playingId;
    private string? upcomingId;
    private List<string> laterIds = [];

    /// <summary>Where the listener is in the playing song.</summary>
    private (string VideoId, double Seconds)? playhead;
    private FetchJob? active;
    private CancellationTokenSource? beat;
    private bool didWarmUp;
    private bool isDisposed;

    /// <summary>The sign-in the last stream was fetched under: whether the tab was signed in, and as which profile.</summary>
    private (bool IsSignedIn, string Profile)? lastSignIn;

    public StreamBroker(ICaptureTab tab, INativeEngine engine, AudioCache cache, DownloadLibrary downloads, INetworkWatch network,
        IKeyValueStore storage, Action<string>? trace = null, TimeProvider? time = null)
    {
        this.tab = tab;
        this.engine = engine;
        this.cache = cache;
        this.downloads = downloads;
        this.network = network;
        this.storage = storage;
        this.trace = trace;
        this.time = time ?? TimeProvider.System;
        tab.EventReceived += Handle;
        tab.PhaseChanged += TabDidChange;
    }

    /// <summary>False while downloads must wait (a metered connection, and the listener has not allowed it).</summary>
    public bool AllowsDownloads
    {
        get;
        set
        {
            if (value == field) return;
            field = value;
            Schedule();
        }
    } = true;

    /// <summary>What happens to the songs being kept.</summary>
    public Action<DownloadEvent>? OnDownload { get; set; }

    /// <summary>The song being fetched, for the trace.</summary>
    public string? FetchingVideoId => active?.VideoId;

    public void Dispose()
    {
        if (isDisposed) return;
        isDisposed = true;
        tab.EventReceived -= Handle;
        tab.PhaseChanged -= TabDidChange;
        StopBeat();
        if (active is { } job) Release(job);
        tab.IsBusy = false;
        foreach (var videoId in recency.ToArray()) Forget(videoId);
    }

    /// <summary>
    /// The highest bitrate this account has been given so far, in bits per second (0: not known yet). A Premium account gets
    /// about twice what a free one does.
    /// </summary>
    private long BestBitrate
    {
        get => storage.GetLong(BestBitrateKey) ?? 0;
        set => storage.Set(BestBitrateKey, value);
    }

    /// <summary>
    /// True when a cached copy of a song is clearly poorer than what the account gets now (it was fetched under a free account
    /// and this one has Premium): the song is then fetched afresh, and the new copy replaces the old. Only while the tab is
    /// up and there is a network, though: without a connection the cached copy is the one that plays.
    /// </summary>
    private bool IsOutclassed(AudioOffer? format) =>
        format is { Bitrate: > 0 } && BestBitrate > 0 && network.IsOnline && tab.Phase is TabPhase.Loaded
        && format.Bitrate < 0.75 * BestBitrate;

    // What the engine asks for

    /// <summary>The song's audio: from memory, from the downloads or the cache, or freshly queued for fetching.</summary>
    public CapturedTrack Track(string videoId, Purpose purpose)
    {
        var captured = tracks.GetValueOrDefault(videoId) is { Failure: null } known ? known : Kept(videoId) ?? Fresh(videoId);
        Remember(captured);
        switch (purpose)
        {
            case Purpose.Playing:
                playingId = videoId;
                if (upcomingId == videoId) upcomingId = null;
                laterIds.Remove(videoId);
                if (playhead?.VideoId != videoId) playhead = (videoId, 0);
                break;
            case Purpose.Upcoming:
                upcomingId = videoId;
                laterIds.Remove(videoId);
                break;
            case Purpose.Later:
                if (videoId != playingId && videoId != upcomingId && !laterIds.Contains(videoId)) laterIds.Add(videoId);
                break;
        }
        ForgetOldSongs();
        Schedule();
        return captured;
    }

    /// <summary>The listener's own copy (always used, with or without a connection), or the cache's.</summary>
    private CapturedTrack? Kept(string videoId)
    {
        if (downloads.Load(videoId, out var wasDamaged) is { } kept) return FromDisk(videoId, kept);
        if (wasDamaged)
        {
            trace?.Invoke($"the kept copy of {videoId} is damaged: put aside");
            OnDownload?.Invoke(new DownloadEvent.Failed(videoId, "The kept copy was damaged. Download the song again."));
        }
        return Cached(videoId);
    }

    private CapturedTrack? Cached(string videoId)
    {
        if (cache.Load(videoId) is not { } cached) return null;
        if (!IsOutclassed(cached.Details?.Format)) return FromDisk(videoId, cached);
        cached.Track.Dispose();
        return null;
    }

    private CapturedTrack Fresh(string videoId) => new(videoId, engine.CreateTrack());

    private static CapturedTrack FromDisk(string videoId, KeptTrack kept) =>
        new(videoId, kept.Track, isFromCache: true) { LoudnessDb = kept.Details?.LoudnessDb, Format = kept.Details?.Format };

    /// <summary>Nothing follows the playing song any more.</summary>
    public void ClearUpcoming()
    {
        upcomingId = null;
        Schedule();
    }

    /// <summary>The songs further up the queue, nearest first; any others queued for fetching ahead are dropped.</summary>
    public void KeepLater(IReadOnlyList<string> videoIds)
    {
        laterIds = [.. videoIds.Where(laterIds.Contains)];
        Schedule();
    }

    /// <summary>Where the listener is in the playing song, so that fetching serves that place first.</summary>
    public void SetPlayhead(double seconds, string videoId)
    {
        var jumped = playhead is not { } before || before.VideoId != videoId || Math.Abs(before.Seconds - seconds) > 5;
        playhead = (videoId, seconds);
        if (active is { } job && job.VideoId == videoId)
        {
            job.Playhead = seconds;
            if (jumped) job.NeedsNudge = true;
        }
        // A jump can change which song matters most (into, or out of, a part that is not in hand).
        if (jumped) Schedule();
    }

    /// <summary>Puts a song in the memory (taking a hold on it), replacing any other copy, most recent last.</summary>
    private void Remember(CapturedTrack captured)
    {
        var before = tracks.GetValueOrDefault(captured.VideoId);
        if (before != captured)
        {
            captured.Retain();
            tracks[captured.VideoId] = captured;
            before?.Release();
        }
        recency.Remove(captured.VideoId);
        recency.Add(captured.VideoId);
    }

    private void Forget(string videoId)
    {
        recency.Remove(videoId);
        if (tracks.Remove(videoId, out var captured)) captured.Release();
    }

    private void ForgetOldSongs()
    {
        while (recency.Count > SongsKeptInMemory)
        {
            var oldest = recency.Find(id => id != playingId && id != upcomingId && id != active?.VideoId
                && id != downloadIds.FirstOrDefault() && !laterIds.Contains(id));
            if (oldest is null) break;
            Forget(oldest);
        }
    }

    // Choosing what to fetch

    private bool NeedsFetching(string videoId) =>
        tracks.GetValueOrDefault(videoId) is { Failure: null } captured && !captured.Track.IsComplete;

    /// <summary>True when audio is missing at or after the listener's place in the song (rather than only behind it).</summary>
    private bool IsMissingAhead(string videoId)
    {
        if (tracks.GetValueOrDefault(videoId)?.Track is not { } track) return false;
        if (track.Info is null) return true;
        var from = track.PacketIndexAt(PlaceIn(videoId));
        return track.FirstGap(from) >= from;
    }

    private double PlaceIn(string videoId) => playhead is { } place && place.VideoId == videoId ? place.Seconds : 0;

    /// <summary>
    /// The song the page should be fetching now: the playing song, while audio from the listener's place onwards is missing;
    /// the next song (its opening is needed before the parts of the playing song the listener skipped); the rest of the
    /// playing song; songs further up the queue, nearest first; songs the listener asked to keep.
    /// </summary>
    private string? MostUrgent()
    {
        if (playingId is not null && NeedsFetching(playingId) && IsMissingAhead(playingId)) return playingId;
        if (upcomingId is not null && NeedsFetching(upcomingId)) return upcomingId;
        if (playingId is not null && NeedsFetching(playingId)) return playingId;
        return laterIds.Find(NeedsFetching) ?? DownloadToFetch();
    }

    // Downloads

    /// <summary>Queues songs to be kept, in this order. Ones already kept are reported as finished at once.</summary>
    public void StartDownloads(IReadOnlyList<string> videoIds)
    {
        var queued = downloadIds.ToHashSet();
        foreach (var videoId in videoIds)
        {
            if (!queued.Add(videoId)) continue;
            if (downloads.Contains(videoId)) ReportKept(videoId);
            else downloadIds.Add(videoId);
        }
        Schedule();
    }

    /// <summary>Removes kept songs from the computer, and stops fetching them for keeping.</summary>
    public void RemoveDownloads(IReadOnlyList<string> videoIds)
    {
        var dropped = videoIds.ToHashSet();
        downloadIds.RemoveAll(dropped.Contains);
        _ = downloads.RemoveAsync(videoIds);
        // A fetch that only the download wanted is given up; one the listener is hearing carries on.
        if (active is { } job && dropped.Contains(job.VideoId)) Schedule();
    }

    /// <summary>
    /// The next song to fetch for keeping, once it is that song's turn; null when none is due. On the way, songs at the head of
    /// the queue that need no fetching are dealt with: ones in hand are written out, failed ones reported.
    /// </summary>
    private string? DownloadToFetch()
    {
        if (!AllowsDownloads) return null;
        while (downloadIds.Count > 0)
        {
            var head = downloadIds[0];
            if (downloads.Contains(head))
            {
                downloadIds.RemoveAt(0);
                ReportKept(head);
                continue;
            }
            if (tracks.GetValueOrDefault(head) is not { } captured)
            {
                // Already fetched for listening, at the quality the account gets: that copy is kept.
                captured = Cached(head) ?? Fresh(head);
                Remember(captured);
                // A long list is fetched without anyone asking for a song to play: its songs must not pile up in memory.
                ForgetOldSongs();
            }
            if (captured.Failure is { } failure)
            {
                downloadIds.RemoveAt(0);
                Forget(head);
                OnDownload?.Invoke(new DownloadEvent.Failed(head, failure));
                continue;
            }
            if (captured.Track.IsComplete)
            {
                downloadIds.RemoveAt(0);
                _ = KeepAsync(captured);
                continue;
            }
            return time.Now() >= downloadsRestUntil ? head : null;
        }
        return null;
    }

    /// <summary>Writes a complete song to the listener's downloads and reports it.</summary>
    private async Task KeepAsync(CapturedTrack captured)
    {
        var format = captured.Format;
        downloadsRestUntil = time.Now() + 1500;
        var bytes = await downloads.StoreAsync(captured, DetailsOf(captured));
        OnDownload?.Invoke(bytes is { } size
            ? new DownloadEvent.Finished(captured.VideoId, size, Quality(format))
            : new DownloadEvent.Failed(captured.VideoId, "There is not enough room on this computer."));
    }

    private CachedTrackDetails DetailsOf(CapturedTrack captured) => new(captured.LoudnessDb, captured.Format, time.Now());

    private void ReportKept(string videoId) => OnDownload?.Invoke(
        new DownloadEvent.Finished(videoId, downloads.Size(videoId), Quality(downloads.Details(videoId)?.Format)));

    private void Schedule()
    {
        if (isDisposed) return;
        // A fetch that has just brought in its song's last missing packet is finished (and kept on disk) before anything else
        // is decided: after that its song no longer counts as wanted.
        if (active is { Captured.Track.IsComplete: true } done)
        {
            Finish(done);
            return;
        }
        var wanted = MostUrgent();
        if (active is { } job)
        {
            if (job.VideoId == wanted)
            {
                Advance(job);
                return;
            }
            trace?.Invoke($"capture of {job.VideoId} set aside for {wanted ?? "nothing"}");
            Release(job);
        }
        if (wanted is null || tracks.GetValueOrDefault(wanted) is not { } captured)
        {
            // Between two downloads there is a short rest: the beat stays on to start the next one.
            if (downloadIds.Count == 0 || !AllowsDownloads) StopBeat();
            else StartBeat();
            tab.IsBusy = false;
            return;
        }
        captured.Retain();
        active = new FetchJob(captured, PlaceIn(wanted), time.Now());
        trace?.Invoke($"capture start {wanted} tab={tab.Phase.GetType().Name}");
        tab.IsBusy = true;
        StartBeat();
        Advance(active);
    }

    // A job's steps

    /// <summary>Takes the job's next step if its phase allows one now. Safe to call at any time.</summary>
    private void Advance(FetchJob job)
    {
        var now = time.Now();
        switch (job.Phase)
        {
            case Phase.WaitingForTab:
                switch (tab.Phase)
                {
                    // The tab's last load failed, perhaps long ago and for a reason that has passed (the network not up yet
                    // after the computer woke). The song gets one fresh load of the tab before it is given up on; with no
                    // connection that load fails at once.
                    case TabPhase.Failed failed when job.HasReloadedTab:
                        Fail(job, failed.Message);
                        break;
                    case TabPhase.Failed:
                        job.HasReloadedTab = true;
                        trace?.Invoke($"capture loads the failed tab again for {job.VideoId}");
                        tab.Reload();
                        break;
                    case TabPhase.Loaded { HasPlayer: true }:
                        Request(job);
                        break;
                    // A page without a player: the site makes one when a page is opened onto a song. A song's page (the
                    // warm-up's) makes its own a moment after it loads: it is given longer before the job's own page
                    // replaces it.
                    case TabPhase.Loaded loaded when now - loaded.AtMilliseconds > (tab.IsOnSongPage ? 10_000 : 1200):
                        OpenPage(job);
                        break;
                }
                break;
            case Phase.Requested requested:
                // No audio buffer has opened. Try the song's own page once, then give up.
                var waited = now - requested.At;
                if (waited > 14_000 && !job.HasOpenedPage) OpenPage(job);
                else if (waited > 30_000) Fail(job, NotLoaded);
                break;
            case Phase.OpeningPage opening:
                if (now - opening.At > 30_000) Fail(job, NotLoaded);
                break;
            case Phase.Receiving receiving:
                Pull(job, receiving, now);
                break;
        }
    }

    /// <summary>Tells the page's player to load the song.</summary>
    private void Request(FetchJob job)
    {
        var requested = new Phase.Requested(time.Now());
        job.Move(requested);
        storage.Set(LastSongKey, job.VideoId);
        _ = LoadAsync();

        async Task LoadAsync()
        {
            var answer = await AskAsync($"window.__boom.load({Quoted(job.Token)}, {Quoted(job.VideoId)})");
            if (active != job || job.Phase != requested) return;
            if (answer != "\"ok\"" && !job.HasOpenedPage) OpenPage(job);
        }
    }

    /// <summary>Opens the song's own page in the tab: the way in when the page has no player.</summary>
    private void OpenPage(FetchJob job)
    {
        job.HasOpenedPage = true;
        job.Move(new Phase.OpeningPage(time.Now()));
        storage.Set(LastSongKey, job.VideoId);
        trace?.Invoke($"capture opens the song's page {job.VideoId}");
        OpenSongPage(job.VideoId);
    }

    private void OpenSongPage(string videoId) =>
        tab.Open($"https://music.youtube.com/watch?v={TrackFolder.SafeName(videoId)}");

    /// <summary>A call into the page. It never throws; null when it failed.</summary>
    private async Task<string?> AskAsync(string expression)
    {
        try
        {
            return await tab.CallAsync(expression);
        }
        catch (Exception e)
        {
            trace?.Invoke($"a call into the page failed: {e.GetType().Name}");
            return null;
        }
    }

    /// <summary>Stops the page fetching for a job and lets the job go. What it captured stays in the song's store.</summary>
    private void Release(FetchJob job)
    {
        if (active != job) return;
        active = null;
        _ = AskAsync($"window.__boom.cancel({Quoted(job.Token)})");
        job.Move(new Phase.WaitingForTab());
        job.Captured.Release();
    }

    private void Finish(FetchJob job)
    {
        var captured = job.Captured;
        var format = captured.Format is { } f ? $"{f.CodecName} itag {f.Itag} {f.Bitrate / 1000}k" : "-";
        trace?.Invoke(string.Create(CultureInfo.InvariantCulture,
            $"capture done {job.VideoId} bytes={captured.Track.HeldBytes} packets={captured.Track.HeldPackets} in {(time.Now() - job.StartedAt) / 1000.0:F1} s format={format}"));
        if (downloadIds.Remove(job.VideoId)) _ = KeepAsync(captured);
        else _ = cache.StoreAsync(captured, DetailsOf(captured));
        Release(job);
        Schedule();
    }

    private void Fail(FetchJob job, string message)
    {
        trace?.Invoke($"capture FAILED {job.VideoId}: {WithoutAddresses(message)}");
        job.Captured.Failure = message;
        var wasDownload = downloadIds.Remove(job.VideoId);
        Release(job);
        job.Captured.OnUpdate?.Invoke();
        if (wasDownload) OnDownload?.Invoke(new DownloadEvent.Failed(job.VideoId, message));
        Schedule();
    }

    /// <summary>The tab started loading again, finished loading, got its player, or failed.</summary>
    private void TabDidChange()
    {
        // Another account (or none) may be given a different quality: what the last one got says nothing now.
        var signIn = (tab.IsSignedIn, tab.ActiveProfileId);
        if (lastSignIn != signIn)
        {
            if (lastSignIn is not null) BestBitrate = 0;
            lastSignIn = signIn;
        }
        if (active is { Phase: not Phase.WaitingForTab } job && tab.Phase is TabPhase.Loading)
        {
            // The page under the fetch went away (a reload, an account switch, a lost browser process). Ask again when the
            // tab is back.
            job.HasOpenedPage = false;
            job.Move(new Phase.WaitingForTab());
        }
        Schedule();
        if (active is null && !didWarmUp && tab.Phase is TabPhase.Loaded { HasPlayer: false }) _ = WarmUpAsync();
    }

    /// <summary>
    /// If the start page came without a player, the first song would pay for a page load. Opening the page of the song played
    /// last (without playing it: the script refuses that while nothing is asked for) gets a player ready while the listener is
    /// still choosing.
    /// </summary>
    private async Task WarmUpAsync()
    {
        await Task.Delay(TimeSpan.FromSeconds(2), time);
        if (isDisposed || didWarmUp || active is not null || tab.Phase is not TabPhase.Loaded { HasPlayer: false }) return;
        if (storage.GetString(LastSongKey) is not { } last) return;
        didWarmUp = true;
        trace?.Invoke("tab warms up on the last song's page");
        OpenSongPage(last);
    }

    // What the page reports

    private void Handle(TapEvent happened)
    {
        switch (happened)
        {
            case TapEvent.Hello or TapEvent.Ready:
                // A fresh page, or its player. If it was opened for the job's song, claim that song in it.
                if (active is { Phase: Phase.OpeningPage } opened)
                    _ = AskAsync($"window.__boom.adopt({Quoted(opened.Token)}, {Quoted(opened.VideoId)})");
                if (happened is TapEvent.Ready) Schedule();
                return;
            case TapEvent.ScriptError error:
                trace?.Invoke($"script error in {error.Where}: {WithoutAddresses(error.Message)}");
                return;
            case TapEvent.Unsupported unsupported:
                trace?.Invoke($"page cannot capture: {WithoutAddresses(unsupported.Reason)}");
                if (active is { } stuck) Fail(stuck, "This computer's browser engine can't play this.");
                return;
        }
        if (active is not { } job) return;
        switch (happened)
        {
            case TapEvent.Player answer when IsAbout(job, answer):
                Take(job, answer);
                break;
            case TapEvent.Player { VideoId: { } other } when other != job.VideoId && job.Receiving is not null
                && job.Recovery == Recovery.None && !job.Captured.Track.IsComplete:
                // The page's player has turned to another song by itself (a signed-in page brings back the last song of its own
                // session a few seconds after it loads). Nothing more will come for the job's song: ask for it again at once
                // instead of waiting for the stall to show. Once only; if the page insists, the slower recovery takes over.
                trace?.Invoke($"the page turned to another song during {job.VideoId}: asking the player again");
                AskAgain(job);
                break;
            case TapEvent.Buffer opened when opened.Token == job.Token:
                if (engine.CreateDemuxer(opened.MimeType) is not { } demuxer)
                {
                    Fail(job, "This song's audio format isn't supported.");
                    return;
                }
                trace?.Invoke(string.Create(CultureInfo.InvariantCulture,
                    $"capture buffer {job.VideoId} {opened.MimeType} after {(time.Now() - job.StartedAt) / 1000.0:F2} s"));
                // A second buffer for the same song (the player started over) replaces the first.
                job.Move(new Phase.Receiving(opened.Id, opened.MimeType, new Probe(demuxer, engine.CreateTrack()),
                    job.Captured.Track.HeldPackets, time.Now()));
                break;
            case TapEvent.Append piece when job.Receiving is { } state && piece.Token == job.Token && piece.Id == state.BufferId
                && !job.Rejected.Contains(piece.Id):
                state.Pieces++;
                state.Bytes += piece.Data.Length;
                Take(job, state, piece.Data);
                break;
            case TapEvent.Restart restart when job.Receiving is { } state && restart.Token == job.Token && restart.Id == state.BufferId:
                state.Demuxer?.Reset();
                // Without a complete header, what was held is a cut-off start.
                state.Probe?.Demuxer.Reset();
                state.Probe?.Pieces.Clear();
                break;
            case TapEvent.End end when job.Receiving is { Demuxer: not null } state && end.Token == job.Token && end.Id == state.BufferId:
                // The player appended the stream's last segment: the last packet in hand is the song's last.
                job.Captured.Track.Seal();
                break;
        }
    }

    /// <summary>
    /// True when a player answer belongs to the job: it carries the job's token, or it is about the job's song in a page that
    /// was opened onto that song and has not been claimed yet.
    /// </summary>
    private static bool IsAbout(FetchJob job, TapEvent.Player answer) =>
        answer.Token == job.Token || (job.Phase is Phase.OpeningPage && answer.VideoId == job.VideoId);

    private void Take(FetchJob job, TapEvent.Player answer)
    {
        if (answer.Status != "OK")
        {
            trace?.Invoke($"the service answered {answer.Status ?? "nothing"} for {job.VideoId}");
            Fail(job, ListenerText(answer.Status, answer.Reason));
            return;
        }
        if (answer.IsLive)
        {
            Fail(job, "Live streams can't be played here.");
            return;
        }
        job.ExpectedSeconds = answer.Seconds;
        if (answer.Seconds is > 0 and var seconds) job.Captured.Track.SetDuration(seconds);
        job.Captured.LoudnessDb = answer.LoudnessDb;
        job.Captured.Format = answer.Chosen;
        if (answer.Chosen?.Bitrate > BestBitrate) BestBitrate = answer.Chosen.Bitrate;
        job.Captured.OnUpdate?.Invoke();
    }

    /// <summary>One piece of the stream: into the probe while the stream is unknown, into the song's store after.</summary>
    private void Take(FetchJob job, Phase.Receiving state, byte[] data)
    {
        if (state.Demuxer is { } known)
        {
            Feed(known, job.Captured.Track, data);
            return;
        }
        if (state.Probe is not { } probe) return;
        probe.Pieces.Add(data);
        Feed(probe.Demuxer, probe.Track, data);
        if (probe.Track.Info is not { } info) return;
        if (info.Duration is { } stated && job.ExpectedSeconds is { } expected && Math.Abs(stated - expected) > 5)
        {
            trace?.Invoke(string.Create(CultureInfo.InvariantCulture,
                $"buffer {state.BufferId} is {stated:F1} s long, the song {expected:F1} s: ignored"));
            job.Rejected.Add(state.BufferId);
            state.Close();
            return;
        }
        if (job.Captured.Track.Info is { } inHand && (inHand.Codec, inHand.Timescale, inHand.Channels) != (info.Codec, info.Timescale, info.Channels))
        {
            // Another account can be given the song in another format: its packets do not go together with the ones in hand.
            Fail(job, "This song's audio changed while it was loading. Play it again.");
            return;
        }
        if (engine.CreateDemuxer(state.MimeType) is not { } demuxer) return;
        trace?.Invoke(string.Create(CultureInfo.InvariantCulture,
            $"capture track {job.VideoId}: {info.Codec} {info.SampleRate:F0} Hz {info.Channels} ch"));
        // The stream is the song: the same bytes go into the song's own store.
        state.Demuxer = demuxer;
        state.Probe = null;
        probe.Dispose();
        foreach (var piece in probe.Pieces) Feed(demuxer, job.Captured.Track, piece);
        if (job.ExpectedSeconds is > 0 and var length) job.Captured.Track.SetDuration(length);
    }

    private void Feed(IDemuxer demuxer, ITrack track, byte[] data)
    {
        try
        {
            demuxer.Feed(data, track);
        }
        catch (DemuxException failure)
        {
            // The pieces after a jump may not line up; the next segment start puts the reader right again.
            trace?.Invoke($"demux error {failure.Kind}");
            demuxer.Reset();
        }
    }

    // Pulling the whole song in

    private void StartBeat()
    {
        if (beat is not null) return;
        beat = new CancellationTokenSource();
        _ = BeatAsync(beat.Token);
    }

    private void StopBeat()
    {
        beat?.Cancel();
        beat = null;
    }

    private async Task BeatAsync(CancellationToken cancel)
    {
        while (true)
        {
            try
            {
                await Task.Delay(TimeSpan.FromMilliseconds(BeatMilliseconds), time, cancel);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            // A beat that was already due when it was stopped.
            if (cancel.IsCancellationRequested) return;
            // Looking again may show that another song has become more urgent, or take the job's next step.
            Schedule();
        }
    }

    private void AskAgain(FetchJob job)
    {
        job.Recovery = Recovery.AskedAgain;
        job.NeedsNudge = true;
        Request(job);
    }

    /// <summary>
    /// While receiving: notes growth, gives up on a long stall, and otherwise keeps the page fetching by moving its playhead.
    /// </summary>
    private void Pull(FetchJob job, Phase.Receiving state, long now)
    {
        var track = job.Captured.Track;
        if (track.Info is null)
        {
            if (now - state.GrewAt <= 30_000) return;
            trace?.Invoke($"capture of {job.VideoId} has no stream header after {state.Pieces} pieces, {state.Bytes} bytes");
            Fail(job, NotLoaded);
            return;
        }
        var held = track.HeldPackets;
        var grew = held != state.Held;
        if (grew)
        {
            state.Held = held;
            state.GrewAt = now;
            job.Recovery = Recovery.None;
            ReportProgress(job);
        }
        var idle = now - state.GrewAt;
        // Nothing has arrived for a while although the page was nudged: its player is stuck. Tell it to load the song again; if
        // that does not help, open the song's page afresh; only then give up. What is already in hand is kept throughout, and
        // fetching resumes at the first missing audio.
        if (idle > 8_000 && job.Recovery == Recovery.None)
        {
            trace?.Invoke($"capture of {job.VideoId} stalled at {held} packets: asking the player again");
            AskAgain(job);
            return;
        }
        if (idle > 8_000 && job.Recovery == Recovery.AskedAgain && !job.HasOpenedPage)
        {
            trace?.Invoke($"capture of {job.VideoId} still stalled: reopening its page");
            job.Recovery = Recovery.ReopenedPage;
            job.NeedsNudge = true;
            OpenPage(job);
            return;
        }
        if (idle > 25_000)
        {
            Fail(job, "This song stopped loading. Check your connection.");
            return;
        }
        // The player fetches only so far ahead of its playhead. When it has stopped (a lull), or the listener has jumped, move
        // its playhead to the first audio missing from the listener's place on (wrapping round to earlier gaps), and it fetches
        // on from there.
        if (!job.NeedsNudge && (grew || idle <= 600)) return;
        if (track.FirstGap(track.PacketIndexAt(job.Playhead)) is not { } gap) return;
        job.NeedsNudge = false;
        var target = Math.Max(0, track.TimeOfPacket(gap) - 0.4);
        if (state.LastNudge is { } last && last.Target == target && now - last.At < 500) return;
        state.LastNudge = (target, now);
        _ = PumpAsync(job, target, isQuiet: idle > 3_000);
    }

    private async Task PumpAsync(FetchJob job, double target, bool isQuiet)
    {
        var place = target.ToString("F3", CultureInfo.InvariantCulture);
        var answer = await AskAsync($"window.__boom.pump({Quoted(job.Token)}, {place})");
        // While audio flows the answer is of no interest; when it has stopped, it says what the page's player is doing.
        if (isQuiet && answer is not null) trace?.Invoke($"page while {job.VideoId} is quiet: {WithoutAddresses(answer)}");
    }

    private void ReportProgress(FetchJob job)
    {
        if (!downloadIds.Contains(job.VideoId)) return;
        var progress = (job.VideoId, Math.Round(job.Captured.Track.CoveredFraction * 50) / 50);
        if (lastDownloadProgress == progress) return;
        lastDownloadProgress = progress;
        OnDownload?.Invoke(new DownloadEvent.Progress(progress.Item1, progress.Item2));
    }

    /// <summary>A string as a JavaScript literal.</summary>
    private static string Quoted(string text) => $"\"{JsonEncodedText.Encode(text)}\"";

    /// <summary>"Opus 270 kbps", for the downloads list.</summary>
    private static string? Quality(AudioOffer? format) => format is null ? null : $"{format.CodecName} {format.Bitrate / 1000} kbps";

    /// <summary>What the page says may name a signed address: that never reaches the log.</summary>
    private static string WithoutAddresses(string text) => text.Contains("://", StringComparison.Ordinal) ? "(names an address)" : text;

    private static string ListenerText(string? status, string? reason) => status switch
    {
        "LOGIN_REQUIRED" => "Sign in to play this song.",
        "UNPLAYABLE" or "ERROR" => reason is null ? "This song can't be played." : $"This song can't be played: {reason}",
        "AGE_VERIFICATION_REQUIRED" or "CONTENT_CHECK_REQUIRED" => "Sign in to confirm your age to play this.",
        _ => reason ?? "This song can't be played right now.",
    };
}
