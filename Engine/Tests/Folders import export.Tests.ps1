#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

$childContract = @{
    ScriptPath  = "$PSScriptRoot\..\Scripts\Folders import export.ps1"
    Name        = 'Folders'
    EmptyExport = $true
}
. "$PSScriptRoot\Common\Child contract.ps1" @childContract

Describe 'Folders import' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\Folders import export.ps1"
    }
    It 'creates folders with characters the old path check rejected' {
        $paths = @(
            (Join-Path $TestDrive 'Program Files (x86)\Vendor\Logs')
            (Join-Path $TestDrive 'R&D')
            (Join-Path $TestDrive "Caf$([char]0xE9)")
        )

        $data = [pscustomobject]@{ FolderPaths = $paths }
        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        foreach ($path in $paths) { $path | Should -Exist }
    }
    It 'reports an existing folder as a message' {
        $path = Join-Path $TestDrive 'Existing'
        $null = New-Item -Path $path -ItemType Directory

        $data = [pscustomobject]@{ FolderPaths = @($path) }
        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Messages | Should -Be @("Folder '$path' already exists")
    }
    It 'reports invalid paths and still creates the other folders' {
        $good = Join-Path $TestDrive 'Good'
        $data = [pscustomobject]@{
            FolderPaths = @(
                'relative\folder', (Join-Path $TestDrive 'bad?name'), $good, ''
            )
        }

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors.Count | Should -Be 3
        $result[0].Errors[0] | Should -BeLike (
            "Failed to create folder 'relative\folder': not a full path*"
        )
        $result[0].Errors[1] | Should -BeLike '*cannot contain*'
        $result[0].Errors[2] |
            Should -BeLike "Failed to create folder '': the path is empty"
        $result[0].Messages | Should -Be @("Created folder '$good'")
        $good | Should -Exist
        'relative' | Should -Not -Exist
    }
    It 'does not report a missing FolderPaths or a null item as a folder' {
        $good = Join-Path $TestDrive 'NullSafe'
        $withoutPaths = [pscustomobject]@{ Other = 'value' }
        $withNull = [pscustomobject]@{ FolderPaths = @($null, $good) }

        $first = @(
            & $scriptPath -Action Import -Data $withoutPaths `
                -RootFolder $TestDrive
        )
        $second = @(
            & $scriptPath -Action Import -Data $withNull -RootFolder $TestDrive
        )

        $first[0].Errors.Count |
            Should -Be 0 -Because ($first[0].Errors -join '; ')
        $second[0].Errors.Count |
            Should -Be 0 -Because ($second[0].Errors -join '; ')
        $second[0].Messages | Should -Be @("Created folder '$good'")
    }
    It 'expands environment variables and reports unknown ones' {
        $env:COMPUTER_SNAPSHOT_TEST = $TestDrive
        try {
            $data = [pscustomobject]@{
                FolderPaths = @(
                    '%COMPUTER_SNAPSHOT_TEST%\Expanded'
                    '%COMPUTER_SNAPSHOT_UNKNOWN%\Logs'
                )
            }
            $result = @(
                & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
            )
        }
        finally { Remove-Item Env:\COMPUTER_SNAPSHOT_TEST }

        Join-Path $TestDrive 'Expanded' | Should -Exist
        $result[0].Messages | Should -Be @(
            ("Created folder '%COMPUTER_SNAPSHOT_TEST%\Expanded' " +
                "('$(Join-Path $TestDrive 'Expanded')')")
        )
        $result[0].Errors | Should -Be @(
            ("Failed to create folder '%COMPUTER_SNAPSHOT_UNKNOWN%\Logs': " +
                "unknown environment variable '%COMPUTER_SNAPSHOT_UNKNOWN%'")
        )
    }
}