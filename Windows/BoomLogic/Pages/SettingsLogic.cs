using System.Globalization;

namespace BoomBoom.Logic.Pages;

/// <summary>The window's colours, as the listener chose them.</summary>
public enum ThemeChoice { System, Light, Dark }

/// <summary>What the window's close button does.</summary>
public enum CloseChoice { KeepPlaying, Quit }

/// <summary>What only the settings keep, and their words.</summary>
public static class SettingsLogic
{
    private const string ThemeKey = "window.theme";
    private const string CloseKey = "window.close";

    public static ThemeChoice Theme(IKeyValueStore storage) => storage.GetString(ThemeKey) switch
    {
        "light" => ThemeChoice.Light,
        "dark" => ThemeChoice.Dark,
        _ => ThemeChoice.System,
    };

    public static void Keep(IKeyValueStore storage, ThemeChoice theme)
    {
        if (theme == ThemeChoice.System) storage.Remove(ThemeKey);
        else storage.Set(ThemeKey, theme == ThemeChoice.Light ? "light" : "dark");
    }

    public static CloseChoice Close(IKeyValueStore storage) => storage.GetString(CloseKey) == "quit" ? CloseChoice.Quit : CloseChoice.KeepPlaying;

    public static void Keep(IKeyValueStore storage, CloseChoice close)
    {
        if (close == CloseChoice.Quit) storage.Set(CloseKey, "quit");
        else storage.Remove(CloseKey);
    }

    /// <summary>What is said under "Updates"; nothing while nobody has asked.</summary>
    public static string? UpdateLine(UpdateState state) => state switch
    {
        UpdateState.Checking => "Checking…",
        UpdateState.Available it => $"BoomBoom {it.Release.Version} is here.",
        UpdateState.UpToDate => "You have the newest version.",
        UpdateState.Failed => "Could not check. Try again later.",
        _ => null,
    };

    /// <summary>"23 December 2026"; a date written another way is shown as it is.</summary>
    public static string ReleaseDate(string date) =>
        DateOnly.TryParseExact(date, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day)
            ? day.ToString("d MMMM yyyy", CultureInfo.GetCultureInfo("en-GB"))
            : date;
}
