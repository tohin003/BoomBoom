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

## Shared pieces (namespace `BoomBoom.UI.Design`, in `Design/`; owner: the browse worker)

The parts without a screen are in `BoomLogic/Pages` (namespace `BoomBoom.Logic.Pages`), where the tests reach them:
`Route`, `SidePanel`, `INavigator`, `PageHistory`, `ItemActions`, `SongChanges`, `DownloadMarks`, `DownloadCollector`, `ShelfSizes`,
`ItemTexts`, the pages' models (`HomeModel`, `TopPicks`, `LoadState`, `Paged`, `RequestSlot`) and the preview. A new page's model goes there too.
`GlobalUsings.cs` brings all of these namespaces into every file.

```csharp
sealed class UiContext {                       // one per window, given to every page's constructor
    AppServices Services; INavigator Navigator; ISystemShell Shell; DownloadStore Downloads; UpdateStore? Updates;
    ItemActions Actions;                       // Tap, Play, PlayList, StartRadio, Enqueue, SaveToPlaylist; failures become notes
    SongChanges Changes;                       // likes and library, shown at once and put back when refused
    DownloadMarks Marks; DownloadCollector Collector;   // where a download stands; whole albums and playlists
    Observable<bool> IsVisible;                // false while hidden or minimised: whatever ticks follows it
}
interface ISystemShell { void OpenUrl(string address); void ShowSignIn(); void OpenDataFolder(); void Quit(); }   // the exe adds what a page needs
interface INavigator {
    void Open(Route route); void Back(); bool CanGoBack; void Reload();
    void OpenEndpoint(BrowseEndpoint endpoint, string? title = null); void OpenItem(MusicItem item);   // plays a song, opens the rest
    void OpenNowPlaying(); void CloseNowPlaying(); void ShowPanel(SidePanel? panel); void OpenEqualizer(); void SignIn();
    void SaveToPlaylist(IReadOnlyList<Song> songs); void Notify(string message);  // a short InfoBar above the player's bar
}
abstract record Route { Home; Explore; Charts; Moods; Search(string? Query); Library(LibrarySection Section); Downloads; DownloadedCollection(string Id);
    TopSongs; History; Album(string Id, AlbumItem? Known); Artist(string Id, ArtistItem? Known); Playlist(string Id, PlaylistItem? Known);
    Browse(BrowseEndpoint Endpoint, string? Title); Equalizer; Settings; }        // `Name` is the page's id, `Key` says which page it is

abstract class BoomPage : UserControl {        // AutomationId "Page.<route.Name>"; only through its own peer does UI Automation see it
    BoomPage(UiContext context, Route route); virtual void Shown(); virtual void Hidden(); virtual void Reload();
    const double BottomRoom;                   // free space at a page's end, for the floating bar
}
static class Pages { BoomPage Make(Route route, UiContext context); string Title(Route route); }   // put your page in place of `PageToCome`

void Follow<T>(this FrameworkElement view, Observable<T> value, Action<T> show);  // now, on change, while loaded
sealed class Cover { void Show(Artwork artwork, double side, double radius, bool isRound = false, double? width = null); }
sealed class ItemRow { void Show(MusicItem item, RowOptions options); void Show(Song song, RowOptions options); }   // every list's row
record RowOptions(RowLeading Leading /* Cover, Rank, Number */, int Number, PlayContext? Context, bool ShowsKind, bool ShowsAlbum);
sealed class ItemCard { void Show(MusicItem item, double cover = 160, bool showsKind = true, PlayContext? plays = null); static double HeightFor(double cover); }
sealed class ShelfView { void Show(Shelf shelf, ShelfOptions? options = null); }  // all layouts of Shelf, as wide as the page, with its margins
sealed class CardGrid(UiContext context, IReadOnlyList<MusicItem> items, PlayContext? plays);
sealed class Carousel(sizes, height, make, fill) { StackPanel Arrows; void Show(IEnumerable<object> items); }       // whole cards side by side
sealed class Recycler(Func<FrameworkElement> make, Action<FrameworkElement, object> fill) : IElementFactory;        // for an ItemsRepeater; one each
sealed class ChipBar(Action<int> choose) { void Show(IReadOnlyList<string> titles, int? selected); }
sealed class PlayingBars, CoverVeil, PlayableCover, ItemMarks, ExplicitBadge;
static class ItemMenus { MenuFlyout For(MusicItem item, UiContext context, IReadOnlyList<Song>? selection = null); void OpensMenu(this view, Func<MenuFlyout?> make); }
static class Ui { TextBlock Title/Header/Body/Secondary/Caption(string text); TextBlock Trimmed(this TextBlock, int lines = 1);   // "…" and a tooltip
    Button Pill(string text, string glyph, Action, bool isAccent = false); Button Icon(string glyph, string name, Action); Button PlayButton(string name, Action); }
static class Glyphs { const string Play, Pause, Next, … }                        // Segoe Fluent Icons, Segoe MDL2 Assets on Windows 10
sealed class PageState(string name) : ContentControl { void Loading(); void Failed(string message, Action retry); void Empty(string message, string glyph); void Show(UIElement content); }
void PassesWheelOn(this FrameworkElement content);  // inside a list that scrolls to the side: the wheel moves the page
```

- A list that lies in a scrolling page gets its height said (`Height = rows * Ui.RowHeight`): an `ItemsRepeater` out of sight has made no
  row yet and would be flat, and the page would jump.
- Black on yellow: `Design/Styles.cs` names each key that WinUI draws on the accent, and is merged last into the app's resources. The same
  keys in `App.xaml`'s own theme dictionaries lose to WinUI's, which are asked first. Yellow as text is `BoomAccentText`.

## The window (`Shell/`)

- `ShellWindow`: title bar, keys, theme, whether it is seen. `ShellView`: the stack of pages, notes, the places of `PlayerBar`,
  `SidePanelView` and `NowPlayingView`. `Sidebar`: search field, sections, playlists, account.
- A section keeps its page while the window lives. Another page is made anew each time it is opened; the last eight are kept for Back.
- The search field opens `Route.Search(words)` on Enter. Suggestions while typing come with the search page.
- Keys: Ctrl+F search, Alt+Left and the mouse's back button, Ctrl+R or F5 reload, Ctrl+1 to 9 (`Route.Numbered`), F11, Escape.
- `--page` takes a page's name, for some with an id: `home`, `albums`, `album:MPREb_velour`, `search:low orbit` (`Route.Parse`).
- With `--preview`: `--fail` (nothing loads) and `--slow` (nothing ever arrives). `playlist:PLbb_tenthousand` has 10,000 songs.

## Who writes what

| Slice | Files |
|---|---|
| Browse | `Design/`, `Shell/` (the window's frame: title bar, NavigationView with search and the listener's playlists, one stack of pages, the slots for bar, panel and Now Playing), `Home/`, `Explore/`, `Search/`, `Browse/`, `BoomLogic/Pages/Preview/` (the made-up mode) |
| Library | `Library/`, `Collections/` (album, artist, playlist, the song table, the playlist editor), `Downloads/`, `Settings/`, `Dialogs/` (sign-in state, save to playlist, new playlist, update) |
| Player | `Player/` (the floating bar, side panel, Now Playing, menus), `Sound/` (the equaliser page) |

The slots: the shell makes `new PlayerBar(context)`, `new SidePanelView(context)` (it is told `Show(SidePanel)`) and, each time it opens,
`new NowPlayingView(context)`; `Player/` provides them. Until then small stand-ins are there.
