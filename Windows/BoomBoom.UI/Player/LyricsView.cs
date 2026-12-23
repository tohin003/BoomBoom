using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Input;
using Windows.Foundation;

namespace BoomBoom.UI;

/// The lyrics: plain ones as large text, timed ones following the song. A click on a line goes there; scrolling by hand
/// stops the following for a few seconds.
internal sealed partial class LyricsView : UserControl
{
    private readonly UiContext context;
    private readonly bool isLarge;
    private readonly PlayerExtras extras;
    private readonly PageState state = new("lyrics");
    private readonly List<Button> buttons = [];
    private ScrollViewer? scroller;
    private StackPanel? column;
    private Lyrics? made;
    private string? song;
    private int? active;
    private LyricsFollow follow = new LyricsFollow.Following();

    public LyricsView(UiContext context, bool isLarge)
    {
        (this.context, this.isLarge) = (context, isLarge);
        extras = PlayerExtras.For(context.Services.Player);
        IsTabStop = false;
        Content = state;
        this.Follow(extras.Lyrics, _ => Show());
        this.Follow(context.Services.Player.State, player =>
        {
            if (player.Current?.VideoId == song) return;
            song = player.Current?.VideoId;
            _ = extras.LoadLyricsAsync();
            Show();
        });
        _ = new ClockWatch(this, context, clock => Light(clock, isReturn: false), clock => Light(clock, isReturn: true));
    }

    private void Show()
    {
        const string none = "There are no lyrics for this song.";
        var lyrics = extras.Lyrics.Value;
        if (song is null)
        {
            state.Empty(none, Glyphs.Song);
            return;
        }
        switch (lyrics.VideoId == song ? lyrics.Load : new LoadState<Lyrics?>.Loading())
        {
            case LoadState<Lyrics?>.Failed failed:
                state.Failed(failed.Message, () => _ = extras.LoadLyricsAsync());
                break;
            case LoadState<Lyrics?>.Loaded { Value: { Lines.Count: > 0 } words }:
                if (!ReferenceEquals(made, words)) Make(words);
                state.Show(scroller!);
                break;
            case LoadState<Lyrics?>.Loaded:
                state.Empty(none, Glyphs.Song);
                break;
            default:
                state.Loading();
                break;
        }
    }

    private void Make(Lyrics lyrics)
    {
        made = lyrics;
        buttons.Clear();
        (active, follow) = (null, new LyricsFollow.Following());
        column = new StackPanel { Spacing = lyrics.IsTimed ? isLarge ? 14 : 8 : 0, Padding = new Thickness(16, 16, 16, lyrics.IsTimed ? 240 : 40) };
        scroller = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }.Id("lyrics.List");
        if (lyrics.IsTimed)
        {
            foreach (var line in lyrics.Lines) column.Children.Add(Line(line));
            void ByHand() => follow = new LyricsFollow.Resting(Environment.TickCount64);
            scroller.AddHandler(PointerWheelChangedEvent, new PointerEventHandler((_, _) => ByHand()), true);
            scroller.AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => ByHand()), true);
            scroller.DirectManipulationStarted += (_, _) => ByHand();
            scroller.AddHandler(KeyDownEvent, new KeyEventHandler((_, key) =>
            {
                if (key.Key is Windows.System.VirtualKey.Up or Windows.System.VirtualKey.Down
                    or Windows.System.VirtualKey.PageUp or Windows.System.VirtualKey.PageDown) ByHand();
            }), true);
        }
        else
        {
            var words = Words(string.Join("\n", lyrics.Lines.Select(it => it.Text)));
            words.IsTextSelectionEnabled = true;
            column.Children.Add(words);
        }
        if (lyrics.Source is { } source)
        {
            var from = Ui.Secondary(source);
            from.TextWrapping = TextWrapping.Wrap;
            from.Margin = new Thickness(8, 28, 8, 0);
            column.Children.Add(from);
        }
        // Once the lines have their places.
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () => Light(context.Services.Player.Clock.State.Value, isReturn: true));
    }

    private TextBlock Words(string text) => new()
    {
        Text = text, TextWrapping = TextWrapping.Wrap, FontSize = isLarge ? 30 : 20,
        FontWeight = Microsoft.UI.Text.FontWeights.Bold,
    };

    private Button Line(Lyrics.Line line)
    {
        var words = Words(line.Text.Length == 0 ? "♪" : line.Text);
        var button = new Button
        {
            Style = Theme.Style("BoomPlainButton"), Content = words, Padding = new Thickness(8, 4, 8, 4),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left,
            Opacity = 0.6, OpacityTransition = new ScalarTransition(),
        }.Id("lyrics.line");
        AutomationProperties.SetName(button, words.Text);
        if (line.Start is not { } start) return button;
        AutomationProperties.SetHelpText(button, "Plays from this line");
        button.Click += (_, _) =>
        {
            follow = new LyricsFollow.Following();
            var player = context.Services.Player;
            player.Seek(start);
            if (player.Status is PlaybackStatus.Paused) player.Resume();
        };
        buttons.Add(button);
        return button;
    }

    /// Lights the line that is sung and, unless the listener is reading elsewhere, brings it to the upper third.
    private void Light(ClockState clock, bool isReturn)
    {
        if (made is not { IsTimed: true } lyrics || column is null || scroller is null) return;
        // The words of the song before stay until the new ones are here; its clock says nothing about them.
        var current = extras.Lyrics.Value;
        if (current.VideoId != song || current.Load is not LoadState<Lyrics?>.Loaded loaded || !ReferenceEquals(loaded.Value, made)) return;
        var line = LyricsLines.At(lyrics.Lines, clock.Position);
        if (line == active && !isReturn) return;
        active = line;
        // The buttons are only the timed lines, the untimed have no place to go to.
        var lit = line is { } at ? lyrics.Lines.Take(at + 1).Count(it => it.Start is not null) - 1 : -1;
        for (var i = 0; i < buttons.Count; i++)
        {
            buttons[i].Opacity = i == lit ? 1 : 0.6;
            AutomationProperties.SetItemStatus(buttons[i], i == lit ? "Sung now" : "");
        }
        if (lit < 0 || !follow.Allows(Environment.TickCount64)) return;
        follow = new LyricsFollow.Following();
        var y = buttons[lit].TransformToVisual(column).TransformPoint(new Point(0, 0)).Y;
        scroller.ChangeView(null, Math.Max(0, y - scroller.ViewportHeight * 0.3), null, isReturn || !Ui.HasAnimations);
    }
}
