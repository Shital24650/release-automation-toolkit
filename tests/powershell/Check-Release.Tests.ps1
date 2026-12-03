# HTTP calls are mocked, so these tests never use the public internet.
Describe "Invoke-ReleaseHealthCheck" {
    BeforeAll {
        # Pester 5 runs test blocks in an isolated scope; load the function in that scope.
        . (Join-Path $PSScriptRoot "../../powershell/check-release.ps1")
    }
    BeforeEach {
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
        New-Item -ItemType Directory -Path $script:tempRoot | Out-Null
        $script:config = Join-Path $script:tempRoot "services.json"
        @(@{ name = "unit"; url = "https://unit.test"; expectedStatus = 200; timeoutSeconds = 2 }) | ConvertTo-Json | Set-Content $script:config
    }
    AfterEach { Remove-Item -Recurse -Force $script:tempRoot -ErrorAction SilentlyContinue }

    It "writes reports and returns zero for the expected status" {
        Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 200 } }
        $code = Invoke-ReleaseHealthCheck -ConfigPath $script:config -OutputDir (Join-Path $script:tempRoot "reports")
        $code | Should -Be 0
        Test-Path (Join-Path $script:tempRoot "reports/report.json") | Should -BeTrue
        Test-Path (Join-Path $script:tempRoot "reports/report.csv") | Should -BeTrue
    }
    It "returns one when the response status is unexpected" {
        Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 500 } }
        $code = Invoke-ReleaseHealthCheck -ConfigPath $script:config -OutputDir (Join-Path $script:tempRoot "reports")
        $code | Should -Be 1
    }
    It "records a missing configuration as a failed result" {
        $code = Invoke-ReleaseHealthCheck -ConfigPath (Join-Path $script:tempRoot "missing.json") -OutputDir (Join-Path $script:tempRoot "reports")
        $code | Should -Be 1
        Test-Path (Join-Path $script:tempRoot "reports/report.json") | Should -BeTrue
    }
    It "uses status 200 and timeout 5 when a service only has a name and URL" {
        @{ name = "minimal"; url = "https://unit.test" } | ConvertTo-Json | Set-Content $script:config
        Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 200 } }

        $code = Invoke-ReleaseHealthCheck -ConfigPath $script:config -OutputDir (Join-Path $script:tempRoot "reports")

        $code | Should -Be 0
        Should -Invoke Invoke-WebRequest -Times 1 -ParameterFilter { $TimeoutSec -eq 5 }
        $report = Get-Content (Join-Path $script:tempRoot "reports/report.json") -Raw | ConvertFrom-Json
        $report.results[0].expected_status | Should -Be 200
    }
    It "treats a zero timeout as a configuration error" {
        @{ name = "invalid"; url = "https://unit.test"; timeoutSeconds = 0 } | ConvertTo-Json | Set-Content $script:config

        $code = Invoke-ReleaseHealthCheck -ConfigPath $script:config -OutputDir (Join-Path $script:tempRoot "reports")

        $code | Should -Be 1
        $report = Get-Content (Join-Path $script:tempRoot "reports/report.json") -Raw | ConvertFrom-Json
        $report.results[0].name | Should -Be "configuration"
    }

    It "rejects a service with no name before making a request" {
        @{ url = "https://unit.test" } | ConvertTo-Json | Set-Content $script:config
        Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 200 } }

        $code = Invoke-ReleaseHealthCheck -ConfigPath $script:config -OutputDir (Join-Path $script:tempRoot "reports")

        $code | Should -Be 1
        Should -Invoke Invoke-WebRequest -Times 0
        $report = Get-Content (Join-Path $script:tempRoot "reports/report.json") -Raw | ConvertFrom-Json
        $report.results[0].error | Should -BeLike "*Service #1 is missing required field 'name'*"
    }
    It "rejects a whitespace-only name before making a request" {
        @{ name = "   "; url = "https://unit.test" } | ConvertTo-Json | Set-Content $script:config
        Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 200 } }

        $code = Invoke-ReleaseHealthCheck -ConfigPath $script:config -OutputDir (Join-Path $script:tempRoot "reports")

        $code | Should -Be 1
        Should -Invoke Invoke-WebRequest -Times 0
        $report = Get-Content (Join-Path $script:tempRoot "reports/report.json") -Raw | ConvertFrom-Json
        $report.results[0].error | Should -BeLike "*Service #1 is missing required field 'name'*"
    }
    It "rejects a service with no URL before making a request" {
        @{ name = "unit" } | ConvertTo-Json | Set-Content $script:config
        Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 200 } }

        $code = Invoke-ReleaseHealthCheck -ConfigPath $script:config -OutputDir (Join-Path $script:tempRoot "reports")

        $code | Should -Be 1
        Should -Invoke Invoke-WebRequest -Times 0
        $report = Get-Content (Join-Path $script:tempRoot "reports/report.json") -Raw | ConvertFrom-Json
        $report.results[0].error | Should -BeLike "*Service #1 is missing required field 'url'*"
    }
    It "validates every entry before sending any request" {
        @(
            @{ name = "valid-first"; url = "https://unit.test" },
            @{ name = "   "; url = "https://unit.test" }
        ) | ConvertTo-Json | Set-Content $script:config
        Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 200 } }

        $code = Invoke-ReleaseHealthCheck -ConfigPath $script:config -OutputDir (Join-Path $script:tempRoot "reports")

        $code | Should -Be 1
        Should -Invoke Invoke-WebRequest -Times 0
    }
}
