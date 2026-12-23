using BoomBoom.Core;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

public class SessionStoreTests
{
    /// <summary>A stand-in for the hidden browser's profiles, with the same rules: the default profile always exists, an
    /// empty profile is reused before a new one is made, a profile signed out goes (the default one is only emptied), and
    /// the active one is replaced by the first other signed-in one.</summary>
    private sealed class FakeBackend : ISessionBackend
    {
        private readonly HashSet<string> signedIn = [];
        private int counter;

        public List<string> Ids { get; } = ["default"];
        public string Active { get; private set; } = "default";

        /// <summary>What signing in to a profile would do: the listener completes it, or gives up.</summary>
        public bool NextSignInSucceeds { get; set; } = true;

        public BackendState State => new BackendState.Ready();
        public event Action? Changed;
        public int ProfileLimit => 3;
        public bool IsSignedIn => signedIn.Contains(Active);
        public IReadOnlyList<SessionProfile> Profiles =>
            [.. Ids.Select(it => new SessionProfile(it, signedIn.Contains(it), it == Active))];

        public void SwitchProfile(string id)
        {
            if (!Ids.Contains(id) || id == Active) return;
            Active = id;
            Changed?.Invoke();
        }

        public string? AddProfile()
        {
            if (Ids.FirstOrDefault(it => !signedIn.Contains(it)) is { } empty) return empty;
            if (Ids.Count >= ProfileLimit) return null;
            var id = $"p{++counter}";
            Ids.Add(id);
            Changed?.Invoke();
            return id;
        }

        public Task RemoveProfileAsync(string id)
        {
            if (!Ids.Contains(id)) return Task.CompletedTask;
            signedIn.Remove(id);
            if (id == Active) Active = Ids.FirstOrDefault(it => it != id && signedIn.Contains(it)) ?? "default";
            if (id != "default") Ids.Remove(id);
            Changed?.Invoke();
            return Task.CompletedTask;
        }

        public Task DidFinishSignInAsync(string profile)
        {
            if (!Ids.Contains(profile)) return Task.CompletedTask;
            if (NextSignInSucceeds)
            {
                signedIn.Add(profile);
                Active = profile;
            }
            else if (profile != "default" && profile != Active)
            {
                Ids.Remove(profile);
            }
            Changed?.Invoke();
            return Task.CompletedTask;
        }

        public Task SignOutAsync() => RemoveProfileAsync(Active);
        public void Reload() { }

        /// <summary>Signs a new account in the way the screens do it, and waits for the store to have it.</summary>
        public async Task<string> Add(SessionStore store)
        {
            var id = store.BeginAddingAccount();
            Assert.NotNull(id);
            await DidFinishSignInAsync(id);
            return id;
        }
    }

    /// <summary>Answers as whichever profile is active, the way the data client borrows the page's cookies.</summary>
    private sealed class AccountApi : FakeMusicApi
    {
        public FakeBackend? Backend { get; set; }

        public override Task<Account?> AccountAsync(CancellationToken cancel = default) => Task.FromResult(
            Backend is { IsSignedIn: true } ? new Account($"Listener {Backend.Active}", $"@{Backend.Active}") : null);
    }

    /// <summary>The first question is answered last.</summary>
    private sealed class SlowFirstApi(TimeProvider time) : FakeMusicApi
    {
        private readonly Queue<(string Name, int Wait)> answers = new([("Late", 3000), ("Current", 1000)]);

        public override async Task<Account?> AccountAsync(CancellationToken cancel = default)
        {
            var (name, wait) = answers.Dequeue();
            await Task.Delay(TimeSpan.FromMilliseconds(wait), time, cancel);
            return new Account(name);
        }
    }

    private readonly TestLoop loop = new();
    private readonly InMemoryKeyValueStore storage = new();
    private readonly FakeBackend backend = new();
    private readonly AccountApi api;

    public SessionStoreTests() => api = new AccountApi { Backend = backend };

    private SessionStore MakeStore() => new(api, backend, storage);

    /// <summary>Waits for the account fetches the store starts by itself.</summary>
    private void Settle() => loop.Advance(30);

    private static string[] Ids(SessionStore store) => [.. store.Accounts.Select(it => it.Id)];

    [Fact]
    public void SigningInTheFirstAccountUsesTheDefaultProfile() => loop.Run(async () =>
    {
        var store = MakeStore();
        Assert.True(!store.IsSignedIn && store.Accounts.Count == 0 && !store.CanAddAccount);
        Assert.Equal("default", await backend.Add(store));
        Settle();
        Assert.True(store.IsSignedIn);
        Assert.Equal(["default"], Ids(store));
        Assert.Equal("Listener default", store.Account?.Name);
        Assert.True(store.CanAddAccount);
    });

    [Fact]
    public void AccountsCanBeAddedUpToTheLimitAndNoFurther() => loop.Run(async () =>
    {
        var store = MakeStore();
        await backend.Add(store);
        var second = await backend.Add(store);
        var third = await backend.Add(store);
        Settle();
        Assert.Equal(3, store.Accounts.Count);
        Assert.Equal(third, store.Accounts.FirstOrDefault(it => it.IsActive)?.Id);
        Assert.NotEqual(second, third);
        Assert.False(store.CanAddAccount);
        Assert.Null(store.BeginAddingAccount());
        Assert.Equal(3, backend.Ids.Count);
    });

