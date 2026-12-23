using System.Net;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace BoomBoom.Core.Tests;

internal static class Recorded
{
    /// A recorded InnerTube answer. The files are the iPhone package's own, linked into the output by the project.
    public static JsonElement Fixture(string name) =>
        Json.Parse(File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "Fixtures", name + ".json")));

    public static JsonObject Obj(params (string Key, JsonNode? Value)[] pairs) =>
        new(pairs.Select(pair => KeyValuePair.Create(pair.Key, pair.Value?.DeepClone())));

    public static JsonArray Arr(params JsonNode?[] values) => new([.. values.Select(value => value?.DeepClone())]);

    public static JsonElement El(this JsonNode node) => Json.Parse(node.ToJsonString());
}

/// A session provider that always gives the same session.
internal sealed class FixedSession(InnerTubeSession session) : IInnerTubeSessionProviding
{
    public Task<InnerTubeSession> CurrentSessionAsync(CancellationToken cancel = default) => Task.FromResult(session);
}

internal static class Sessions
{
    public static readonly InnerTubeSession SignedOut = new("1.20261110.04.00", "CgtWaXNpdG9yRGF0YQ%3D%3D");

    /// Made-up values.
    public static readonly IReadOnlyDictionary<string, string> Cookies = new Dictionary<string, string>
    {
        ["SAPISID"] = "AbCdEfGhIjKlMnOp/QrStUvWxYz012345",
        ["__Secure-3PAPISID"] = "AbCdEfGhIjKlMnOp/QrStUvWxYz012345",
        ["SID"] = "sid-value",
        ["HSID"] = "hsid-value",
        ["LOGIN_INFO"] = "login:info=",
    };

    public static readonly InnerTubeSession SignedIn = new("1.20261110.04.00", "CgtWaXNpdG9yRGF0YQ%3D%3D",
        Region: "IN", Cookies: Cookies, AuthUser: "1", OnBehalfOfUser: "111222333444555666777");
}

/// The fake transport: a handler that answers every request itself (so nothing touches the network) and records
/// what was sent. A fresh one per test, so tests cannot see each other's traffic.
internal sealed class FakeTransport : HttpMessageHandler
{
    public abstract record Reply
    {
        public sealed record Text(int Status, string Body) : Reply;
        public sealed record Data(int Status, byte[] Bytes) : Reply;
        public sealed record Failure(Exception Error) : Reply;

        /// Never answers, so the caller can cancel.
        public sealed record Hang : Reply;
    }

    public sealed record Sent(
        Uri Url, HttpMethod Method, Version Version, IReadOnlyDictionary<string, string> Headers, byte[] Body)
    {
        public string Endpoint => Url.AbsolutePath.Replace("/youtubei/v1/", "");

        /// The body without the `context` every call carries.
        public JsonObject Payload
        {
            get
            {
                var parsed = JsonNode.Parse(Body)!.AsObject();
                parsed.Remove("context");
                return parsed;
            }
        }

        public JsonElement Context => Json.Parse(Body).At("context");
    }

    private readonly Lock gate = new();
    private readonly List<Sent> log = [];
    private IReadOnlyDictionary<string, Reply> replies = new Dictionary<string, Reply>();
    private Reply fallback = new Reply.Text(200, "{}");

    public FakeTransport(IReadOnlyDictionary<string, Reply>? replies = null, Reply? fallback = null) =>
        Reset(replies, fallback);

    /// Set when a hanging request notices that its call was cancelled.
    public TaskCompletionSource SawCancellation { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

    public IReadOnlyList<Sent> Requests
    {
        get
        {
            lock (gate) return log.ToList();
        }
    }

    public void Reset(IReadOnlyDictionary<string, Reply>? newReplies = null, Reply? newFallback = null)
    {
        lock (gate)
        {
            replies = newReplies ?? new Dictionary<string, Reply>();
            fallback = newFallback ?? new Reply.Text(200, "{}");
            log.Clear();
        }
    }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
    {
        var headers = request.Headers.Concat(request.Content?.Headers.AsEnumerable() ?? [])
            .ToDictionary(header => header.Key, header => string.Join(header.Key == "User-Agent" ? " " : ", ", header.Value),
                StringComparer.OrdinalIgnoreCase);
        var body = request.Content == null ? [] : await request.Content.ReadAsByteArrayAsync(cancel);
        var sent = new Sent(request.RequestUri!, request.Method, request.Version, headers, body);
        Reply reply;
        lock (gate)
        {
            log.Add(sent);
            reply = replies.GetValueOrDefault(sent.Endpoint, fallback);
        }
        switch (reply)
        {
            case Reply.Text text:
                return Answer(request, text.Status, System.Text.Encoding.UTF8.GetBytes(text.Body));
            case Reply.Data data:
                return Answer(request, data.Status, data.Bytes);
            case Reply.Failure failure:
                throw failure.Error;
            default:
                try
                {
                    await Task.Delay(Timeout.Infinite, cancel);
                }
                catch (OperationCanceledException)
                {
                    SawCancellation.TrySetResult();
                    throw;
                }
                throw new InvalidOperationException("unreachable");
        }
    }

    private static HttpResponseMessage Answer(HttpRequestMessage request, int status, byte[] data) =>
        new((HttpStatusCode)status) { RequestMessage = request, Content = new ByteArrayContent(data) };

    /// A client over the fake transport, signed in or out as the session says.
    public InnerTubeClient Client(InnerTubeSession session) => new(new FixedSession(session), this);
}
