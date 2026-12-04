using Passthrough.Windows.Net;
using Xunit;

namespace Passthrough.Windows.Tests;

/// <summary>
/// Looking a shell up by its DNS-SD name, against Windows' own DNS-SD on this machine. Finding one needs a computer
/// that answers for its name on the network, which a test can't bring: what is checked here is that a lookup with
/// no answer ends, and that a name that can't be asked for isn't.
/// </summary>
public sealed class ShellFinderTests
{
    [Fact]
    public async Task ANameNobodyAdvertises_EndsWhenCancelled_OrWithNothing()
    {
        using var limit = new CancellationTokenSource(TimeSpan.FromMilliseconds(500));
        var looking = ShellFinder.Instance.FindAsync("pt-test-nobody-" + Guid.NewGuid().ToString("N")[..12], limit.Token);
        try { Assert.Empty(await looking.WaitAsync(TimeSpan.FromSeconds(10))); }
        catch (OperationCanceledException) { }
    }

    [Theory]
    [InlineData("")]
    [InlineData("two.labels")]
    [InlineData("back\\slash")]
    public async Task ANameThatCantBeOneLabel_IsNotLookedUp(string name) =>
        Assert.Empty(await ShellFinder.Instance.FindAsync(name, CancellationToken.None));
}
