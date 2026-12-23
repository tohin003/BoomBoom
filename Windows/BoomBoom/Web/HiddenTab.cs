using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.Channels;
using BoomBoom.Logic;
using BoomBoom.UI;
using Microsoft.UI.Dispatching;
using Microsoft.Web.WebView2.Core;

namespace BoomBoom.Web;

/// <summary>
/// The hidden browser tab: one WebView2 on music.youtube.com, with ads stripped, kept silent, and with the shared page
/// script inside (<c>boom-tap.js</c>). It holds the listener's Google sign-in (the browser profile's own cookies), and its
/// player fetches the audio that the app then plays itself.
/// <para>Up to three Google accounts are kept apart in browser profiles, each with its own cookies and storage. Only the
/// active one has a tab; switching takes that one down and makes a new one on the other profile.</para>
/// <para>Everything here runs on the UI thread, but for reading the script's messages.</para>
/// </summary>
internal sealed partial class HiddenTab : ICaptureTab, ISessionBackend, IDisposable
{
    public const string Host = "music.youtube.com";
    private const string Origin = "https://" + Host;
    private const string Home = Origin + "/";

    /// <summary>How many Google accounts the app keeps at once, each in its own profile.</summary>
    private const int MostProfiles = 3;

    /// <summary>The browser's own default profile.</summary>
    private const string DefaultProfile = "default";

    private const string ProfilesKey = "web.profiles";
    private const string ActiveProfileKey = "web.activeProfile";
    private const string DroppedProfilesKey = "web.droppedProfiles";
    private const string SessionKey = "web.session";

    /// <summary>Written by the capture broker (its LastSongKey).</summary>
    private const string LastSongKey = "capture.lastVideoId";

    /// <summary>How long after its last work the page keeps its frames.</summary>
    public static readonly TimeSpan Settle = TimeSpan.FromSeconds(45);

    /// <summary>The pauses before a failed tab is loaded again; the last one repeats.</summary>
    private static readonly int[] RetryWaits = [2, 5, 15, 30, 60];

    /// <summary>How long a search or a page waits for the browser before it goes without the sign-in.</summary>
    private static readonly TimeSpan LongestStart = TimeSpan.FromSeconds(15);

    /// <summary>How long a page waits for the look at the consent cookie before it loads without it. A browser that is still
    /// starting takes seconds to answer, and would load no page sooner either.</summary>
    private static readonly TimeSpan LongestConsent = TimeSpan.FromSeconds(12);

    /// <summary>A tab whose process dies twice within this time is made again only after a pause.</summary>
    private const long SoonMilliseconds = 30_000;

    /// <summary>One WebView, from the moment it is asked for until it is taken down. Its callbacks name it, so that one
    /// taken down says nothing any more.</summary>
    private sealed class Life(string profile)
    {
        public string Profile { get; } = profile;
        public Stage Stage { get; set; } = new Stage.Making(null);

        /// <summary>The page load whose end is awaited; the end of any other one is of a page being left.</summary>
        public ulong? Navigation { get; set; }

        /// <summary>How many pages were asked for: each first looks at the consent cookie, and only the last one then loads.</summary>
        public int Asked { get; set; }

