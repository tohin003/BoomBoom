using Microsoft.UI.Xaml.Automation.Peers;

namespace BoomBoom.UI.Design;

/// A page of the window. Its AutomationId is "Page." and the route's name.
public abstract partial class BoomPage : UserControl
{
    /// What a page leaves free at its end, so that its last row can be scrolled out from under the player's bar.
    public const double BottomRoom = 104;

    protected BoomPage(UiContext context, Route route)
    {
        Context = context;
        Route = route;
        IsTabStop = false;
        this.Id($"Page.{route.Name}");
        AutomationProperties.SetName(this, Pages.Title(route));
    }

    protected UiContext Context { get; }
    public Route Route { get; }

    /// The page is on top: for the first time, or again.
    public virtual void Shown() { }
    /// Another page took its place. This one is kept, and may come back.
    public virtual void Hidden() { }
    /// Ctrl+R: load it afresh.
    public virtual void Reload() { }

    // A panel and a plain UserControl are not in UI Automation's tree, and with them their ids are not either.
    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(BoomPage page) : FrameworkElementAutomationPeer(page)
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Pane;
        protected override string GetClassNameCore() => nameof(BoomPage);
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
    }
}
