using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Threading.Channels;
using Passthrough.Core.Client;
using Passthrough.Core.Shell;
using Passthrough.Core.Shell.Serving;
using Passthrough.Core.Tests.Pipe;
using Xunit;

namespace Passthrough.Core.Tests.Client;

/// <summary>
/// Reaching a host whose saved details are out of date: its address on the local network changed (the finder), or it
/// sits on another public relay than it last named; and a failure that says what failed.
/// </summary>
public sealed class ShellClientReachTests
{
    private static readonly TimeSpan Wait = TimeSpan.FromSeconds(10);
    private const string NoListener = "0000000000000000000000000000000000000000000000000000000000000000";
    private static readonly string IrohId = new('a', 64);

    private sealed class Link(Stream stream) : IShellStream
    {
        public Stream Stream => stream;
        public IPAddress? LocalAddress => null;
        public ValueTask DisposeAsync() { stream.Dispose(); return ValueTask.CompletedTask; }
    }

    /// <summary>Answers only at <paramref name="live"/>; every other endpoint is unreachable.</summary>
    private sealed class Lan(ShellEndpoint? live, Stream? stream) : IPinnedTlsDialer
    {
        public readonly ConcurrentQueue<ShellEndpoint> Dialled = new();

        public Task<IShellStream> ConnectAsync(ShellEndpoint endpoint, string certSha256, CancellationToken cancel)
        {
            Dialled.Enqueue(endpoint);
            return endpoint == live ? Task.FromResult<IShellStream>(new Link(stream!)) : throw new SocketException((int)SocketError.NetworkUnreachable);
        }
    }

    private sealed class Finder(params ShellEndpoint[] found) : IShellFinder
    {
        public string? Asked;

        public Task<IReadOnlyList<ShellEndpoint>> FindAsync(string hostName, CancellationToken cancel)
        {
            Asked = hostName;
            return Task.FromResult<IReadOnlyList<ShellEndpoint>>(found);
        }
    }

    /// <summary>The host is on <paramref name="home"/>; a dial through another relay never answers, until it is cancelled.</summary>
    private sealed class Relays(string home, Stream stream) : IShellIrohDialer
    {
        public readonly ConcurrentQueue<(string? Relay, int Hints)> Dialled = new();
        public int Cancelled;

        public async Task<IShellStream> ConnectAsync(string irohId, string? relayUrl, string? relayToken, IReadOnlyList<string> addresses, CancellationToken cancel)
        {
            Dialled.Enqueue((relayUrl, addresses.Count));
            if (relayUrl == home) return new Link(stream);
            try { await Task.Delay(Timeout.Infinite, cancel); }
            catch (OperationCanceledException) { Interlocked.Increment(ref Cancelled); throw; }
            throw new IOException("unreachable");
        }

        public ShellPath PathOf(IShellStream stream) => ShellPath.Relay;
    }

    /// <summary>The host's side of the handshake; on iroh the viewer speaks first.</summary>
    private static async Task LetInAsync(Stream host, bool iroh)
    {
        var lines = new ShellLineReader(host, RemoteShell.LineLimit);
        if (iroh) Assert.Equal(ShellEnvelope.Hello, ShellEnvelope.Decode((await lines.ReadLineAsync().WaitAsync(Wait))!).T);
        await host.WriteAsync(new ShellEnvelope(ShellEnvelope.Challenge) { Nonce = Convert.ToBase64String(new byte[32]) }.EncodeLine());
        Assert.Equal(ShellEnvelope.Proof, ShellEnvelope.Decode((await lines.ReadLineAsync().WaitAsync(Wait))!).T);
        await host.WriteAsync(new ShellEnvelope(ShellEnvelope.Ready).EncodeLine());
    }

    [Fact]
    public async Task AHostWhoseAddressChanged_IsFoundByName_AndDialledThere()
    {
        var (host, viewer) = DuplexStreams.Create();
        var now = new ShellEndpoint("192.168.1.183", 7893);
        var lan = new Lan(now, viewer);
        var finder = new Finder(new ShellEndpoint("192.168.1.81", 7893), now); // the first is one it was saved with: not dialled twice
        var events = Channel.CreateUnbounded<ShellClientEvent>();
        var logged = new ConcurrentQueue<string>();
        var credential = new ShellCredential("host", "MacBook", new string('a', 64), new byte[32], "viewer-1", 7893, ["192.168.1.81", "10.0.0.9"]);
        await using var client = new ShellClient(credential, lan, null, e => events.Writer.TryWrite(e), ShellConnectMode.LocalOnly, finder: finder, log: logged.Enqueue);
        client.Connect();
        await LetInAsync(host, iroh: false);
        Assert.Equal(ShellPath.Local, Assert.IsType<ShellClientEvent.Ready>(await events.Reader.ReadAsync().AsTask().WaitAsync(Wait)).Path);
        Assert.Equal("MacBook", finder.Asked);
        Assert.Equal(1, lan.Dialled.Count(e => e == now));
        Assert.Equal(1, lan.Dialled.Count(e => e.Host == "192.168.1.81"));
        // The log says it happened, and not where.
        Assert.Contains(logged, line => line.Contains("found the computer on this network", StringComparison.Ordinal));
        Assert.DoesNotContain(logged, line => line.Contains("192.168", StringComparison.Ordinal));
    }

    [Fact]
    public async Task AHostThatIsNowhere_EndsWithTheError_NotAsACleanClose()
    {
        var lan = new Lan(null, null);
        var events = Channel.CreateUnbounded<ShellClientEvent>();
        var credential = new ShellCredential("host", "MacBook", new string('a', 64), new byte[32], "viewer-1", 7893, ["192.168.1.81"]);
        await using var client = new ShellClient(credential, lan, null, e => events.Writer.TryWrite(e), ShellConnectMode.LocalOnly, finder: new Finder());
        client.Connect();
        var ended = Assert.IsType<ShellClientEvent.Disconnected>(await events.Reader.ReadAsync().AsTask().WaitAsync(Wait));
        Assert.Equal(SocketError.NetworkUnreachable, Assert.IsType<SocketException>(ended.Error).SocketErrorCode);
    }

