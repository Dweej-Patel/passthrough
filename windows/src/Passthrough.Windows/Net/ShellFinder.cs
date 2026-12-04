using System.Collections.Concurrent;
using System.Net;
using System.Runtime.InteropServices;
using Passthrough.Core.Client;

namespace Passthrough.Windows.Net;

/// <summary>
/// Finds another computer's shell on the local network by the name it advertises
/// (<c>&lt;name&gt;._passthrough-sh._tcp.local</c>), through Windows' own DNS-SD (dnsapi.dll): the address and port it
/// has now, which the ones saved with its access no longer say once its router gave it another. Nothing is trusted
/// from the answer: the dial that follows still accepts only the pinned certificate.
/// </summary>
public sealed class ShellFinder : IShellFinder
{
    public static readonly ShellFinder Instance = new();

    private static readonly ConcurrentDictionary<long, TaskCompletionSource<IReadOnlyList<ShellEndpoint>>> Pending = new();
    private static readonly ResolveCallback Callback = OnResolved;
    private static long _next;

    public async Task<IReadOnlyList<ShellEndpoint>> FindAsync(string hostName, CancellationToken cancel)
    {
        // A name with a dot would be read as more labels, and Windows' rules for escaping one aren't written down.
        if (hostName.Length == 0 || hostName.Contains('.') || hostName.Contains('\\')) return [];
        var id = Interlocked.Increment(ref _next);
        var found = new TaskCompletionSource<IReadOnlyList<ShellEndpoint>>(TaskCreationOptions.RunContinuationsAsynchronously);
        Pending[id] = found;
        // Windows writes its handle for the query here; it stays put until the query is over.
        var handle = Marshal.AllocHGlobal(IntPtr.Size);
        Marshal.WriteIntPtr(handle, IntPtr.Zero);
        try
        {
            var request = new ResolveRequest
            {
                Version = 1, // DNS_QUERY_REQUEST_VERSION1
                InterfaceIndex = 0,
                QueryName = $"{hostName}.{DnsSd.ServiceType}",
                Callback = Marshal.GetFunctionPointerForDelegate(Callback),
                Context = (IntPtr)id,
            };
            if (DnsServiceResolve(ref request, handle) != DnsRequestPending)
            {
                Pending.TryRemove(id, out _);
                return [];
            }
            // Whoever takes the entry out ends the query: the answer, or this.
            using var stop = cancel.Register(() =>
            {
                if (!Pending.TryRemove(id, out var waiting)) return;
                DnsServiceResolveCancel(handle);
                waiting.TrySetCanceled(cancel);
            });
            return await found.Task.ConfigureAwait(false);
        }
        finally
        {
            Marshal.FreeHGlobal(handle);
        }
    }

    private static void OnResolved(uint status, IntPtr context, IntPtr instance)
    {
        try
        {
            // Not waited for any more (cancelled): only the answer's memory is left to give back.
            if (!Pending.TryRemove((long)context, out var waiting)) return;
            waiting.TrySetResult(status == 0 && instance != IntPtr.Zero ? Endpoints(Marshal.PtrToStructure<ServiceInstance>(instance)) : []);
        }
        finally
        {
            if (instance != IntPtr.Zero) DnsServiceFreeInstance(instance);
        }
    }

    /// <summary>The IPv4 address first, then the IPv6 one (with its interface when it is link-local), at the advertised port.</summary>
    private static IReadOnlyList<ShellEndpoint> Endpoints(ServiceInstance instance)
    {
        var list = new List<ShellEndpoint>();
        if (instance.Port == 0) return list;
        if (instance.Ip4 != IntPtr.Zero)
        {
            var v4 = new IPAddress(BitConverter.GetBytes(Marshal.ReadInt32(instance.Ip4)));
            if (!v4.Equals(IPAddress.Any)) list.Add(new ShellEndpoint(v4.ToString(), instance.Port));
        }
        if (instance.Ip6 != IntPtr.Zero)
        {
            var bytes = new byte[16];
            Marshal.Copy(instance.Ip6, bytes, 0, 16);
            var v6 = new IPAddress(bytes);
            if (v6.IsIPv6LinkLocal) v6 = instance.InterfaceIndex != 0 ? new IPAddress(bytes, instance.InterfaceIndex) : null;
            if (v6 is not null && !v6.Equals(IPAddress.IPv6Any)) list.Add(new ShellEndpoint(v6.ToString(), instance.Port));
        }
        return list;
    }

    private const uint DnsRequestPending = 9506;

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    private delegate void ResolveCallback(uint status, IntPtr context, IntPtr instance);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ResolveRequest
    {
        public uint Version;
        public uint InterfaceIndex;
        [MarshalAs(UnmanagedType.LPWStr)] public string QueryName;
        public IntPtr Callback;
        public IntPtr Context;
    }

    /// <summary>DNS_SERVICE_INSTANCE.</summary>
    [StructLayout(LayoutKind.Sequential)]
    private struct ServiceInstance
    {
        public IntPtr InstanceName, HostName, Ip4, Ip6;
        public ushort Port, Priority, Weight;
        public uint PropertyCount;
        public IntPtr Keys, Values;
        public uint InterfaceIndex;
    }

    [DllImport("dnsapi.dll")]
    private static extern uint DnsServiceResolve(ref ResolveRequest request, IntPtr cancel);

    [DllImport("dnsapi.dll")]
    private static extern uint DnsServiceResolveCancel(IntPtr cancel);

    [DllImport("dnsapi.dll")]
    private static extern void DnsServiceFreeInstance(IntPtr instance);
}
