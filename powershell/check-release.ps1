 <#
.SYNOPSIS
Checks service health endpoints before a release.
.DESCRIPTION
Reads services.json, checks each endpoint, and writes JSON, CSV, and log output.
.PARAMETER ConfigPath
Path to the JSON file containing service definitions.
.PARAMETER OutputDir
Directory where report.json and report.csv are written.
.EXAMPLE
./powershell/check-release.ps1 -ConfigPath ./services.json -OutputDir ./reports
#>
param(
    [string]$ConfigPath = "services.json",
    [string]$OutputDir = "reports"
)

function Invoke-ReleaseHealthCheck {
    [CmdletBinding()]
    param(
        [string]$ConfigPath = "services.json",
        [string]$OutputDir = "reports"
    )
    $resolvedOutput = [System.IO.Path]::GetFullPath($OutputDir)
    $logDir = Join-Path (Split-Path $resolvedOutput -Parent) "logs"
    if ((Split-Path $resolvedOutput -Leaf) -ne "reports") { $logDir = Join-Path $resolvedOutput "logs" }
    New-Item -ItemType Directory -Force -Path $resolvedOutput, $logDir | Out-Null
    $logPath = Join-Path $logDir "release-check.log"
    $results = @()

    try {
        # Parse and validate every entry before making the first HTTP request.
        $services = Get-Content -Raw -Path $ConfigPath -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $services -or @($services).Count -eq 0) { throw "Configuration contains no services." }

        $validatedServices = @()
        $index = 0
        foreach ($service in @($services)) {
            $index++
            if ($null -eq $service) { throw "Service #$index must be a JSON object." }

            $nameProperty = $service.PSObject.Properties["name"]
            if ($null -eq $nameProperty -or $nameProperty.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($nameProperty.Value)) {
                throw "Service #$index is missing required field 'name'"
            }

            $urlProperty = $service.PSObject.Properties["url"]
            if ($null -eq $urlProperty -or $urlProperty.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($urlProperty.Value)) {
                throw "Service #$index is missing required field 'url'"
            }

            $timeoutSeconds = 5
            $timeoutProperty = $service.PSObject.Properties["timeoutSeconds"]
            if ($null -ne $timeoutProperty) { $timeoutSeconds = [int]$timeoutProperty.Value }
            if ($timeoutSeconds -le 0) {
                throw "timeoutSeconds must be greater than zero for service '$($nameProperty.Value)'."
            }

            $expectedStatus = 200
            $statusProperty = $service.PSObject.Properties["expectedStatus"]
            if ($null -ne $statusProperty) { $expectedStatus = [int]$statusProperty.Value }

            $validatedServices += [PSCustomObject]@{
                name = $nameProperty.Value
                url = $urlProperty.Value
                timeoutSeconds = $timeoutSeconds
                expectedStatus = $expectedStatus
            }
        }

        $results = @($validatedServices | ForEach-Object {
            $service = $_
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $actualStatus = $null
            $errorMessage = ""
            try {
                # SkipHttpErrorCheck preserves HTTP 500 for comparison with expectedStatus.
                $response = Invoke-WebRequest -Uri $service.url -Method Get -TimeoutSec $service.timeoutSeconds -SkipHttpErrorCheck -ErrorAction Stop
                $actualStatus = [int]$response.StatusCode
            }
            catch { $errorMessage = $_.Exception.Message }
            finally { $watch.Stop() }

            $passed = ($null -ne $actualStatus -and $actualStatus -eq $service.expectedStatus -and [string]::IsNullOrWhiteSpace($errorMessage))
            if ($null -ne $actualStatus -and $actualStatus -ne $service.expectedStatus) {
                $errorMessage = "Expected HTTP $($service.expectedStatus), received HTTP $actualStatus."
            }
            [PSCustomObject]@{
                name = $service.name
                url = $service.url
                expected_status = $service.expectedStatus
                actual_status = $actualStatus
                response_time_ms = [math]::Round($watch.Elapsed.TotalMilliseconds, 2)
                passed = $passed
                error = $errorMessage
            }
        })
    }
    catch {
        # Missing, malformed, or invalid configuration becomes a failed row.
        $results = @([PSCustomObject]@{
            name = "configuration"; url = $ConfigPath; expected_status = 0
            actual_status = $null; response_time_ms = 0; passed = $false
            error = "Configuration error: $($_.Exception.Message)"
        })
    }

    $passedCount = @($results | Where-Object { $_.passed }).Count
    $failedCount = @($results | Where-Object { -not $_.passed }).Count
    $report = [PSCustomObject]@{ timestamp = [DateTime]::UtcNow.ToString("o"); passed = $passedCount; failed = $failedCount; results = $results }
    $report | ConvertTo-Json -Depth 6 | Set-Content -Encoding utf8 (Join-Path $resolvedOutput "report.json")
    $results | Export-Csv -NoTypeInformation -Encoding utf8 (Join-Path $resolvedOutput "report.csv")
    $results | ForEach-Object {
        $line = "{0} name={1} passed={2} status={3} response_ms={4} error={5}" -f [DateTime]::UtcNow.ToString("o"), $_.name, $_.passed, $_.actual_status, $_.response_time_ms, $_.error
        Add-Content -Path $logPath -Value $line
    }
    $results | Select-Object name, expected_status, actual_status, response_time_ms, passed | Format-Table -AutoSize | Out-Host
    Write-Host "Summary: $passedCount passed, $failedCount failed"
    Write-Host "Reports: $resolvedOutput/report.json and $resolvedOutput/report.csv"
    if ($failedCount -gt 0) { return 1 }
    return 0
}
if ($MyInvocation.InvocationName -ne '.') {
    $exitCode = Invoke-ReleaseHealthCheck -ConfigPath $ConfigPath -OutputDir $OutputDir
    exit $exitCode
}