        /// <summary>The WebView once it is there, null when it could not be made or was taken down before.</summary>
        public TaskCompletionSource<CoreWebView2?> Ready { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    private abstract record Stage
    {
        /// <param name="Address">What it loads as soon as it is there.</param>
        public sealed record Making(string? Address) : Stage;
        /// <param name="Web">Held here for as long as the tab lives: the browser's events go through this very object, and
        /// one that nobody holds is collected and then called.</param>
        public sealed record Open(HostWindow Window, CoreWebView2Controller Controller, CoreWebView2 Web) : Stage;
        public sealed record Gone : Stage;
    }

    /// <summary>What the data client needs to act as this tab.</summary>
    internal readonly record struct Session(PageSession Page, IReadOnlyDictionary<string, string> Cookies, string UserAgent,
        string Profile)
    {
        public override string ToString() => Page.ToString();
    }

    private readonly DispatcherQueue ui = DispatcherQueue.GetForCurrentThread();
    private readonly IKeyValueStore storage;
    private readonly INetworkWatch network;
    private readonly FrameGate frames;
    private readonly string script;
    private readonly AdRules adRules;
    private readonly AdRules tabRules;
    private readonly IReadOnlyList<(string Address, bool OnlyStyleSheets)> filters;
    private readonly Channel<(Life From, string Text)> messages =
        Channel.CreateUnbounded<(Life, string)>(new UnboundedChannelOptions { SingleReader = true });

    /// <summary>Null until the start, and after the end.</summary>
    private Life? life;
    private List<string> profileIds;

    /// <summary>Profiles no account owns any more, whose data is not deleted yet.</summary>
    private readonly List<string> dropped;
    private PageSession page;

    /// <summary>The page being loaded, while one is on its way: the page being left can still report for a moment, and its
    /// player must not be taken for the new page's.</summary>
    private string? expectedPage;
    private CancellationTokenSource? retry;
    private int retriesSinceLoaded;
    private long? lostAt;

    public HiddenTab(Browser browser, IKeyValueStore storage, INetworkWatch network)
    {
        Browser = browser;
        this.storage = storage;
        this.network = network;
        script = BridgeScript + Resource("boom-tap.js") + "\nif (window.__boom) { window.__boom.setShelves(false); }\n";
        var (ads, looks) = (Resource("ad-rules.json"), Resource("tab-rules.json"));
        adRules = AdRules.Parse(ads, Trace.Write);
        tabRules = AdRules.Parse(looks, Trace.Write);
        filters = [.. RequestFilters.From(ads, out var left), .. RequestFilters.From(looks, out var alsoLeft)];
        if (left + alsoLeft > 0) Trace.Write($"{left + alsoLeft} block rules are not applied: no filter can be made of them");
        frames = new FrameGate(Settle, isOpen =>
        {
            if (life?.Stage is Stage.Open open) Try(() => open.Controller.IsVisible = isOpen);
        });

        var ids = new List<string> { DefaultProfile };
        foreach (var id in Saved(ProfilesKey))
            if (Guid.TryParse(id, out _) && !ids.Contains(id) && ids.Count < MostProfiles) ids.Add(id);
        var wanted = storage.GetString(ActiveProfileKey);
        ActiveProfileId = wanted is not null && ids.Contains(wanted) ? wanted : DefaultProfile;
        // A profile that is neither active nor signed in was left by an "add account" the app was closed during.
        var empty = ids.Where(id => id != DefaultProfile && id != ActiveProfileId && !SavedPage(id).IsSignedIn).ToList();
        dropped = [.. Saved(DroppedProfilesKey).Where(id => Guid.TryParse(id, out _)).Union(empty).Except(ids.Except(empty))];
        profileIds = [.. ids.Except(empty)];
        page = SavedPage(ActiveProfileId);
        // The cookies are read fresh from the profile's store; the remembered flag only bridges the first moments.
        IsSignedIn = page.IsSignedIn;
        SaveProfiles();
        network.Changed += NetworkChanged;
        _ = Task.Run(ReadMessagesAsync);
    }

    /// <summary>Shared with the sign-in window: one browser process, one folder.</summary>
    public Browser Browser { get; }

    public TabPhase Phase { get; private set; } = new TabPhase.Loading();
    public event Action? PhaseChanged;
    public event Action<TapEvent>? EventReceived;

    public BackendState State => Phase switch
    {
        TabPhase.Loading => new BackendState.Starting(),
        TabPhase.Failed failed => new BackendState.Failed(failed.Message),
        _ => new BackendState.Ready(),
    };
    public event Action? Changed;

    public bool IsSignedIn { get; private set; }
    public string ActiveProfileId { get; private set; }

    /// <summary>True when the page in the tab is a song's own page, which makes its player a moment after it loads.</summary>
    public bool IsOnSongPage => Address is { AbsolutePath: "/watch" };

    public bool IsBusy
    {
        get;
        set
        {
            field = value;
            LookAtWork();
        }
    }

    /// <summary>For the trace: whether the page gets its animation frames now.</summary>
    public bool HasFrames => frames.IsOpen;

    /// <summary>Ad, tracking and picture requests refused since launch.</summary>
    public long Refused => adRules.Refused + tabRules.Refused;

    private Uri? Address
    {
        get
        {
            string? source = null;
            if (life?.Stage is Stage.Open open) Try(() => source = open.Web.Source);
            return Uri.TryCreate(source, UriKind.Absolute, out var address) ? address : null;
        }
    }

    // Loading

    /// <summary>Starts the browser and loads YouTube Music in the tab.</summary>
    public void Start()
    {
        if (life is not null) return;
        Reload();
        _ = DeleteDroppedAsync();
    }

    public void Reload()
    {
        Move(new TabPhase.Loading());
        LoadStartPage();
    }

    /// <summary>Opens a page of the site in the tab (a song's own page, when the player is not there yet).</summary>
    public void Open(string url)
    {
        expectedPage = PageKey(url);
        Move(new TabPhase.SwitchingPage());
        Load(url);
    }

    /// <summary>
    /// The site's home page has no player for a signed-in account, and a song would wait for a second page: such an account
    /// starts on the page of the song played last (nothing plays there by itself: the script refuses that while no song is
    /// asked for).
    /// </summary>
    private void LoadStartPage()
    {
        var last = storage.GetString(LastSongKey);
        var url = IsSignedIn && last is not null && VideoId().IsMatch(last) ? $"{Home}watch?v={last}" : Home;
        expectedPage = PageKey(url);
        Load(url);
    }

    private void Load(string url)
    {
        if (life is null or { Stage: Stage.Gone })
        {
            life = new Life(ActiveProfileId);
            _ = MakeAsync(life);
        }
        if (life.Stage is Stage.Open open)
        {
            life.Navigation = null;
            _ = NavigateAsync(life, open.Web, url);
        }
        else
        {
            life.Stage = new Stage.Making(url);
        }
    }

    private async Task NavigateAsync(Life asked, CoreWebView2 web, string url)
    {
        var mine = ++asked.Asked;
        await GiveConsentCookieAsync(web);
        if (asked == life && asked.Stage is Stage.Open && mine == asked.Asked) Try(() => web.Navigate(url));
    }

    /// <summary>
    /// Without a consent cookie the site sends listeners in the EU to consent.youtube.com, where no song plays. A profile that
    /// has none gets "reject all"; the listener's own answer stays. Never throws: the page loads in any case.
    /// </summary>
    private static async Task GiveConsentCookieAsync(CoreWebView2 web)
    {
        try
        {
            var cookies = await CookiesAsync(web).WaitAsync(LongestConsent);
            if (cookies is not null && ConsentCookie.IsMissing(cookies))
            {
                var cookie = web.CookieManager.CreateCookie(ConsentCookie.Name, ConsentCookie.RejectAll, ".youtube.com", "/");
                cookie.IsSecure = true;
                cookie.Expires = DateTimeOffset.UtcNow.AddYears(1).ToUnixTimeSeconds();
                web.CookieManager.AddOrUpdateCookie(cookie);
                cookies = await CookiesAsync(web).WaitAsync(LongestConsent);
            }
            Trace.Write(cookies is not null && !ConsentCookie.IsMissing(cookies) ? "tab: consent cookie there" : "tab: no consent cookie");
        }
        catch (Exception error)
        {
            Trace.Fault("the consent cookie", error);
        }
    }

    /// <summary>A message from a page other than the one being loaded, while one is on its way, comes from the page being left.</summary>
    private bool IsFromPageBeingLeft(string? href) =>
        expectedPage is { } expected && Phase is TabPhase.Loading or TabPhase.SwitchingPage && href is not null && PageKey(href) != expectedPage;

    /// <summary>
    /// The one place the tab's phase changes. <paramref name="always"/> announces it even when the phase stays the same: a
    /// new WebView starts in Loading too, and the capture broker must hear that the page under its fetch is gone.
    /// </summary>
    private void Move(TabPhase next, bool always = false)
    {
        if (next == Phase && !always) return;
        var before = State;
        Phase = next;
        Trace.Write(next switch
        {
            TabPhase.Loading => "tab loading",
            TabPhase.Loaded loaded => $"tab loaded {Place(Address)} player={loaded.HasPlayer} signedIn={IsSignedIn}",
            TabPhase.SwitchingPage => "tab opening a song's page",
            TabPhase.Failed failed => $"tab failed: {failed.Message}",
            _ => "",
        });
        retry?.Cancel();
        retry = null;
        // A page on its way in, or just in, has work to do (its player, its session check): frames for a while.
        frames.Touch();
        LookAtWork();
        if (next is TabPhase.Loaded) retriesSinceLoaded = 0;
        if (next is TabPhase.Failed) _ = LoadAgainLaterAsync();
        if (State != before || always) Changed?.Invoke();
        PhaseChanged?.Invoke();
    }

    private void LookAtWork() => frames.HasWork = IsBusy || Phase is TabPhase.Loading or TabPhase.SwitchingPage;

    /// <summary>
    /// A tab that failed to load is loaded again by itself, a little later each time, so music can start once the connection
    /// is back without the listener having to do anything (or even know there is a tab).
    /// </summary>
    private async Task LoadAgainLaterAsync()
    {
        var wait = RetryWaits[Math.Min(retriesSinceLoaded, RetryWaits.Length - 1)];
        retriesSinceLoaded++;
        var mine = retry = new CancellationTokenSource();
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(wait), mine.Token);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        Trace.Write($"tab loads again after a failure (try {retriesSinceLoaded})");
        Reload();
    }

