using System.Text.Json;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>A signed-in account as the account switcher shows it.</summary>
/// <param name="Id">The profile the account lives in. Not the account's own id, which the app never sees.</param>
/// <param name="Account">Name, handle and picture: fetched for the active account, remembered from earlier for the others.</param>
public sealed record SessionAccount(string Id, Account? Account, bool IsActive);

/// <summary>What the sign-in screens read. It changes with an account, never with the clock.</summary>
public sealed record SessionState
{
    /// <summary>Whether the active account is signed in.</summary>
    public bool IsSignedIn { get; init; }

    /// <summary>The active account's name and picture, once fetched.</summary>
    public Account? Account { get; init; }

    public BackendState BackendState { get; init; } = new BackendState.Ready();

    /// <summary>Goes up each time the active account changes (a sign-in, a sign-out or a switch); screens that show
    /// personal data reload when it does.</summary>
    public int Revision { get; init; }

    /// <summary>Every signed-in account, in the order they were added.</summary>
    public IReadOnlyList<SessionAccount> Accounts { get; init => field = ValueList.Of(value); } = ValueList<SessionAccount>.Empty;

    /// <summary>Whether another account can be added.</summary>
    public bool CanAddAccount { get; init; }

    /// <summary>How many accounts the app keeps at most.</summary>
    public int AccountLimit { get; init; } = 1;
}

/// <summary>The listener's accounts in the app: up to three, one of them active. The store lives on the thread that made
/// it; the backend calls it back on that thread.</summary>
public sealed class SessionStore
{
    private const string RememberedKey = "session.accounts";

    private readonly IMusicApi api;
    private readonly ISessionBackend? backend;
    private readonly IKeyValueStore storage;

    /// <summary>The profile that was active at the last look: a change of it is a change of account.</summary>
    private string? activeProfileId;

    /// <summary>Each signed-in profile's account as last fetched, so the switcher can show the ones not active.</summary>
    private Dictionary<string, Account> remembered;

    public SessionStore(IMusicApi api, ISessionBackend? backend, IKeyValueStore storage)
    {
        this.api = api;
        this.backend = backend;
        this.storage = storage;
        activeProfileId = ActiveProfile();
        remembered = PlayerJson.Read(storage.GetString(RememberedKey), PlayerJson.Default.DictionaryStringAccount) ?? [];
        var signedIn = backend?.IsSignedIn ?? false;
        State = new(new SessionState
        {
            IsSignedIn = signedIn,
            BackendState = backend?.State ?? new BackendState.Ready(),
            Account = signedIn ? RememberedAccount(activeProfileId) : null,
        });
        if (backend is null) return;
        backend.Changed += BackendDidChange;
        RebuildAccounts();
        if (signedIn) RefreshSoon();
    }

    public Observable<SessionState> State { get; }

    public bool IsSignedIn => State.Value.IsSignedIn;
    public Account? Account => State.Value.Account;
    public BackendState BackendState => State.Value.BackendState;
    public int Revision => State.Value.Revision;
    public IReadOnlyList<SessionAccount> Accounts => State.Value.Accounts;
    public bool CanAddAccount => State.Value.CanAddAccount;
    public int AccountLimit => State.Value.AccountLimit;

    public async Task RefreshAccountAsync(CancellationToken cancel = default)
    {
        var profile = activeProfileId;
        if (!IsSignedIn || profile is null)
        {
            State.Value = State.Value with { Account = null };
            return;
        }
        var asked = Revision;
        Account? fetched;
        try
        {
            fetched = await api.AccountAsync(cancel);
        }
        catch (Exception)
        {
            return;
        }
        // The answer belongs to whichever account was active when it was asked for.
        if (fetched is null || asked != Revision || profile != activeProfileId) return;
        State.Value = State.Value with { Account = fetched };
        Remember(fetched, profile);
        RebuildAccounts();
    }

    /// <summary>Signs the active account out.</summary>
    public async Task SignOutAsync()
    {
        if (backend is null) return;
        await backend.SignOutAsync();
        BackendDidChange();
    }

    /// <summary>Signs one account out, the active one or another.</summary>
    public async Task SignOutAsync(string accountId)
    {
        if (backend is null) return;
        await backend.RemoveProfileAsync(accountId);
        BackendDidChange();
    }