    [Fact]
    public void SwitchingChangesTheActiveAccountAndRaisesTheRevision() => loop.Run(async () =>
    {
        var store = MakeStore();
        await backend.Add(store);
        var second = await backend.Add(store);
        Settle();
        Assert.Equal($"Listener {second}", store.Account?.Name);
        var before = store.Revision;
        await store.SwitchAccountAsync("default");
        Assert.True(store.Revision > before);
        Assert.Equal("Listener default", store.Account?.Name);
        Assert.Equal("default", store.Accounts.FirstOrDefault(it => it.IsActive)?.Id);
        // The account not active is still shown by name.
        Assert.Equal($"Listener {second}", store.Accounts.First(it => it.Id == second).Account?.Name);

        var again = store.Revision;
        await store.SwitchAccountAsync("default");
        Assert.Equal(again, store.Revision);
    });

    [Fact]
    public void SigningOutTheActiveAccountMovesToAnotherOne() => loop.Run(async () =>
    {
        var store = MakeStore();
        await backend.Add(store);
        var second = await backend.Add(store);
        Settle();
        var before = store.Revision;
        await store.SignOutAsync(second);
        Settle();
        Assert.True(store.Revision > before);
        Assert.True(store.IsSignedIn);
        Assert.Equal(["default"], Ids(store));
        Assert.True(store.Accounts[0].IsActive);
        Assert.DoesNotContain(second, backend.Ids);
    });

    [Fact]
    public void SigningOutAnotherAccountLeavesTheActiveOne() => loop.Run(async () =>
    {
        var store = MakeStore();
        await backend.Add(store);
        var second = await backend.Add(store);
        Settle();
        var before = store.Revision;
        await store.SignOutAsync("default");
        Settle();
        Assert.Equal(before, store.Revision);
        Assert.Equal([second], Ids(store));
        Assert.Equal($"Listener {second}", store.Account?.Name);
        // The emptied default profile is used again for the next account rather than a new one.
        Assert.True(store.CanAddAccount);
        Assert.Equal("default", store.BeginAddingAccount());
    });

    [Fact]
    public void SigningOutTheLastAccountLooksSignedOut() => loop.Run(async () =>
    {
        var store = MakeStore();
        await backend.Add(store);
        Settle();
        await store.SignOutAsync();
        Assert.True(!store.IsSignedIn && store.Accounts.Count == 0 && store.Account is null);
        // The name and the picture are not kept either.
        Assert.Equal("{}", storage.GetString("session.accounts"));
    });

    [Fact]
    public void GivingUpAnAddLeavesNoEmptyAccount() => loop.Run(async () =>
    {
        var store = MakeStore();
        await backend.Add(store);
        Settle();
        var revision = store.Revision;
        var id = store.BeginAddingAccount();
        Assert.NotNull(id);
        Assert.NotEqual("default", id);
        backend.NextSignInSucceeds = false;
        store.CancelAddingAccount(id);
        Settle();
        Assert.DoesNotContain(id, backend.Ids);
        Assert.Equal(["default"], Ids(store));
        Assert.Equal(revision, store.Revision);
        Assert.True(store.CanAddAccount);
    });

    [Fact]
    public void GivingUpTheFirstSignInLeavesTheSignedOutLook() => loop.Run(() =>
    {
        var store = MakeStore();
        var id = store.BeginAddingAccount();
        Assert.NotNull(id);
        backend.NextSignInSucceeds = false;
        store.CancelAddingAccount(id);
        Settle();
        Assert.True(!store.IsSignedIn && store.Accounts.Count == 0);
        Assert.Equal(["default"], backend.Ids);
    });

    [Fact]
    public void RememberedAccountsSurviveARestart() => loop.Run(async () =>
    {
        var store = MakeStore();
        await backend.Add(store);
        var second = await backend.Add(store);
        Settle();
        await store.SwitchAccountAsync("default");
        Settle();

        // The app starts again: the account not active is shown from what was remembered, before any fetch.
        api.Backend = null;
        var later = MakeStore();
        Assert.Equal(["default", second], Ids(later));
        Assert.Equal($"Listener {second}", later.Accounts.First(it => it.Id == second).Account?.Name);
        Assert.Equal("Listener default", later.Account?.Name);
    });

    [Fact]
    public void AnAnswerForTheAccountThatWasActiveBeforeASwitchIsDropped() => loop.Run(async () =>
    {
        var store = new SessionStore(new SlowFirstApi(loop), backend, storage);
        await backend.Add(store);
        loop.RunPending();         // the first fetch is under way
        await backend.Add(store);  // a second account takes over before it comes back
        loop.Advance(1500);
        Assert.Equal("Current", store.Account?.Name);
        loop.Advance(2500);
        Assert.Equal("Current", store.Account?.Name);
    });

    [Fact]
    public void APreviewHasItsAccountsWithoutABrowser() => loop.Run(() =>
    {
        var preview = SessionStore.Preview(new FakeMusicApi(), new Account("Me"), [new Account("Other")]);
        Assert.True(preview.IsSignedIn);
        Assert.Equal(["preview-0", "preview-1"], Ids(preview));
        Assert.Equal([true, false], preview.Accounts.Select(it => it.IsActive));
        Assert.Equal(3, preview.AccountLimit);
        Assert.True(preview.CanAddAccount);
        var signedOut = SessionStore.Preview(new FakeMusicApi(), null);
        Assert.True(!signedOut.IsSignedIn && signedOut.Accounts.Count == 0 && !signedOut.CanAddAccount);
    });

    /// <summary>Remembered names nobody can read are only names: they are fetched again.</summary>
    [Fact]
    public void DamagedRememberedAccountsAreSurvived() => loop.Run(async () =>
    {
        storage.Set("session.accounts", "{\"default\":");
        var store = MakeStore();
        await backend.Add(store);
        Settle();
        Assert.Equal("Listener default", store.Account?.Name);
    });
}
