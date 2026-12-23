namespace BoomBoom.Logic.Pages;

/// <summary>How a shelf's cards and columns share the width of the page: a whole number of them always shows.</summary>
public static class ShelfSizes
{
    /// <summary>
    /// As many cards as fit at the ideal width or more, two to eight, share the room. Cards are whole points; what is left
    /// over goes into the gaps, or the next card would show at the edge.
    /// </summary>
    public static (double Card, double Gap) Cards(double room, double spacing, double ideal)
    {
        var count = Math.Clamp((int)((room + spacing) / (ideal + spacing)), 2, 8);
        var card = Math.Max(80, Math.Floor((room - spacing * (count - 1)) / count));
        return (card, Math.Max(spacing, (room - card * count) / (count - 1)));
    }

    /// <summary>Whole columns of about a row's width.</summary>
    public static double Column(double room, double spacing)
    {
        var count = Math.Max(1, (int)(room / 300));
        return Math.Max(200, Math.Floor((room - spacing * (count - 1)) / count));
    }

    /// <summary>The covers of a grid that fills the width, and how many stand in a line.</summary>
    public static (double Card, int Columns) Grid(double room, double spacing, double cover)
    {
        var count = Math.Max(2, (int)((room + spacing) / (cover + spacing)));
        return (Math.Max(80, Math.Floor((room - spacing * (count - 1)) / count)), count);
    }

    /// <summary>The large cards of Top picks: three in a small window, five on a full screen.</summary>
    public static (double Card, double Gap) Tall(double room, double spacing)
    {
        var count = Math.Max(2, (int)Math.Round(room / 230));
        var card = Math.Max(160, Math.Floor((room - spacing * (count - 1)) / count));
        return (card, Math.Max(spacing, (room - card * count) / (count - 1)));
    }
}
