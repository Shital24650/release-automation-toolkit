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
}
