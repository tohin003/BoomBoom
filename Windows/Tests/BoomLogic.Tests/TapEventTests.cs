using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>The script's messages as <c>JSON.stringify</c> writes them.</summary>
public class TapEventTests
{
    [Fact]
    public void AnAppendCarriesItsBytes()
    {
        var bytes = new byte[70_000];
        new Random(7).NextBytes(bytes);
        var text = $$"""{"t":"append","token":"5f0c6a2e-3b1d-4c9a-9e2f-0123456789ab","id":3,"d":"{{Convert.ToBase64String(bytes)}}"}""";
        var piece = Assert.IsType<TapEvent.Append>(TapEvent.Parse(text));
        Assert.Equal("5f0c6a2e-3b1d-4c9a-9e2f-0123456789ab", piece.Token);
        Assert.Equal(3, piece.Id);
        Assert.Equal(bytes, piece.Data);
    }

    [Fact]
    public void AppendWithoutATokenIsNotAnAppend() =>
        Assert.Null(TapEvent.Parse("""{"t":"append","token":null,"id":3,"d":"AAAA"}"""));

    [Fact]
    public void PlayerAnswer()
    {
        var text = """
            {"t":"player","token":"x","videoId":"dQw4w9WgXcQ","status":"OK","reason":null,"seconds":213,"isLive":false,
            "loudnessDb":-1.5,"audio":[{"itag":251,"mime":"audio/webm; codecs=\"opus\"","bitrate":134840,"quality":"AUDIO_QUALITY_MEDIUM"}],
            "chosen":{"itag":251,"mime":"audio/webm; codecs=\"opus\"","bitrate":134840,"quality":"AUDIO_QUALITY_MEDIUM","video":278}}
            """;
        var answer = Assert.IsType<TapEvent.Player>(TapEvent.Parse(text));
        Assert.Equal("x", answer.Token);
        Assert.Equal(213.0, answer.Seconds);
        Assert.Equal(-1.5, answer.LoudnessDb);
        Assert.Null(answer.Reason);
        Assert.Equal("Opus", answer.Chosen!.CodecName);
        Assert.Equal(134840, answer.Chosen.Bitrate);
        Assert.Single(answer.Audio);
        using var written = System.Text.Json.JsonDocument.Parse(answer.Chosen.ToJson());
        Assert.Equal(answer.Chosen, AudioOffer.FromJson(written.RootElement));
    }

    [Fact]
    public void TheOthers()
    {
        Assert.Equal(new TapEvent.Ready("https://music.youtube.com/watch?v=a"), TapEvent.Parse("""{"t":"ready","href":"https://music.youtube.com/watch?v=a"}"""));
        Assert.Equal(new TapEvent.Buffer("x", 1, "audio/webm; codecs=\"opus\""), TapEvent.Parse("""{"t":"buffer","token":"x","id":1,"mime":"audio/webm; codecs=\"opus\"","videoId":"a"}"""));
        Assert.Equal(new TapEvent.End("x", 1, null), TapEvent.Parse("""{"t":"end","token":"x","id":1,"seconds":null}"""));
        Assert.Equal(new TapEvent.Restart("x", 2), TapEvent.Parse("""{"t":"restart","token":"x","id":2}"""));
        Assert.IsType<TapEvent.ScriptError>(TapEvent.Parse("""{"t":"error","where":"abort","message":"m"}"""));
        Assert.Null(TapEvent.Parse("not json"));
        Assert.Null(TapEvent.Parse("""{"t":"buffer","token":"x"}"""));
    }

    [Theory]
    [InlineData("")]
    [InlineData("[]")]
    [InlineData("null")]
    [InlineData("""{"t":7}""")]
    [InlineData("""{"t":"append","token":"x","id":1,"d":"no base64!"}""")]
    [InlineData("""{"t":"append","token":"x","id":1e99,"d":"AAAA"}""")]
    [InlineData("""{"t":"ready","href":"\ud800"}""")]
    public void NothingDamagedGetsThrough(string text) => Assert.Null(TapEvent.Parse(text));
}
