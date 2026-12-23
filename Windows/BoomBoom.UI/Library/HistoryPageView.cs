namespace BoomBoom.UI;

public sealed partial class HistoryPageView : BoomPage
{
    private readonly HistoryModel model;
    private readonly PageState state = new("history");
    private readonly SongTable table;
    private readonly MoreRow more;
    private readonly UIElement signedOut;
    private bool isShown;

    public HistoryPageView(UiContext context, Route route) : base(context, route)
    {
        model = new HistoryModel(context.Services.Api);
        more = new MoreRow("history", model.LoadMore);
        var title = Ui.Title("History").Id("history.Title");
        title.Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 8);
        // A click plays the song alone, with its radio.
        table = new SongTable(context, "history", new SongTableOptions()) { Header = title, Footer = more };
        table.WhenNear(Next, model.LoadMore);
        signedOut = SignedOutView.Make(context, "history", "Sign in to see your history",
            "The songs you play are kept in your own account, so there is nothing to show yet.");
        Content = state;
        this.Follow(model.State, _ => Show());
        this.Follow(context.Services.Session.State, _ => Sync());
    }

    public override void Shown()
    {
        isShown = true;
        Sync();
        // Coming back shows what was played since.
        if (model.State.Value.IsLoaded) _ = model.RefreshAsync();
    }

    public override void Hidden() => isShown = false;

    public override void Reload()
    {
        if (!Context.Services.Session.IsSignedIn) return;
        if (model.State.Value.IsLoaded) _ = model.RefreshAsync();
        else model.Retry();
    }

    private MoreState Next() => (model.State.Value as LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded)?.Value.More ?? new MoreState.End();

    private void Sync()
    {
        var session = Context.Services.Session;
        model.Sync(session.Revision);
        if (session.IsSignedIn && isShown) model.LoadIfNeeded();
        Show();
    }

    private void Show()
    {
        if (!Context.Services.Session.IsSignedIn)
        {
            state.Show(signedOut);
            return;
        }
        switch (model.State.Value)
        {
            case LoadState<Paged<IReadOnlyList<Shelf>>>.Failed failed:
                state.Failed(failed.Message, model.Retry);
                break;
            case LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded { Value: var found }:
                if (found.Content.Count == 0 && found.More is MoreState.End)
                {
                    state.Empty("Nothing played yet. Songs you play show up here, newest first.", Glyphs.History);
                    break;
                }
                more.Show(found.More);
                table.Show([.. found.Content.SelectMany(day =>
                    new object[] { day.Title }.Concat(day.Items.Select(it => it.AsSong).OfType<Song>()))]);
                state.Show(table);
                break;
            default:
                state.Loading();
                break;
        }
    }
}