    private void NetworkChanged()
    {
        if (!network.IsOnline || Phase is not TabPhase.Failed || life is null) return;
        Trace.Write("tab loads again: the network is back");
        Reload();
    }

    /// <summary>A page finished loading, or its player appeared.</summary>
    private void PageArrived(bool hasPlayer)
    {
        if (Phase is TabPhase.Loaded now)
        {
            if (hasPlayer && !now.HasPlayer) Move(now with { HasPlayer = true });
        }
        else
        {
            Move(new TabPhase.Loaded(hasPlayer, TimeProvider.System.Now()));
        }
    }

    // Talking to the page

    public async Task<string?> CallAsync(string expression)
    {
        if (life?.Stage is not Stage.Open open) return null;
        try
        {
            var answer = await open.Web.ExecuteScriptAsync(
                $"(function(){{ try {{ return {expression}; }} catch (e) {{ return null; }} }})()");
            return answer is null or "" or "null" ? null : answer;
        }
        catch (Exception)
        {
            // The tab was taken down, or its process died, while the page was thinking.
            return null;
        }
    }

    private void Receive(Life from, CoreWebView2WebMessageReceivedEventArgs message)
    {
        if (from != life || !message.Source.StartsWith(Home, StringComparison.Ordinal)) return;
        messages.Writer.TryWrite((from, message.WebMessageAsJson));
    }