    /// <summary>Makes another signed-in account the active one. Returns once its name and picture are in.</summary>
    public async Task SwitchAccountAsync(string id)
    {
        if (backend is null || id == activeProfileId || Accounts.All(it => it.Id != id)) return;
        backend.SwitchProfile(id);
        BackendDidChange();
        await RefreshAccountAsync();
    }

    /// <summary>A profile for the sign-in window to sign another account in to. Null when no more can be added.</summary>
    public string? BeginAddingAccount()
    {
        if (!CanAddAccount && IsSignedIn) return null;
        var id = backend?.AddProfile();
        BackendDidChange();
        return id;
    }

    /// <summary>The sign-in window for that profile is done: the new account becomes the active one.</summary>
    public async void FinishAddingAccount(string id)
    {
        await Task.Yield();
        if (backend is null) return;
        try
        {
            await backend.DidFinishSignInAsync(id);
        }
        catch (Exception)
        {
            // Whatever became of the sign-in, the backend's profiles say it below.
        }
        BackendDidChange();
    }

    /// <summary>The listener closed the sign-in window without signing in: an empty new profile is dropped. The browser
    /// looks at the profile itself: a sign-in that went through after all is kept.</summary>
    public void CancelAddingAccount(string id) => FinishAddingAccount(id);

    /// <summary>Loads the hidden page again after a failure.</summary>
    public void RetryBackend() => backend?.Reload();

    /// <summary>For previews: a fixed state without a browser behind it.</summary>
    public static SessionStore Preview(IMusicApi api, Account? previewAccount, IReadOnlyList<Account>? otherAccounts = null)
    {
        var store = new SessionStore(api, null, new InMemoryKeyValueStore());
        IReadOnlyList<SessionAccount> accounts = previewAccount is null
            ? []
            : [.. (otherAccounts ?? []).Prepend(previewAccount).Select((it, index) => new SessionAccount($"preview-{index}", it, index == 0))];
        store.State.Value = new SessionState
        {
            IsSignedIn = previewAccount is not null,
            Account = previewAccount,
            AccountLimit = 3,
            Accounts = accounts,
            CanAddAccount = accounts.Count is > 0 and < 3,
        };
        return store;
    }

    private string? ActiveProfile() => backend?.Profiles.FirstOrDefault(it => it.IsActive)?.Id;

    private Account? RememberedAccount(string? profile) => profile is null ? null : remembered.GetValueOrDefault(profile);

    private async void RefreshSoon()
    {
        await Task.Yield();
        await RefreshAccountAsync();
    }

    /// <summary>The one place the store follows the backend.</summary>
    private void BackendDidChange()
    {
        if (backend is null) return;
        var active = ActiveProfile();
        var signedIn = backend.IsSignedIn;
        var accountChanged = active != activeProfileId || signedIn != IsSignedIn;
        activeProfileId = active;
        var next = State.Value with { BackendState = backend.State, IsSignedIn = signedIn };
        State.Value = accountChanged
            ? next with { Revision = next.Revision + 1, Account = signedIn ? RememberedAccount(active) : null }
            : next;
        if (accountChanged && signedIn) RefreshSoon();
        RebuildAccounts();
    }

    private void RebuildAccounts()
    {
        if (backend is null) return;
        var signedIn = backend.Profiles.Where(it => it.IsSignedIn).ToList();
        // Accounts no longer signed in are forgotten, names and pictures with them.
        var gone = remembered.Keys.Where(id => signedIn.All(it => it.Id != id)).ToList();
        if (gone.Count > 0)
        {
            foreach (var id in gone) remembered.Remove(id);
            SaveRemembered();
        }
        State.Value = State.Value with
        {
            Accounts = [.. signedIn.Select(it => new SessionAccount(
                it.Id, (it.IsActive ? Account : null) ?? RememberedAccount(it.Id), it.IsActive))],
            AccountLimit = backend.ProfileLimit,
            CanAddAccount = IsSignedIn && signedIn.Count < backend.ProfileLimit,
        };
    }

    private void Remember(Account account, string profile)
    {
        if (account.Equals(RememberedAccount(profile))) return;
        remembered[profile] = account;
        SaveRemembered();
    }

    private void SaveRemembered() =>
        storage.Set(RememberedKey, JsonSerializer.Serialize(remembered, PlayerJson.Default.DictionaryStringAccount));
}
