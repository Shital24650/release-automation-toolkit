using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace ReleaseCheck;

// These records match the fields in services.json and the generated report.
public record ServiceConfig(string? Name, string? Url, int ExpectedStatus = 200, int TimeoutSeconds = 5);
public record CheckResult(string Name, string Url, int ExpectedStatus, int? ActualStatus,
    double ResponseTimeMs, bool Passed, string Error);

public static class ReleaseChecker
{
    public static async Task<int> RunAsync(string configPath, string outputDir, HttpClient client)
    {
        Directory.CreateDirectory(outputDir);
        var parent = Directory.GetParent(Path.GetFullPath(outputDir))?.FullName ?? Directory.GetCurrentDirectory();
        var logDir = Path.GetFileName(Path.GetFullPath(outputDir)) == "reports"
            ? Path.Combine(parent, "logs") : Path.Combine(outputDir, "logs");
        Directory.CreateDirectory(logDir);

        var results = new List<CheckResult>();
        try
        {
            // Read the shared JSON file. Invalid or missing configuration is handled below.
            var json = await File.ReadAllTextAsync(configPath);
            var services = JsonSerializer.Deserialize<List<ServiceConfig>>(json,
                new JsonSerializerOptions { PropertyNameCaseInsensitive = true });
            if (services is null || services.Count == 0)
                throw new JsonException("Configuration contains no services.");

            // Validate every entry before making any network request.
            for (var index = 0; index < services.Count; index++)
            {
                var service = services[index];
                if (service is null || string.IsNullOrWhiteSpace(service.Name))
                    throw new JsonException($"Service #{index + 1} is missing required field 'name'.");
                if (string.IsNullOrWhiteSpace(service.Url))
                    throw new JsonException($"Service #{index + 1} is missing required field 'url'.");
                if (service.TimeoutSeconds <= 0)
                    throw new JsonException($"Service #{index + 1} must have timeoutSeconds greater than zero.");
            }

            foreach (var service in services)
            {
                var timer = Stopwatch.StartNew();
                int? actualStatus = null;
                var error = "";
                try
                {
                    // A separate cancellation token enforces the timeout for this service.
                    using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(service.TimeoutSeconds));
                    using var request = new HttpRequestMessage(HttpMethod.Get, service.Url!);
                    using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
                    actualStatus = (int)response.StatusCode;
                }
                catch (OperationCanceledException)
                {
                    error = $"Request timed out after {service.TimeoutSeconds} seconds.";
                }
                catch (Exception ex)
                {
                    error = ex.Message;
                }
                finally
                {
                    timer.Stop();
                }

                var passed = actualStatus == service.ExpectedStatus && string.IsNullOrEmpty(error);
                if (actualStatus.HasValue && actualStatus.Value != service.ExpectedStatus)
                    error = $"Expected HTTP {service.ExpectedStatus}, received HTTP {actualStatus}.";
                results.Add(new CheckResult(service.Name!, service.Url!, service.ExpectedStatus,
                    actualStatus, Math.Round(timer.Elapsed.TotalMilliseconds, 2), passed, error));
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or FormatException)
        {
            // A configuration problem is represented as a failed result so reports are still written.
            results.Add(new CheckResult("configuration", configPath, 0, null, 0, false,
                $"Configuration error: {ex.Message}"));
        }

        // This single LINQ query creates the pass/fail summary used by the report and console.
        var summary = results.GroupBy(item => item.Passed)
            .ToDictionary(group => group.Key, group => group.Count());
        var passedCount = summary.GetValueOrDefault(true);
        var failedCount = summary.GetValueOrDefault(false);
        var report = new
        {
            timestamp = DateTimeOffset.UtcNow,
            passed = passedCount,
            failed = failedCount,
            results
        };

        var options = new JsonSerializerOptions { WriteIndented = true };
        await File.WriteAllTextAsync(Path.Combine(outputDir, "report.json"),
            JsonSerializer.Serialize(report, options));
        var csv = new StringBuilder("Name,Url,ExpectedStatus,ActualStatus,ResponseTimeMs,Passed,Error\n");
        foreach (var item in results)
        {
            // Quote text fields so commas in URLs or error messages do not break the CSV.
            csv.AppendLine(string.Join(",", Csv(item.Name), Csv(item.Url), item.ExpectedStatus,
                item.ActualStatus?.ToString() ?? "", item.ResponseTimeMs, item.Passed, Csv(item.Error)));
        }
        await File.WriteAllTextAsync(Path.Combine(outputDir, "report.csv"), csv.ToString());

        var logPath = Path.Combine(logDir, "release-check.log");
        foreach (var item in results)
        {
            var line = $"{DateTimeOffset.UtcNow:O} name={item.Name} passed={item.Passed} " +
                $"status={item.ActualStatus?.ToString() ?? "N/A"} response_ms={item.ResponseTimeMs:F2} error={item.Error}";
            await File.AppendAllTextAsync(logPath, line + Environment.NewLine);
        }

        Console.WriteLine($"{"SERVICE",-22} {"EXPECTED",-10} {"ACTUAL",-10} {"TIME (ms)",-12} RESULT");
        Console.WriteLine(new string('-', 72));
        foreach (var item in results)
        {
            Console.WriteLine($"{item.Name,-22} {item.ExpectedStatus,-10} {item.ActualStatus?.ToString() ?? "N/A",-10} {item.ResponseTimeMs,-12:F2} {(item.Passed ? "PASS" : "FAIL")}");
            if (!string.IsNullOrWhiteSpace(item.Error)) Console.WriteLine($"  Detail: {item.Error}");
        }
        Console.WriteLine($"\nSummary: {passedCount} passed, {failedCount} failed");
        Console.WriteLine($"Reports: {Path.Combine(outputDir, "report.json")} and {Path.Combine(outputDir, "report.csv")}");
        return failedCount > 0 ? 1 : 0;
    }

    // Null values are written as empty CSV fields instead of causing a second error.
    private static string Csv(string? value)
    {
        var escaped = (value ?? string.Empty).Replace('"'.ToString(), new string('"', 2));
        return '"' + escaped + '"';
    }
}

public class Program
{
    public static async Task<int> Main(string[] args)
    {
        var configPath = args.Length > 0 ? args[0] : "services.json";
        var outputDir = args.Length > 1 ? args[1] : "reports";
        using var client = new HttpClient();
        return await ReleaseChecker.RunAsync(configPath, outputDir, client);
    }
}