    /// <summary>In order, on a thread of its own: a song's audio comes as megabytes of text.</summary>
    private async Task ReadMessagesAsync()
    {
        await foreach (var (from, text) in messages.Reader.ReadAllAsync().ConfigureAwait(false))
        {
            if (TapEvent.Parse(text) is { } read) ui.TryEnqueue(() => { if (from == life) Handle(read); });
        }
    }

    private void Handle(TapEvent read)
    {
        var href = read switch { TapEvent.Hello hello => hello.Href, TapEvent.Ready ready => ready.Href, _ => null };
        if (IsFromPageBeingLeft(href))
        {
            Trace.Write("a message from the page being left: ignored");
            return;
        }
        if (read is TapEvent.Ready)
        {
            PageArrived(hasPlayer: true);
            _ = ReadPageSessionAsync();
        }
        if (read is TapEvent.Player answer)
        {
            // What tells a song that is refused, and why, from one that got lost.
            Trace.Write($"player's answer: asked={answer.Token is not null} status={Plain(answer.Status)} reason={Plain(answer.Reason)} " +
                $"formats={answer.Audio.Count} chosen={answer.Chosen?.Itag.ToString() ?? "-"}");
        }
        EventReceived?.Invoke(read);
    }

    // The session

    /// <summary>For the data client, once the browser is there; null without one.</summary>
    internal async Task<Session?> SessionAsync()
    {
        while (life is { } asked)
        {
            CoreWebView2? web;
            try
            {
                web = await asked.Ready.Task.WaitAsync(LongestStart);
            }
            catch (TimeoutException)
            {
                return null;
            }
            var cookies = web is null ? null : await CookiesAsync(web);
            // The listener switched accounts meanwhile: this is the other one's.
            if (asked != life) continue;
            if (web is null || cookies is null) return null;
            string agent;
            try
            {
                agent = web.Settings.UserAgent;
            }
            catch (Exception)
            {
                return null;
            }
            NoteCookies(cookies);
            return new Session(page, cookies, agent, ActiveProfileId);
        }
        return null;
    }

