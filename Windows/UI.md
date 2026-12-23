# The screens (`BoomBoom.UI`), and how three workers write them side by side

The Mac app is the model for what is on a page, its order, its words and its behaviour: `Packages/BoomFeatures/Sources`
(`FeatureBrowse`, `FeaturePlayer`, `BoomDesign`). Windows is the model for how it looks and answers: Fluent controls,
Mica, system menus, tooltips, focus rings, keyboard everywhere. Nothing hand-made where WinUI has a control.

## Ground rules

- No XAML files. Styles and templates that need `{ThemeResource}` are strings loaded once by `XamlReader` in
  `Design/Styles.cs`; everything else is C#. No reflection-based bindings: a view subscribes to an `Observable<T>` in
  `Loaded` and lets go in `Unloaded` (`Follow` below does both), and sets properties.
- Light, dark, high contrast and a change between them while running: only theme resources, never a fixed colour,
  except over a cover's backdrop (always dark, `RequestedTheme = Dark`). Yellow (#FFD60A) is the accent for fills with
  black on it; as text or a thin glyph on a light ground it fails contrast, so there the darker `BoomAccentText` is used.
- Lists are virtualised (`ItemsRepeater` or `ListView`) and must hold 10,000 songs. A row is one recycled control that is
  given another song; it makes no elements while scrolling.
- Covers only through `Cover` (decodes at the drawn size times the scale, off the UI thread, keeps a small memory cache).
- Movements run on the compositor (implicit animations, `Translation`, `Opacity`), never by animating widths. They respect
  the system's "animation effects" switch.
- What ticks (position, meters, spectrum) is read only by the small view that shows it, and stops when that view is out
  of sight or the window is minimised or hidden.
- Every control a script needs has an `AutomationProperties.AutomationId`; every icon button has a name and a tooltip.
- A page never shows nothing: loading (a quiet ring after 300 ms), empty (a sentence), failed (a sentence and Retry).
- Every page works from a 900x600 window, down to 640 wide, at 100 to 200 percent. No text is cut without an ellipsis and a tooltip.
- All words are British English and come from the Mac's screens where there is one.

## Shared pieces (namespace `BoomBoom.UI.Design`; owner: the browse worker, written first)

```csharp
sealed class UiContext {                       // one per window, given to every page's constructor
    AppServices Services; INavigator Navigator; DownloadStore Downloads => Services.Downloads; UpdateStore Updates;
    ISystemShell Shell;                        // what only the exe can do: OpenUrl, ShowSignIn(profile?), Quit, OpenDataFolder, ClearLog …
}
interface INavigator {
    void Open(Route route); void Back(); bool CanGoBack; void Reload();
    void OpenEndpoint(BrowseEndpoint endpoint); void OpenItem(MusicItem item);   // plays a song, opens the rest
    void OpenNowPlaying(); void CloseNowPlaying(); void ShowPanel(SidePanel? panel); void OpenEqualizer(); void SignIn();
    void SaveToPlaylist(IReadOnlyList<Song> songs); void Notify(string message);  // a short InfoBar/teaching tip
}
abstract record Route { Home; Explore; Charts; Moods; Search(string? Query); Library(LibrarySection); Downloads; DownloadedCollection(string Id);
    TopSongs; History; Album(string Id, AlbumItem? Known); Artist(string Id, ArtistItem? Known); Playlist(string Id, PlaylistItem? Known);
    Browse(BrowseEndpoint, string? Title); Equalizer; Settings; }                 // nested sealed records, value equality
enum SidePanel { UpNext, Lyrics, Related }

abstract class BoomPage : UserControl { BoomPage(UiContext context); virtual void Shown(); virtual void Hidden(); virtual void Reload(); }
static class Pages { BoomPage Make(Route route, UiContext context); }            // one line for each route; each worker fills in its own

static class FollowExtensions { void Follow<T>(this FrameworkElement view, Observable<T> value, Action<T> show); } // now, on change, while loaded
sealed class Cover : Control-like { void Show(Artwork artwork, double side, double radius, bool isRound = false); }
sealed class SongRow { void Show(Song song, SongRowOptions options); }           // cover or number, title, marks, artist, album, length, "…", playing bars
sealed class ItemCard { void Show(MusicItem item); }                             // 160 px cover, two lines, play button on hover
sealed class ShelfView { void Show(Shelf shelf); }                               // all layouts of Shelf
static class ItemMenus { MenuFlyout For(MusicItem item, UiContext context, IReadOnlyList<Song>? selection = null); }  // Play, Play next, Add to queue, Radio, Like, Save, Download, Go to …
static class Ui { TextBlock Title/Header/Body/Secondary/Caption(string text); Button Pill(string text, string glyph, Action); Button Icon(string glyph, string name, Action); }
static class Glyphs { const string Play, Pause, Next, … }                        // Segoe Fluent Icons, Segoe MDL2 Assets on Windows 10
sealed class PageState : ContentControl { void Loading(); void Failed(string message, Action retry); void Empty(string message, string glyph); void Show(UIElement content); }
```

## Who writes what

| Slice | Files |
|---|---|
| Browse | `Design/`, `Shell/` (the window's frame: title bar, NavigationView with search and the listener's playlists, one stack of pages, the slots for bar, panel and Now Playing), `Home/`, `Explore/`, `Search/`, `Browse/`, `Preview/` (the made-up mode) |
| Library | `Library/`, `Collections/` (album, artist, playlist, the song table, the playlist editor), `Downloads/`, `Settings/`, `Dialogs/` (sign-in state, save to playlist, new playlist, update) |
| Player | `Player/` (the floating bar, side panel, Now Playing, menus), `Sound/` (the equaliser page) |

The slots: the shell makes `new PlayerBar(context)`, `new SidePanelView(context)`, `new NowPlayingView(context)`; `Player/` provides them.
