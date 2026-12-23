using BoomBoom.Logic;
using Microsoft.UI.Dispatching;
using Windows.Networking.Connectivity;

namespace BoomBoom;

/// <summary>
/// Whether there is a connection, and whether it is one that costs (a phone's hotspot, mobile data, a limit Windows was
/// told of). Then only the next song is fetched ahead and downloads wait, unless the listener allowed them.
/// </summary>
internal sealed class NetworkWatch : INetworkWatch, IDisposable
{
    private sealed record Connection(NetworkConnectivityLevel Level, bool IsMetered);

    private readonly DispatcherQueue ui = DispatcherQueue.GetForCurrentThread();
    private Connection now = Read();

    public NetworkWatch() => NetworkInformation.NetworkStatusChanged += StatusChanged;

    /// <summary>
    /// True as soon as there is a network that could lead out: Windows' own test of the way to the internet is wrong behind
    /// some firewalls, and a load that fails says so by itself.
    /// </summary>
    public bool IsOnline => now.Level != NetworkConnectivityLevel.None;
    public bool IsMetered => now.IsMetered;

    /// <summary>Also when a network that led nowhere now does: something that failed may be tried again.</summary>
    public event Action? Changed;

    public void Dispose() => NetworkInformation.NetworkStatusChanged -= StatusChanged;

    private void StatusChanged(object sender)
    {
        // On a thread of Windows' own, where asking may take a moment.
        var next = Read();
        ui.TryEnqueue(() =>
        {
            if (next == now) return;
            now = next;
            UI.Trace.Write($"network {next.Level}{(next.IsMetered ? ", metered" : "")}");
            Changed?.Invoke();
        });
    }

    private static Connection Read()
    {
        try
        {
            if (NetworkInformation.GetInternetConnectionProfile() is not { } profile)
                return new Connection(NetworkConnectivityLevel.None, false);
            var cost = profile.GetConnectionCost();
            var isMetered = cost.NetworkCostType is NetworkCostType.Fixed or NetworkCostType.Variable
                || cost.Roaming || cost.OverDataLimit || cost.BackgroundDataUsageRestricted;
            return new Connection(profile.GetNetworkConnectivityLevel(), isMetered);
        }
        catch (Exception)
        {
            // Windows' network service did not answer: not a reason to keep the music from trying.
            return new Connection(NetworkConnectivityLevel.InternetAccess, false);
        }
    }
}
