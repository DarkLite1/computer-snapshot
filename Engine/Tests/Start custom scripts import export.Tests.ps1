#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

$childContract = @{
    ScriptPath  = "$PSScriptRoot\..\Scripts\" +
        'Start custom scripts import export.ps1'
    Name        = 'Start custom scripts'
    EmptyExport = $true
}
. "$PSScriptRoot\Common\Child contract.ps1" @childContract

Describe 'Start custom scripts import' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\" +
            'Start custom scripts import export.ps1'
        $customRoot = Join-Path $TestDrive 'Usb'
        $null = New-Item -ItemType Directory -Force -Path (
            Join-Path $customRoot 'Files'
        )

        @'
param($Name = 'world')
Write-Output "Hello $Name"
Write-Host 'host line'
Write-Warning 'careful'
'@ | Set-Content -LiteralPath (Join-Path $customRoot 'Files\ok.ps1')

        @'
Write-Error 'something went wrong'
Write-Output 'kept going'
'@ | Set-Content -LiteralPath (Join-Path $customRoot 'Files\soft.ps1')

        @'
Write-Output 'before'
throw 'boom'
'@ | Set-Content -LiteralPath (Join-Path $customRoot 'Files\throws.ps1')

        @'
exit 3
'@ | Set-Content -LiteralPath (Join-Path $customRoot 'Files\exit.ps1')

        @'
Write-Output (Get-Location).Path
Set-Location $env:SystemRoot
'@ | Set-Content -LiteralPath (Join-Path $customRoot 'Files\where.ps1')

        @'
Write-Output 'started'
Start-Sleep -Seconds 60
Write-Output 'never reached'
'@ | Set-Content -LiteralPath (Join-Path $customRoot 'Files\slow.ps1')

        @'
cmd.exe /c exit 3
'@ | Set-Content -LiteralPath (Join-Path $customRoot 'Files\native.ps1')

        @'
param($comment)
Write-Output "comment=$comment"
'@ | Set-Content -LiteralPath (Join-Path $customRoot 'Files\comment.ps1')
    }
    It 'stops a script that takes longer than its time limit and reports it' {
        $data = @(
            [pscustomobject]@{
                Path           = 'Files\slow.ps1'
                # Seconds in minutes: the schema allows whole minutes
                TimeoutMinutes = 0.05
            }
            [pscustomobject]@{ Path = 'Files\ok.ps1' }
        )

        $stopwatch = [Diagnostics.Stopwatch]::StartNew()
        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $stopwatch.Elapsed.TotalSeconds | Should -BeLessThan 25
        $result[0].Errors | Should -Be @(
            "Script 'Files\slow.ps1' failed: the script did not finish " +
            'within 0.05 minute(s) and was stopped'
        )
        $result[0].Messages | Should -Contain 'Files\slow.ps1: started'
        $result[0].Messages | Should -Contain "Ran script 'Files\ok.ps1'"
    }
    It 'runs a script with a time limit longer than a wait can handle' {
        $data = @(
            [pscustomobject]@{
                Path           = 'Files\ok.ps1'
                TimeoutMinutes = 1000000000
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages | Should -Contain "Ran script 'Files\ok.ps1'"
    }
    It 'accepts exit codes of programs a script ran, not only exit statements' {
        $data = @(
            [pscustomobject]@{
                Path             = 'Files\native.ps1'
                SuccessExitCodes = @(0, 3)
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages |
            Should -Contain "Ran script 'Files\native.ps1' (exit code 3)"
    }
    It ('runs a script in the root folder and leaves the location of the ' +
        'caller alone') {
        $before = (Get-Location).Path
        $data = @([pscustomobject]@{ Path = 'Files\where.ps1' })

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages[0] | Should -Be "Files\where.ps1: $customRoot"
        (Get-Location).Path | Should -Be $before
    }
    It ('adds output, host lines and warnings to the report and passes ' +
        'arguments') {
        $data = @(
            [pscustomobject]@{
                Path      = 'Files\ok.ps1'
                Arguments = [pscustomobject]@{
                    Name    = 'Brecht'
                    Comment = 'ignored'
                }
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages | Should -Be @(
            'Files\ok.ps1: Hello Brecht'
            'Files\ok.ps1: host line'
            'Files\ok.ps1: WARNING: careful'
            "Ran script 'Files\ok.ps1'"
        )
    }
    It 'passes an argument named comment, only Comment is a comment' {
        $data = @(
            [pscustomobject]@{
                Path      = 'Files\comment.ps1'
                Arguments = [pscustomobject]@{ comment = 'x' }
            }
            [pscustomobject]@{
                Path      = 'Files\comment.ps1'
                Arguments = [pscustomobject]@{ Comment = 'y' }
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages | Should -Contain 'Files\comment.ps1: comment=x'
        $result[0].Messages | Should -Contain 'Files\comment.ps1: comment='
        $result[0].Messages | Should -Not -Contain 'Files\comment.ps1: comment=y'
    }
    It ('lets a script continue after a non-terminating error and reports ' +
        'the error') {
        $data = @([pscustomobject]@{ Path = 'Files\soft.ps1' })

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Messages | Should -Be @('Files\soft.ps1: kept going')
        $result[0].Errors | Should -Be @(
            "Script 'Files\soft.ps1' failed: something went wrong"
        )
    }
    It ('reports a throwing script, a non-zero exit code and a missing ' +
        'script, and still runs the others') {
        $data = @(
            [pscustomobject]@{ Path = 'Files\throws.ps1' }
            [pscustomobject]@{ Path = 'Files\exit.ps1' }
            [pscustomobject]@{ Path = 'Files\missing.ps1' }
            [pscustomobject]@{ Path = 'Files\ok.ps1' }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Errors[0] |
            Should -Be "Script 'Files\throws.ps1' failed: boom"
        $result[0].Errors[1] | Should -Be (
            "Script 'Files\exit.ps1' failed: the script ended with exit " +
            'code 3, success exit codes are 0'
        )
        $result[0].Errors[2] | Should -BeLike (
            "Script 'Files\missing.ps1' failed: the file '*missing.ps1' " +
            'does not exist'
        )
        $result[0].Messages | Should -Contain "Ran script 'Files\ok.ps1'"
        $result[0].Messages | Should -Contain 'Files\throws.ps1: before'
    }
    It ('accepts the exit codes listed in SuccessExitCodes, such as ' +
        'robocopy''s 1 to 7') {
        $data = @(
            [pscustomobject]@{
                Path             = 'Files\exit.ps1'
                SuccessExitCodes = @(0, 1, 2, 3, 4, 5, 6, 7)
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages |
            Should -Be @("Ran script 'Files\exit.ps1' (exit code 3)")
    }
    It 'still fails on an exit code that is not listed' {
        $data = @(
            [pscustomobject]@{
                Path             = 'Files\exit.ps1'
                SuccessExitCodes = @(0, 1)
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $customRoot
        )

        $result[0].Errors | Should -Be @(
            ("Script 'Files\exit.ps1' failed: the script ended with exit " +
                'code 3, success exit codes are 0, 1')
        )
    }
}