    /// <summary>The site's cookies in this view's profile, by name; null when the browser did not answer.</summary>
    internal static async Task<IReadOnlyDictionary<string, string>?> CookiesAsync(CoreWebView2 web)
    {
        try
        {
            var cookies = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (var cookie in await web.CookieManager.GetCookiesAsync(Home)) cookies[cookie.Name] = cookie.Value;
            return cookies;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private void NoteCookies(IReadOnlyDictionary<string, string> cookies)
    {
        var signedIn = PageSession.AreSignedIn(cookies);
        if (signedIn != page.IsSignedIn)
        {
            page = page with { IsSignedIn = signedIn };
            SavePage();
        }
        if (signedIn == IsSignedIn) return;
        IsSignedIn = signedIn;
        Trace.Write($"sign-in changed: signedIn={signedIn}");
        Changed?.Invoke();
        // The page in the tab still shows the old account state.
        Reload();
    }

    /// <summary>Nothing tells of a changed cookie: they are looked at a moment after each page.</summary>
    private async Task LookAtCookiesAsync(TimeSpan delay)
    {
        await Task.Delay(delay);
        if (life is { Stage: Stage.Open open } asked && await CookiesAsync(open.Web) is { } cookies && asked == life)
            NoteCookies(cookies);
    }

    private async Task ReadPageSessionAsync()
    {
        var asked = life;
        if (await CallAsync("window.__boom.session()") is not { } text || asked != life) return;
        if (WebJson.Read(text, WebJson.Default.PageSession) is not { } answer) return;
        page = page.Merging(answer);
        SavePage();
    }

    private void SavePage() => storage.Set(SessionKeyOf(ActiveProfileId), page.ToJson());

    private PageSession SavedPage(string id) => PageSession.FromJson(storage.GetString(SessionKeyOf(id)));

    private static string SessionKeyOf(string id) => id == DefaultProfile ? SessionKey : $"{SessionKey}.{id}";

    // Profiles

    public IReadOnlyList<SessionProfile> Profiles =>
        [.. profileIds.Select(id => new SessionProfile(id, IsProfileSignedIn(id), id == ActiveProfileId))];

    public int ProfileLimit => MostProfiles;

    /// <summary>As its saved session last said; only the active one is read live.</summary>
    private bool IsProfileSignedIn(string id) => id == ActiveProfileId ? IsSignedIn : SavedPage(id).IsSignedIn;

    /// <summary>
    /// A profile to sign another account in to, without switching to it: an empty one if there is one (the default profile,
    /// once signed out, is used again), otherwise a new one. Null when all are taken.
    /// </summary>
    public string? AddProfile()
    {
        if (profileIds.FirstOrDefault(id => !IsProfileSignedIn(id)) is { } empty) return empty;
        if (profileIds.Count >= MostProfiles) return null;
        var added = Guid.NewGuid().ToString();
        profileIds = [.. profileIds, added];
        SaveProfiles();
        Trace.Write($"profile {profileIds.Count} of {MostProfiles} added");
        Changed?.Invoke();
        return added;
    }

    /// <summary>
    /// Takes the tab off the active profile and puts a new one, signed in as the other account, in its place. Whatever plays
    /// keeps playing: the capture broker hears that the page is new and asks it again.
    /// </summary>
    public void SwitchProfile(string id)
    {
        if (id == ActiveProfileId || !profileIds.Contains(id)) return;
        var previous = ActiveProfileId;
        var wasSignedIn = IsSignedIn;
        var hasStarted = life is not null;
        TakeDown();
        ActiveProfileId = id;
        SaveProfiles();
        page = SavedPage(id);
        IsSignedIn = page.IsSignedIn;
        Trace.Write($"profile {profileIds.IndexOf(id) + 1} of {profileIds.Count} is active, signed in: {IsSignedIn}");
        // A profile whose Google session ended while it was active holds nothing worth keeping.
        if (previous != DefaultProfile && !wasSignedIn) Drop(previous);
        Move(new TabPhase.Loading(), always: true);
        if (hasStarted) LoadStartPage();
    }

    public Task SignOutAsync() => RemoveProfileAsync(ActiveProfileId);

    /// <summary>
    /// Signs a profile out. Another profile is deleted; the default one is emptied and stays. When the active profile goes,
    /// the tab moves to the first other signed-in one, or else to the default one.
    /// </summary>
    public async Task RemoveProfileAsync(string id)
    {
        if (!profileIds.Contains(id)) return;
        Trace.Write($"signing out profile {profileIds.IndexOf(id) + 1} of {profileIds.Count}");
        // The tab leaves the profile before its data goes, so no page of it is left signed in.
        if (id == ActiveProfileId) SwitchProfile(profileIds.FirstOrDefault(other => other != id && IsProfileSignedIn(other)) ?? DefaultProfile);
        if (id != DefaultProfile)
        {
            Drop(id);
            Changed?.Invoke();
            return;
        }
        // The account stays in the list when its cookies could not be deleted: it is signed in still.
        if (!await EraseAsync(id, delete: false)) throw new InvalidOperationException("The profile's data could not be deleted.");
        if (id == ActiveProfileId)
        {
            page = page.SignedOut();
            SavePage();
            IsSignedIn = false;
            Changed?.Invoke();
            Reload();
        }
        else
        {
            storage.Set(SessionKeyOf(id), SavedPage(id).SignedOut().ToJson());
            Changed?.Invoke();
        }
    }

    /// <summary>
    /// The sign-in window closed, whether Google sent the listener back or they gave up. A profile that is signed in now
    /// becomes the active one; a new profile left empty is removed.
    /// </summary>
    public async Task DidFinishSignInAsync(string profile)
    {
        if (!profileIds.Contains(profile)) return;
        if (profile == ActiveProfileId)
        {
            await LookAtCookiesAsync(TimeSpan.Zero);
            return;
        }
        var cookies = await WithProfileAsync(profile, CookiesAsync);
        if (profile == ActiveProfileId || !profileIds.Contains(profile)) return;
        // No answer is not a "no": the profile is kept, and looked at again when it is next signed in to.
        if (cookies is null) return;
        var signedIn = PageSession.AreSignedIn(cookies);
        storage.Set(SessionKeyOf(profile), (SavedPage(profile) with { IsSignedIn = signedIn }).ToJson());
        if (signedIn)
        {
            SwitchProfile(profile);
        }
        else if (profile != DefaultProfile)
        {
            Drop(profile);
            Changed?.Invoke();
        }
    }

    /// <summary>The browser's name for a profile; null is its default one.</summary>
    internal static string? BrowserNameOf(string profile) => profile == DefaultProfile ? null : $"boom-{profile}";

    /// <summary>Takes a profile that is neither active nor the default one off the list, and deletes its data.</summary>
    private void Drop(string id)
    {
        if (id == ActiveProfileId || id == DefaultProfile) return;
        profileIds = [.. profileIds.Where(other => other != id)];
        dropped.Add(id);
        SaveProfiles();
        storage.Remove(SessionKeyOf(id));
        _ = DeleteDroppedAsync();
    }

    /// <summary>What cannot be deleted now stays on the list for the next launch.</summary>
    private async Task DeleteDroppedAsync()
    {
        foreach (var id in dropped.ToList())
        {
            if (!await EraseAsync(id, delete: true)) continue;
            dropped.Remove(id);
            SaveProfiles();
        }
    }

    /// <summary>Removes the sign-in and everything the site kept from a profile (it only ever holds those sites).</summary>
    private async Task<bool> EraseAsync(string id, bool delete)
    {
        const int deletePending = unchecked((int)0x8007012F);
        try
        {
            using var window = new HostWindow(HostWindow.ForTab);
            var controller = await Browser.OpenAsync(window, BrowserNameOf(id));
            controller.CoreWebView2.CookieManager.DeleteAllCookies();
            await controller.CoreWebView2.Profile.ClearBrowsingDataAsync();
            // Deleting it closes its views.
            if (delete) controller.CoreWebView2.Profile.Delete();
            else controller.Close();
            return true;
        }
        catch (Exception error) when (error.HResult == deletePending)
        {
            return true;
        }
        catch (Exception error)
        {
            Trace.Fault("deleting a profile's data", error);
            return false;
        }
    }

    /// <summary>Asks something of a profile that has no tab.</summary>
    private async Task<T?> WithProfileAsync<T>(string id, Func<CoreWebView2, Task<T?>> ask) where T : class
    {
        try
        {
            using var window = new HostWindow(HostWindow.ForTab);
            var controller = await Browser.OpenAsync(window, BrowserNameOf(id));
            var answer = await ask(controller.CoreWebView2);
            controller.Close();
            return answer;
        }
        catch (Exception error)
        {
            Trace.Fault("looking at a profile", error);
            return null;
        }
    }

    private void SaveProfiles()
    {
        storage.Set(ProfilesKey, JsonSerializer.Serialize([.. profileIds], WebJson.Default.StringArray));
        storage.Set(DroppedProfilesKey, JsonSerializer.Serialize([.. dropped], WebJson.Default.StringArray));
        storage.Set(ActiveProfileKey, ActiveProfileId);
    }

    private string[] Saved(string key) => WebJson.Read(storage.GetString(key), WebJson.Default.StringArray) ?? [];

    // The WebView

    private async Task MakeAsync(Life made)
    {
        HostWindow? window = null;
        CoreWebView2Controller? controller = null;
        try
        {
            window = new HostWindow(HostWindow.ForTab);
            controller = await Browser.OpenAsync(window, BrowserNameOf(made.Profile));
            var web = controller.CoreWebView2;
            await PrepareAsync(made, web);
            await GiveConsentCookieAsync(web);
            if (made == life && made.Stage is Stage.Making { Address: var address })
            {
                made.Stage = new Stage.Open(window, controller, web);
                controller.IsVisible = frames.IsOpen;
                if (address is not null) web.Navigate(address);
                made.Ready.TrySetResult(web);
                return;
            }
        }
        catch (Exception error)
        {
            Trace.Fault("making the tab", error);
            if (made == life)
            {
                Browser.Forget();
                made.Stage = new Stage.Gone();
                Move(new TabPhase.Failed(error is BrowserMissingException
                    ? "BoomBoom needs Microsoft WebView2, which is missing on this PC. Install it from " +
                        "https://go.microsoft.com/fwlink/p/?LinkId=2124703 and the music starts by itself."
                    : "The part of Windows that fetches the music didn't start. BoomBoom tries again by itself."));
            }
        }
        // Not wanted any more, or not made.
        made.Ready.TrySetResult(null);
        Try(() => controller?.Close());
        window?.Dispose();
    }

    private async Task PrepareAsync(Life made, CoreWebView2 web)
    {
        var environment = await Browser.EnvironmentAsync();
        web.IsMuted = true;
        web.Settings.AreDefaultContextMenusEnabled = false;
        web.Settings.AreDefaultScriptDialogsEnabled = false;
        web.Settings.AreDevToolsEnabled = false;
        web.Settings.AreHostObjectsAllowed = false;
        web.Settings.IsBuiltInErrorPageEnabled = false;
        web.Settings.IsGeneralAutofillEnabled = false;
        web.Settings.IsPasswordAutosaveEnabled = false;
        web.Settings.IsStatusBarEnabled = false;

        web.WebMessageReceived += (_, message) => Receive(made, message);
        web.NavigationStarting += (_, load) =>
        {
            // The tab stays on web pages; an app link or a store page is refused.
            if (Uri.TryCreate(load.Uri, UriKind.Absolute, out var address) && address.Scheme is "https" or "about" or "blob")
                made.Navigation = load.NavigationId;
            else load.Cancel = true;
        };
        web.NavigationCompleted += (_, load) => LoadEnded(made, load);
        web.NewWindowRequested += (_, request) => request.Handled = true;
        web.LaunchingExternalUriScheme += (_, request) => request.Cancel = true;
        web.PermissionRequested += (_, request) => request.State = CoreWebView2PermissionState.Deny;
        web.DownloadStarting += (_, request) => request.Cancel = true;
        // "Leave this page?": always. No other question is answered.
        web.ScriptDialogOpening += (_, dialog) => { if (dialog.Kind == CoreWebView2ScriptDialogKind.Beforeunload) dialog.Accept(); };
        web.ProcessFailed += (_, failure) => ProcessFailed(made, failure);
        web.WebResourceRequested += (_, request) =>
        {
            var url = request.Request.Uri;
            if (adRules.Refuses(url) || tabRules.Refuses(url, request.ResourceContext == CoreWebView2WebResourceContext.Stylesheet))
                request.Response = environment.CreateWebResourceResponse(null, 403, "Refused", "");
        };
        foreach (var (address, onlyStyleSheets) in filters)
        {
            web.AddWebResourceRequestedFilter(address,
                onlyStyleSheets ? CoreWebView2WebResourceContext.Stylesheet : CoreWebView2WebResourceContext.All,
                CoreWebView2WebResourceRequestSourceKinds.All);
        }
        await web.AddScriptToExecuteOnDocumentCreatedAsync(script);
        Trace.Write($"browser: WebView2 {environment.BrowserVersionString}, {filters.Count} filters");
    }

    private void LoadEnded(Life made, CoreWebView2NavigationCompletedEventArgs load)
    {
        if (made != life || load.NavigationId != made.Navigation) return;
        if (load.IsSuccess)
        {
            PageArrived(hasPlayer: false);
            _ = ReadPageSessionAsync();
            _ = LookAtCookiesAsync(TimeSpan.FromMilliseconds(400));
            return;
        }
        Trace.Write($"tab failed to load: {load.WebErrorStatus}, answer {load.HttpStatusCode}");
        // Its player was there already: the page only stopped loading something else.
        if (load.WebErrorStatus == CoreWebView2WebErrorStatus.OperationCanceled && Phase is TabPhase.Loaded) return;
        Move(new TabPhase.Failed("Couldn't reach YouTube Music. Check your connection."));
    }

    private void ProcessFailed(Life made, CoreWebView2ProcessFailedEventArgs failure)
    {
        if (made != life) return;
        Trace.Write($"tab process failed: {failure.ProcessFailedKind}, {failure.Reason}");
        // The browser makes its other processes again by itself, and a page that hangs is reopened by the capture broker.
        if (failure.ProcessFailedKind is not (CoreWebView2ProcessFailedKind.BrowserProcessExited or CoreWebView2ProcessFailedKind.RenderProcessExited)) return;
        if (failure.ProcessFailedKind == CoreWebView2ProcessFailedKind.BrowserProcessExited) Browser.Forget();
        TakeDown();
        var now = Environment.TickCount64;
        var isAgain = now - lostAt < SoonMilliseconds;
        lostAt = now;
        if (isAgain)
        {
            Move(new TabPhase.Failed("YouTube Music stopped working. BoomBoom loads it again by itself."));
            return;
        }
        Move(new TabPhase.Loading(), always: true);
        LoadStartPage();
    }

    /// <summary>For good: nothing of it reaches this object again, and its page stops.</summary>
    private void TakeDown()
    {
        if (life is not { } old) return;
        var stage = old.Stage;
        old.Stage = new Stage.Gone();
        old.Ready.TrySetResult(null);
        if (stage is not Stage.Open open) return;
        Try(open.Controller.Close);
        open.Window.Dispose();
    }

    public void Dispose()
    {
        network.Changed -= NetworkChanged;
        retry?.Cancel();
        frames.Stop();
        TakeDown();
        life = null;
        messages.Writer.TryComplete();
    }

    /// <summary>For the data client, which works on other threads.</summary>
    internal Task<T> OnUiAsync<T>(Func<Task<T>> work)
    {
        if (ui.HasThreadAccess) return work();
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        var isQueued = ui.TryEnqueue(async () =>
        {
            try
            {
                done.TrySetResult(await work());
            }
            catch (Exception error)
            {
                done.TrySetException(error);
            }
        });
        // The app is closing.
        if (!isQueued) done.TrySetCanceled();
        return done.Task;
    }

    /// <summary>For the WebView's own calls: every one of them throws once its process is gone, which ProcessFailed tells.</summary>
    private static void Try(Action act)
    {
        try
        {
            act();
        }
        catch (Exception error)
        {
            Trace.Fault("the browser", error);
        }
    }

    /// <summary>The script looks for the iPhone's message handler; on the music site's own page the same name leads here.</summary>
    private const string BridgeScript =
        "(function () {\n" +
        $"  if (location.origin !== '{Origin}' || window.top !== window || !window.chrome || !window.chrome.webview) return;\n" +
        "  const app = window.chrome.webview;\n" +
        "  window.webkit = window.webkit || {};\n" +
        "  window.webkit.messageHandlers = { boom: { postMessage: function (m) { app.postMessage(m); } } };\n" +
        "})();\n";

    private static string Resource(string name)
    {
        using var stream = typeof(HiddenTab).Assembly.GetManifestResourceStream(name)
            ?? throw new InvalidOperationException($"{name} is not in the app.");
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd();
    }

    /// <summary>A page's identity: its path and the song it is about.</summary>
    private static string PageKey(string url) => Uri.TryCreate(url, UriKind.Absolute, out var address)
        ? $"{address.AbsolutePath.TrimEnd('/')}?v={SongInQuery().Match(address.Query).Groups[1].Value}"
        : url;

    /// <summary>For the trace: never the query, which can hold a song, a token or an address.</summary>
    private static string Place(Uri? address) =>
        address is null ? "-" : address.Host == Host ? address.AbsolutePath : address.Host + address.AbsolutePath;

    private static string Plain(string? text) =>
        text is null ? "-" : $"\"{ForTrace(text[..Math.Min(text.Length, 120)])}\"";

    /// <summary>A text of the service on one line, without anything that looks like an address of a page or of a person.</summary>
    internal static string ForTrace(string text) => Addresses().Replace(text.ReplaceLineEndings(" "), "…");

    [GeneratedRegex("^[A-Za-z0-9_-]{1,64}$")]
    private static partial Regex VideoId();

    [GeneratedRegex("[?&]v=([^&]*)")]
    private static partial Regex SongInQuery();

    [GeneratedRegex("""https?:[^\s"]+|[^\s"]+@[^\s"]+""")]
    private static partial Regex Addresses();
}
