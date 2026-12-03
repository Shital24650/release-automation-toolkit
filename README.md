# Release Automation Toolkit

A small pre-release health gate implemented in PowerShell 7+, C# (.NET 8), and Python. All versions read the same `services.json`, check each URL, measure response time, and write JSON, CSV, and timestamped log output.

This is a learning/demo tool. It does not deploy software, change infrastructure, or perform an automatic rollback.

## What it does

1. Loads service names, health URLs, expected HTTP status codes, and timeouts.
2. Sends one HTTP GET request to each URL.
3. Records actual status, elapsed time, pass/fail, and any error.
4. Writes `reports/report.json` and `reports/report.csv`.
5. Appends timestamped results to `logs/release-check.log`.
6. Returns exit code `1` if any check fails, otherwise `0`.

Network errors, timeouts, missing files, and malformed JSON become failed results rather than unhandled crashes.

## Project layout

```text
.
├── services.json
├── powershell/check-release.ps1
├── dotnet/ReleaseCheck/
│   ├── Program.cs
│   └── ReleaseCheck.csproj
├── python/
│   ├── check_release.py
│   └── requirements.txt
├── tests/
│   ├── powershell/
│   ├── dotnet/
│   └── python/
├── Dockerfile
├── .github/workflows/ci.yml
├── .gitignore
└── README.md
```

Generated `reports/` and `logs/` folders are ignored by Git.

## Configuration

The sample file contains four entries:

| Service | URL | Expected | Purpose |
|---|---|---:|---|
| httpbin-healthy | https://httpbin.org/status/200 | 200 | Expected success |
| httpbin-unhealthy | https://httpbin.org/status/500 | 200 | Unexpected HTTP status |
| example-homepage | https://example.com | 200 | Public homepage |
| invalid-host | https://this-host-does-not-exist.invalid/health | 200 | DNS/connection failure |

Each entry must include `name` and `url`; both values must be non-empty strings and cannot be null, empty, or whitespace-only. If omitted, `expectedStatus` defaults to `200` and `timeoutSeconds` defaults to `5`. A timeout of zero or less is rejected as a configuration error. Missing required fields and invalid configuration are reported as failed configuration results. The invalid domain is intentional and demonstrates a failed connection. Use only endpoints you are authorized to check.

## Requirements

- Python 3.10+ (checker uses the standard library; pytest is needed for tests).
- PowerShell 7+ (Pester is needed for tests).
- .NET 8 SDK.
- Docker Engine/Desktop for the container workflow.
- Internet access is needed to run the sample URLs, not for mocked unit tests.

## Run the Python version

From the repository root:

```bash
python python/check_release.py
python python/check_release.py --config services.json --output-dir reports
```

On Windows, use `py` if that is the Python launcher installed on your machine:

```powershell
py python/check_release.py
```

## Run the PowerShell version

From the repository root:

```powershell
pwsh -File ./powershell/check-release.ps1 -ConfigPath ./services.json -OutputDir ./reports
```

Run this in PowerShell 7 on Windows or Linux. `Invoke-WebRequest -SkipHttpErrorCheck` preserves HTTP error status codes such as 500 so they can be compared with the expected status.

## Run the .NET 8 version

From the repository root:

```bash
dotnet run --project dotnet/ReleaseCheck/ReleaseCheck.csproj -- services.json reports
```

The first argument is the config path and the second is the output directory. Both default to `services.json` and `reports`.

## Run tests

All tests mock HTTP and do not call public URLs.

### Python / pytest

```bash
python -m pip install pytest
python -m pytest tests/python -v
```

### PowerShell / Pester

Install Pester once:

```powershell
Install-Module Pester -Scope CurrentUser -Force
```

Then run:

```powershell
Invoke-Pester -Path ./tests/powershell -CI
```

### C# / xUnit

```bash
dotnet test tests/dotnet/ReleaseCheck.Tests.csproj --configuration Release
```

## Run in Docker

The Dockerfile is multi-stage: the .NET SDK builds the app, and the smaller .NET runtime image runs it.

Build:

```bash
docker build -t release-health-check .
```

Run from the repository root. The sample intentionally contains failing checks, so exit code 1 is expected:

```bash
mkdir -p reports logs
docker run --rm \
  -v "$PWD/reports:/app/reports" \
  -v "$PWD/logs:/app/logs" \
  release-health-check
```

On PowerShell:

```powershell
New-Item -ItemType Directory -Force reports, logs | Out-Null
docker run --rm -v "${PWD}/reports:/app/reports" -v "${PWD}/logs:/app/logs" release-health-check
```

The mounted folders preserve reports and logs on the host. To use another config, mount it at `/app/services.json`.

## Sample output

Response times and network error text vary by machine and run. A typical output looks like this:

```text
SERVICE                EXPECTED   ACTUAL     TIME (ms)    RESULT
------------------------------------------------------------------------
httpbin-healthy        200        200        180.42       PASS
httpbin-unhealthy      200        500        165.31       FAIL
example-homepage       200        200        240.18       PASS
invalid-host           200        N/A        32.70        FAIL
  Detail: Name or service not known

Summary: 2 passed, 2 failed
Reports: reports/report.json and reports/report.csv
```

The values above are illustrative, not measured benchmark results. The command returns exit code `1` for this sample because two checks are expected to fail. A configuration in which every service returns its expected status returns `0`.

## How this maps to release and change management

- **Pre-release gate:** Run the checks before approving or progressing a release. A non-zero exit code can block a later CI/CD job.
- **Rollback decision signal:** A failed post-deployment health check can be one signal for an operator to investigate or consider rollback. This tool does not decide or execute a rollback.
- **Audit log:** Each check appends a UTC timestamp, service name, result, status, response time, and error to `logs/release-check.log`. Retain the log with the release/change record according to your team's policy.
- **CI automation:** GitHub Actions runs all three test suites, builds the Docker image, runs the sample .NET check, and uploads the reports and log as an artifact.
- **Security:** No credentials or secrets are stored in source code. The sample URLs are public. For authenticated internal services, use approved network access and a secure secret store; do not place tokens directly in `services.json`.

## Design decisions

- **One shared config:** Every language reads the same JSON so service definitions stay consistent.
- **Explicit expected status:** A check passes only when the actual HTTP status matches `expectedStatus`. HTTP 500 is recorded as a response with status 500, not hidden as a generic connection error.
- **Errors become report rows:** Timeouts, DNS/connection problems, and configuration errors produce failed results while allowing reports to be written.
- **Small dependencies:** Python uses its standard library. .NET uses built-in HTTP and JSON APIs. PowerShell uses built-in web and JSON cmdlets. Test frameworks are used only for tests.
- **Separate report formats:** JSON supports automation, CSV is easy to inspect, and the append-only text log provides a simple run history.
- **No automatic rollback:** Health checks provide evidence for a release decision; they are not a complete deployment or rollback controller.

## Exit codes

| Code | Meaning |
|---:|---|
| 0 | Every configured service returned its expected status |
| 1 | At least one service failed or configuration could not be loaded |