    [Fact]
    public async Task AFinderThatFails_ChangesNothing()
    {
        var (host, viewer) = DuplexStreams.Create();
        var saved = new ShellEndpoint("192.168.1.81", 7893);
        var events = Channel.CreateUnbounded<ShellClientEvent>();
        var credential = new ShellCredential("host", "MacBook", new string('a', 64), new byte[32], "viewer-1", 7893, ["192.168.1.81"]);
        await using var client = new ShellClient(credential, new Lan(saved, viewer), null, e => events.Writer.TryWrite(e), ShellConnectMode.LocalOnly, finder: new Broken());
        client.Connect();
        await LetInAsync(host, iroh: false);
        Assert.IsType<ShellClientEvent.Ready>(await events.Reader.ReadAsync().AsTask().WaitAsync(Wait));
    }

    private sealed class Broken : IShellFinder
    {
        public Task<IReadOnlyList<ShellEndpoint>> FindAsync(string hostName, CancellationToken cancel) => throw new IOException("no DNS-SD here");
    }

    [Fact]
    public async Task AHostOnAnotherPublicRelay_IsFoundThere_AndItsSavedHostsAreNotGivenToIroh()
    {
        var (host, viewer) = DuplexStreams.Create();
        var relays = new Relays("https://euc1-1.relay.n0.iroh.link./", viewer);
        var events = Channel.CreateUnbounded<ShellClientEvent>();
        // Saved with its TLS listener's hosts (no port: iroh would refuse the dial) and the relay it was on then.
        var credential = new ShellCredential("host", "MacBook", NoListener, new byte[32], "viewer-1", 7893, ["192.168.1.81", "fd00::1"],
            IrohId, "https://use1-1.relay.n0.iroh.link./");
        await using var client = new ShellClient(credential, null, relays, e => events.Writer.TryWrite(e));
        client.Connect();
        await LetInAsync(host, iroh: true);
        Assert.Equal(ShellPath.Relay, Assert.IsType<ShellClientEvent.Ready>(await events.Reader.ReadAsync().AsTask().WaitAsync(Wait)).Path);
        Assert.Equal("https://use1-1.relay.n0.iroh.link./", relays.Dialled.First().Relay);
        Assert.All(relays.Dialled, dial => Assert.Equal(0, dial.Hints));
        // The dials that lost are cancelled, not left to run out.
        await WaitUntil(() => relays.Cancelled == relays.Dialled.Count - 1);
    }

    [Fact]
    public async Task ACustomRelay_IsTheOnlyOneTried()
    {
        var (_, viewer) = DuplexStreams.Create();
        var relays = new Relays("https://elsewhere.example/", viewer);
        var events = Channel.CreateUnbounded<ShellClientEvent>();
        var credential = new ShellCredential("host", "MacBook", NoListener, new byte[32], "viewer-1", 7893, [], IrohId, "https://use1-1.relay.n0.iroh.link./", "token");
        var client = new ShellClient(credential, null, relays, e => events.Writer.TryWrite(e));
        client.Connect();
        await Task.Delay(ShellClient.IrohOtherRelaysDelay + TimeSpan.FromMilliseconds(500));
        Assert.Equal([("https://use1-1.relay.n0.iroh.link./", 0)], relays.Dialled.ToArray());
        await client.DisposeAsync();
    }

    [Fact]
    public void RelayCandidates_ThePublicRegionsFollowTheNamedOne()
    {
        Assert.Equal(
            ["https://usw1-1.relay.n0.iroh.link./", "https://use1-1.relay.n0.iroh.link./", "https://euc1-1.relay.n0.iroh.link./", "https://aps1-1.relay.n0.iroh.link./"],
            IrohInfo.RelayCandidates("https://usw1-1.relay.n0.iroh.link./", custom: false));
        Assert.Equal(4, IrohInfo.RelayCandidates("https://use1-1.relay.n0.iroh.link", custom: false).Count);
        // A relay with a token, one that isn't n0's, an unknown region, and none at all: just that.
        Assert.Equal(["https://use1-1.relay.n0.iroh.link./"], IrohInfo.RelayCandidates("https://use1-1.relay.n0.iroh.link./", custom: true));
        Assert.Equal(["https://relay.example.com/"], IrohInfo.RelayCandidates("https://relay.example.com/", custom: false));
        Assert.Equal(["https://mars1-1.relay.n0.iroh.link./"], IrohInfo.RelayCandidates("https://mars1-1.relay.n0.iroh.link./", custom: false));
        Assert.Equal(["https://use1-1.relay.n0.iroh.link.evil.example/"], IrohInfo.RelayCandidates("https://use1-1.relay.n0.iroh.link.evil.example/", custom: false));
        Assert.Equal([null], IrohInfo.RelayCandidates(null, custom: false));
    }

    [Fact]
    public void SocketHints_OnlyAddressesWithAPort()
    {
        Assert.Equal(["127.0.0.1:4433", "[::1]:4433"],
            IrohInfo.SocketHints(["192.168.1.81", "127.0.0.1:4433", "fd00::1", "[::1]:4433", "mac.local", "fe80::1%7", ""]));
    }

    private static async Task WaitUntil(Func<bool> condition)
    {
        var until = DateTime.UtcNow + Wait;
        while (!condition() && DateTime.UtcNow < until) await Task.Delay(20);
        Assert.True(condition());
    }
}
