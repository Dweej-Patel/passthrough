using System.Text;

namespace Passthrough.Core.Shell;

/// <summary>What a phone accepts as a host's iroh details (grant and <c>macInfo</c>); port of ShellProtocol.swift.</summary>
public static class IrohInfo
{
    public const int MaxRelayLength = 256;
    public const int MaxTokenLength = 512;
    public const int MaxAddresses = 16;

    /// <summary>An iroh EndpointId: 64 lowercase hex characters.</summary>
    public static bool IsValidId(string? id) =>
        id is { Length: 64 } && id.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');

    /// <summary>An https URL with a host, at most <see cref="MaxRelayLength"/> UTF-8 bytes.</summary>
    public static bool IsValidRelay(string? relay)
    {
        // .NET reads "https:\\host" as a URL; Swift's URLComponents and Java's URI do not.
        if (relay is null || relay.Contains('\\') || Encoding.UTF8.GetByteCount(relay) > MaxRelayLength) return false;
        return Uri.TryCreate(relay, UriKind.Absolute, out var url)
            && url.Scheme.Equals("https", StringComparison.OrdinalIgnoreCase)
            && url.Host.Length > 0;
    }

    /// <summary>At most <see cref="MaxTokenLength"/> UTF-8 bytes.</summary>
    public static bool IsValidToken(string? token) => token is not null && Encoding.UTF8.GetByteCount(token) <= MaxTokenLength;

    /// <summary>
    /// n0's public relays, by region. An endpoint listens on one of them, its home relay, picked by latency: a host
    /// that goes online another way can move to another.
    /// </summary>
    private static readonly string[] PublicRelayRegions = ["use1", "usw1", "euc1", "aps1"];

    /// <summary>
    /// The relays to look for a host on, the one it last named first. A viewer that is away hears of a move only by
    /// finding the host, so for a public relay the other regions follow. A custom relay is the only place its host
    /// can be.
    /// </summary>
    public static IReadOnlyList<string?> RelayCandidates(string? relay, bool custom)
    {
        if (relay is null || custom || !Uri.TryCreate(relay, UriKind.Absolute, out var url)) return [relay];
        var host = url.Host;
        var dot = host.IndexOf('.');
        if (dot < 0 || host[(dot + 1)..] is not ("relay.n0.iroh.link" or "relay.n0.iroh.link.")) return [relay];
        var first = host[..dot];
        var dash = first.IndexOf('-');
        if (dash < 0 || !PublicRelayRegions.Contains(first[..dash])) return [relay];
        var others = PublicRelayRegions.Where(region => region != first[..dash])
            .Select(region => new UriBuilder(url) { Host = region + first[dash..] + host[dot..] }.Uri.ToString());
        return [relay, .. others];
    }

    /// <summary>
    /// The addresses iroh can use as hints: those with a port ("192.168.1.5:4433", "[fe80::1]:4433"). A grant's
    /// addresses are the TLS listener's hosts, without iroh's port, and iroh refuses a dial that names one: they are
    /// left out, and iroh finds direct paths through the relay instead.
    /// </summary>
    public static IReadOnlyList<string> SocketHints(IReadOnlyList<string> addresses) =>
        [.. addresses.Where(a => System.Net.IPEndPoint.TryParse(a, out var end) && end.Port > 0)];

    /// <summary>
    /// Whether the iroh details form a usable group: a valid id, and a relay and token that are valid
    /// when present. A relay or token without an id is not usable.
    /// </summary>
    public static bool AreValid(string? id, string? relay, string? token) =>
        IsValidId(id) && (relay is null || IsValidRelay(relay)) && (token is null || IsValidToken(token));
}
