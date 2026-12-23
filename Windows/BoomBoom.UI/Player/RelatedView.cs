namespace BoomBoom.UI;

/// The music related to the playing song, in shelves as on a page.
internal sealed partial class RelatedView : UserControl
{
    private readonly UiContext context;
    private readonly PlayerExtras extras;
    private readonly PageState state = new("related");
    private string? song;
    private IReadOnlyList<Shelf>? made;

    public RelatedView(UiContext context)
    {
        this.context = context;
        extras = PlayerExtras.For(context.Services.Player);
        IsTabStop = false;
        Content = state;
        this.Follow(extras.Related, _ => Show());
        this.Follow(context.Services.Player.State, player =>
        {
            if (player.Current?.VideoId == song) return;
            song = player.Current?.VideoId;
            _ = extras.LoadRelatedAsync();
            Show();
        });
    }

    private void Show()
    {
        var related = extras.Related.Value;
        if (song is null)
        {
            state.Empty("There is nothing related to this song.", Glyphs.Song);
            return;
        }
        switch (related.VideoId == song ? related.Load : new LoadState<IReadOnlyList<Shelf>>.Loading())
        {
            case LoadState<IReadOnlyList<Shelf>>.Failed failed:
                state.Failed(failed.Message, () => _ = extras.LoadRelatedAsync());
                break;
            case LoadState<IReadOnlyList<Shelf>>.Loaded { Value.Count: 0 }:
                state.Empty("There is nothing related to this song.", Glyphs.Song);
                break;
            case LoadState<IReadOnlyList<Shelf>>.Loaded loaded:
                if (!ReferenceEquals(made, loaded.Value)) Make(loaded.Value);
                state.Show((UIElement)Tag);
                break;
            default:
                state.Loading();
                break;
        }
    }

    private void Make(IReadOnlyList<Shelf> shelves)
    {
        made = shelves;
        var column = new StackPanel { Spacing = Theme.ShelfSpacing, Padding = new Thickness(0, 16, 0, 24) };
        foreach (var shelf in shelves)
        {
            var view = new ShelfView(context);
            view.Show(shelf);
            column.Children.Add(view);
        }
        Tag = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }.Id("related.List");
    }
}
