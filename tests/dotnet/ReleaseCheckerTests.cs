using System.Net;
using ReleaseCheck;
using Xunit;
using System.Text.Json;

public class FakeHandler(HttpStatusCode status) : HttpMessageHandler
{
    public int RequestCount { get; private set; }

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
    {
        RequestCount++;
        return Task.FromResult(new HttpResponseMessage(status));
    }
}

public class ReleaseCheckerTests
{
    [Fact]
    public async Task ExpectedStatusWritesReportsAndPasses()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString());
        Directory.CreateDirectory(root);
        var config = Path.Combine(root, "services.json");
        await File.WriteAllTextAsync(config, """[{"name":"demo","url":"https://unit.test","expectedStatus":200,"timeoutSeconds":2}]""");
        using var client = new HttpClient(new FakeHandler(HttpStatusCode.OK));
        var code = await ReleaseChecker.RunAsync(config, Path.Combine(root, "reports"), client);
        Assert.Equal(0, code);
        Assert.True(File.Exists(Path.Combine(root, "reports", "report.json")));
        Assert.True(File.Exists(Path.Combine(root, "reports", "report.csv")));
        Assert.True(File.Exists(Path.Combine(root, "logs", "release-check.log")));
        Directory.Delete(root, true);
    }

    [Fact]
    public async Task UnexpectedStatusFails()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString());
        Directory.CreateDirectory(root);
        var config = Path.Combine(root, "services.json");
        await File.WriteAllTextAsync(config, """[{"name":"demo","url":"https://unit.test","expectedStatus":200}]""");
        using var client = new HttpClient(new FakeHandler(HttpStatusCode.InternalServerError));
        var code = await ReleaseChecker.RunAsync(config, Path.Combine(root, "reports"), client);
        Assert.Equal(1, code);
        Directory.Delete(root, true);
    }

    [Fact]
    public async Task MissingConfigurationReturnsFailureWithoutThrowing()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString());
        using var client = new HttpClient(new FakeHandler(HttpStatusCode.OK));
        var code = await ReleaseChecker.RunAsync(Path.Combine(root, "missing.json"), Path.Combine(root, "reports"), client);
        Assert.Equal(1, code);
        Assert.True(File.Exists(Path.Combine(root, "reports", "report.json")));
        Directory.Delete(root, true);
    }

    [Fact]
    public async Task MissingServiceNameIsAConfigurationFailure()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString());
        Directory.CreateDirectory(root);
        var config = Path.Combine(root, "services.json");
        await File.WriteAllTextAsync(config, """[{"url":"https://unit.test"}]""");
        using var client = new HttpClient(new FakeHandler(HttpStatusCode.OK));

        var code = await ReleaseChecker.RunAsync(config, Path.Combine(root, "reports"), client);

        Assert.Equal(1, code);
        var report = await File.ReadAllTextAsync(Path.Combine(root, "reports", "report.json"));
        Assert.Contains("configuration", report);
        Assert.Contains("Configuration error:", report);
        Directory.Delete(root, true);
    }

    [Fact]
    public async Task ZeroTimeoutIsAConfigurationFailure()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString());
        Directory.CreateDirectory(root);
        var config = Path.Combine(root, "services.json");
        await File.WriteAllTextAsync(config, """[{"name":"demo","url":"https://unit.test","timeoutSeconds":0}]""");
        using var client = new HttpClient(new FakeHandler(HttpStatusCode.OK));

        var code = await ReleaseChecker.RunAsync(config, Path.Combine(root, "reports"), client);

        Assert.Equal(1, code);
        var report = await File.ReadAllTextAsync(Path.Combine(root, "reports", "report.json"));
        Assert.Contains("timeoutSeconds greater than zero", report);
        Directory.Delete(root, true);
    }

    [Fact]
    public async Task BlankUrlIsAConfigurationFailureBeforeAnyRequest()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString());
        Directory.CreateDirectory(root);
        var config = Path.Combine(root, "services.json");
        await File.WriteAllTextAsync(config, """[{"name":"demo","url":"   "}]""");
        var handler = new FakeHandler(HttpStatusCode.OK);
        using var client = new HttpClient(handler);

        var code = await ReleaseChecker.RunAsync(config, Path.Combine(root, "reports"), client);

        Assert.Equal(1, code);
        Assert.Equal(0, handler.RequestCount);
        var report = await File.ReadAllTextAsync(Path.Combine(root, "reports", "report.json"));
        var error = JsonDocument.Parse(report).RootElement.GetProperty("results")[0].GetProperty("error").GetString();
        Assert.Contains("Service #1 is missing required field 'url'", error);
        Directory.Delete(root, true);
    }

    [Fact]
    public async Task WhitespaceOnlyNameIsAConfigurationFailureBeforeAnyRequest()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString());
        Directory.CreateDirectory(root);
        var config = Path.Combine(root, "services.json");
        await File.WriteAllTextAsync(config, """[{"name":"   ","url":"https://unit.test"}]""");
        var handler = new FakeHandler(HttpStatusCode.OK);
        using var client = new HttpClient(handler);

        var code = await ReleaseChecker.RunAsync(config, Path.Combine(root, "reports"), client);

        Assert.Equal(1, code);
        Assert.Equal(0, handler.RequestCount);
        var report = await File.ReadAllTextAsync(Path.Combine(root, "reports", "report.json"));
        var error = JsonDocument.Parse(report).RootElement.GetProperty("results")[0].GetProperty("error").GetString();
        Assert.Contains("Service #1 is missing required field 'name'", error);
        Directory.Delete(root, true);
    }
}
