using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

public sealed class CacheStoreTests
{
    private sealed class FakeCache : IAudioCacheBackend
    {
        public long Used { get; set; } = 123_000;
        public int Count { get; set; } = 4;
        public int Cleared { get; private set; }
        public long LimitBytes { get; set; }

        public Task<long> UsedBytesAsync(CancellationToken cancel = default) => Task.FromResult(Used);
        public Task<int> SongCountAsync(CancellationToken cancel = default) => Task.FromResult(Count);

        public Task ClearAsync(CancellationToken cancel = default)
        {
            (Used, Count) = (0, 0);
            Cleared++;
            return Task.CompletedTask;
        }
    }

    [Fact]
    public void TheCacheKeepsItsLimitAndReportsWhatTheBackendHolds()
    {
        var loop = new TestLoop();
        loop.Run(async () =>
        {
            var storage = new InMemoryKeyValueStore();
            var backend = new FakeCache();
            var store = new CacheStore(backend, storage);
            Assert.Equal(2_000_000_000, store.LimitBytes);
            Assert.Equal(2_000_000_000, backend.LimitBytes);
            store.LimitBytes = CacheStore.LimitChoices[^1];
            Assert.Equal(10_000_000_000, backend.LimitBytes); // ten gigabytes does not fit an int
            Assert.Equal(10_000_000_000, new CacheStore(new FakeCache(), storage).LimitBytes);
            await store.RefreshAsync();
            Assert.Equal(123_000, store.UsedBytes);
            Assert.Equal(4, store.SongCount);
            await store.ClearAsync();
            Assert.Equal(0, store.UsedBytes);
            Assert.Equal(0, store.SongCount);
            Assert.Equal(1, backend.Cleared);
            // Without a backend there is nothing to ask.
            var bare = new CacheStore(null, new InMemoryKeyValueStore());
            await bare.RefreshAsync();
            Assert.Equal(0, bare.UsedBytes);
        });
    }
}
