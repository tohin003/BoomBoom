using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

public sealed class FileKeyValueStoreTests : IDisposable
{
    private readonly TestLoop loop = new();
    private readonly string folder = Directory.CreateTempSubdirectory("boom-settings-").FullName;
    private string Settings => Path.Combine(folder, "nested", "settings.json");

    public void Dispose() => Directory.Delete(folder, recursive: true);

    /// <summary>The flush to the disk itself cannot be seen from here; that the file is replaced whole can.</summary>
    [Fact]
    public void AWriteReplacesTheFileWholeAsPlainUtf8() => loop.Run(() =>
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Settings)!);
        File.WriteAllText(Settings + ".tmp", new string('x', 4096));
        var store = new FileKeyValueStore(Settings, loop);
        store.Set("a", "é");
        store.Flush();
        var bytes = File.ReadAllBytes(Settings);
        Assert.Equal((byte)'{', bytes[0]);
        Assert.Equal((byte)'}', bytes[^1]);
        Assert.Equal("é", new FileKeyValueStore(Settings, loop).GetString("a"));
        Assert.False(File.Exists(Settings + ".tmp"));
    });

    [Fact]
    public void ValuesComeBackAndAnotherTypeAnswersNull() => loop.Run(() =>
    {
        var first = new FileKeyValueStore(Settings, loop);
        first.Set("a", "x");
        first.Set("b", true);
        first.Set("d", 4_000_000_000L);
        first.Set("gone", 1L);
        first.Remove("gone");
        first.Flush();
        var storage = new FileKeyValueStore(Settings, loop);
        foreach (var store in new[] { first, storage })
        {
            Assert.Equal("x", store.GetString("a"));
            Assert.True(store.GetBoolean("b"));
            Assert.Equal(4_000_000_000L, store.GetLong("d"));
            Assert.Null(store.GetBoolean("a"));
            Assert.Null(store.GetString("b"));
            Assert.Null(store.GetLong("a"));
            Assert.Null(store.GetString("gone"));
        }
        Assert.False(File.Exists(Settings + ".tmp"));
    });

    [Fact]
    public void ChangesAreWrittenTogetherWithinASecond() => loop.Run(() =>
    {
        var store = new FileKeyValueStore(Settings, loop);
        store.Set("a", "1");
        store.Set("a", "2");
        loop.Advance(900);
        Assert.False(File.Exists(Settings));
        loop.Advance(100);
        Assert.Equal("""{"a":"2"}""", File.ReadAllText(Settings));
        // The same value again is no change.
        File.Delete(Settings);
        store.Set("a", "2");
        store.Flush();
        loop.Advance(2000);
        Assert.False(File.Exists(Settings));
    });

    [Theory]
    [InlineData("{ nonsense")]
    [InlineData("[1,2]")]
    [InlineData("""{"a":1,"a":2}""")]
    public void ADamagedFileIsPutAsideAndDefaultsAreUsed(string text) => loop.Run(() =>
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Settings)!);
        File.WriteAllText(Settings, text);
        var store = new FileKeyValueStore(Settings, loop);
        Assert.Null(store.GetLong("a"));
        Assert.Equal(text, File.ReadAllText(Settings + ".damaged"));
        store.Set("a", 3L);
        store.Flush();
        Assert.Equal(3, new FileKeyValueStore(Settings, loop).GetLong("a"));
    });
}
