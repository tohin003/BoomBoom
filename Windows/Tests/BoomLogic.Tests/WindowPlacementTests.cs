using System.Globalization;
using Xunit;

namespace BoomBoom.Logic.Tests;

public class WindowPlacementTests
{
    private static readonly ScreenArea Main = new(0, 0, 1920, 1040, 1);
    private static readonly ScreenArea Right = new(1920, 0, 2560, 1400, 1);
    private static readonly WindowPlacement Saved = new(200, 100, 1280, 800, 1, false);

    [Fact]
    public void AWindowComesBackWhereItWas()
    {
        Assert.Equal(Saved, Saved.On([Main, Right]));
        var onTheRight = Saved with { Left = 2400, IsMaximised = true };
        Assert.Equal(onTheRight, onTheRight.On([Main, Right]));
    }

    [Fact]
    public void AScreenLeftOfTheMainOneHasNegativePlaces()
    {
        var left = new ScreenArea(-1920, -200, 1920, 1080, 1);
        var saved = Saved with { Left = -1800, Top = -150 };
        Assert.Equal(saved, saved.On([Main, left]));
    }

    [Fact]
    public void WhenItsScreenIsGoneItStandsInTheMiddleOfTheMainOne()
    {
        var saved = Saved with { Left = 2400, IsMaximised = true };
        Assert.Equal(new WindowPlacement(320, 120, 1280, 800, 1, true), saved.On([Main]));
    }

    [Fact]
    public void AnotherScaleKeepsTheSizeToTheEye()
    {
        var sharper = new ScreenArea(0, 0, 3840, 2080, 2);
        Assert.Equal(new WindowPlacement(200, 100, 2560, 1600, 2, false), Saved.On([sharper]));
        // And back again, on a screen where it does not fit any more at the old place.
        Assert.Equal(Saved with { Left = 1920 + 8 - 1280 }, (Saved with { Left = 1500, Width = 2560, Height = 1600, Scale = 2 }).On([Main]));
    }

    [Fact]
    public void AWindowLargerThanTheScreenIsMadeToFit()
    {
        var small = new ScreenArea(0, 40, 1280, 680, 1);
        var placed = (Saved with { Left = 0, Top = 0, Width = 3000, Height = 2000 }).On([small])!;
        Assert.Equal((-8, 32, 1296, 696), (placed.Left, placed.Top, placed.Width, placed.Height));
    }

    [Fact]
    public void AWindowPushedOverTheEdgeComesBackWhole()
    {
        var placed = (Saved with { Left = 1900, Top = 1000 }).On([Main])!;
        Assert.Equal((1920 + 8 - 1280, 1040 + 8 - 800), (placed.Left, placed.Top));
        // Beside the edge by no more than the border nobody sees: as it was.
        Assert.Equal(-7, (Saved with { Left = -7 }).On([Main])!.Left);
    }

    [Fact]
    public void AWindowOfAFewPixelsIsMadeUsable()
    {
        var placed = (Saved with { Width = 3, Height = 3 }).On([Main])!;
        Assert.Equal((500, 400), (placed.Width, placed.Height));
    }

    [Fact]
    public void WithoutAScreenThereIsNoPlace() => Assert.Null(Saved.On([]));

    [Fact]
    public void ThePlaceSurvivesBeingWrittenInAnyLanguage()
    {
        var before = CultureInfo.CurrentCulture;
        try
        {
            CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("de-DE");
            var saved = new WindowPlacement(-1800, -150, 1280, 800, 1.25, true);
            Assert.Equal("-1800 -150 1280 800 1.25 maximised", saved.ToText());
            Assert.Equal(saved, WindowPlacement.FromText(saved.ToText()));
        }
        finally
        {
            CultureInfo.CurrentCulture = before;
        }
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("200 100 1280 800 1")]
    [InlineData("200 100 1280 800 1 somewhere")]
    [InlineData("200 100 1280 eight 1 normal")]
    [InlineData("200 100 -1280 800 1 normal")]
    [InlineData("200 100 1280 0 1 normal")]
    [InlineData("200 100 1280 800 0 normal")]
    [InlineData("200 100 1280 800 NaN normal")]
    [InlineData("200 100 1280 800 1e9 normal")]
    [InlineData("2147483647 100 1280 800 1 normal")]
    [InlineData("99999999999 100 1280 800 1 normal")]
    public void DamagedTextIsNoPlace(string? text) => Assert.Null(WindowPlacement.FromText(text));
}
