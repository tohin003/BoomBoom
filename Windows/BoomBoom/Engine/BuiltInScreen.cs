using Windows.Devices.Display;
using Windows.Devices.Enumeration;

namespace BoomBoom.Engine;

/// <summary>The screen built into the computer. Its size says how far apart the loudspeakers beside it stand.</summary>
internal static class BuiltInScreen
{
    /// <summary>In millimetres, as the screen itself states it. Null when there is none, its lid is closed or it does not say.</summary>
    public static async Task<double?> WidthAsync()
    {
        try
        {
            foreach (var found in await DeviceInformation.FindAllAsync(DisplayMonitor.GetDeviceSelector()))
            {
                var screen = await DisplayMonitor.FromInterfaceIdAsync(found.Id);
                if (screen?.ConnectionKind != DisplayMonitorConnectionKind.Internal || screen.PhysicalSizeInInches is not { } size) continue;
                // A tablet's screen may be upright.
                return Math.Max(size.Width, size.Height) * 25.4;
            }
        }
        catch (Exception)
        {
            // Not worth a word: the angle of an ordinary laptop is used.
        }
        return null;
    }
}
