#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

BeforeAll {
    $testScript = "$PSScriptRoot\..\Scripts\Invoke configuration.ps1"
    $testStartScript = "$PSScriptRoot\..\Scripts\Invoke scripts.ps1"

    . "$PSScriptRoot\..\Common\RestoreInput.ps1"

    function Invoke-ScriptHC { param($Path, $Arguments) }
    function Test-ElevatedHC {}
}

Describe 'Configuration launcher' {
    BeforeEach {
        $testConfigurationFile = Join-Path $TestDrive 'Example.json'
        $document = @{
            SchemaVersion = 3
            Description   = 'Example computer'
            Settings      = @{ RunElevated = $false }
            Items         = @{ UserAccounts = @() }
        }
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        Mock Invoke-ScriptHC
        Mock Start-Process
        Mock Test-ElevatedHC { $false }
        Mock Read-Host { 'y' }
        Mock Out-GridView {
            [pscustomobject]@{ Path = $testConfigurationFile }
        }
        Mock Read-RestoreInputHC {
            throw 'The launcher must not collect input.'
        }
    }
    It 'passes only the action and file path to the main script' {
        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly -ParameterFilter {
            $Arguments.Action -eq 'RestoreSnapshot' -and
            $Arguments.ConfigurationFile -eq $testConfigurationFile -and
            $Arguments.Count -eq 2
        }
    }
    It 'selects a configuration from the picker' {
        $testParams = @{
            ConfigurationsFolder = $TestDrive
            StartScript          = $testStartScript
            SkipConfirmation     = $true
        }
        . $testScript @testParams

        Should -Invoke Out-GridView -Times 1 -Exactly
        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly
    }
    It 'does nothing when confirmation is declined' {
        Mock Read-Host { 'n' }

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It ('relaunches the selected file with an encoded command when ' +
        'elevation is requested') {
        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationsFolder = $TestDrive
            StartScript          = $testStartScript
            SkipConfirmation     = $true
        }
        . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $Verb -eq 'RunAs' -and
            [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            ).Contains($testConfigurationFile)
        }
        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It 'rejects version 1 files without running any child scripts' {
        '{"StartScript":{}}' |
            Set-Content -LiteralPath $testConfigurationFile

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        { . $testScript @testParams } | Should -Throw '*converter*'

        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It 'forwards the selected sections to the main script' {
        $document.Items.Software = @{
            Install = @(@{ ExecutablePath = 'missing.exe' })
        }
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
            Items             = 'UserAccounts'
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly -ParameterFilter {
            $Arguments.Items.Count -eq 1 -and
            $Arguments.Items[0] -eq 'UserAccounts'
        }
    }
    It ('forwards explicit runtime settings without editing the saved ' +
        'configuration') {
        $before = Get-Content -LiteralPath $testConfigurationFile -Raw

        $testParams = @{
            ConfigurationFile   = $testConfigurationFile
            StartScript         = $testStartScript
            SkipConfirmation    = $true
            RebootComputer      = $false
            RestartDelaySeconds = 120
            OpenReportInBrowser = $true
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly -ParameterFilter {
            $Arguments.ContainsKey('RebootComputer') -and
            $Arguments.RebootComputer -eq $false -and
            $Arguments.RestartDelaySeconds -eq 120 -and
            $Arguments.ContainsKey('OpenReportInBrowser') -and
            $Arguments.OpenReportInBrowser -eq $true
        }
        (Get-Content -LiteralPath $testConfigurationFile -Raw) |
            Should -BeExactly $before
    }
    It ('defers input and resolved-value validation until after ' +
        'elevation without passing answers') {
        $document.Settings.RunElevated = $true
        $document.Items.Software = @{
            Install = @(@{ ExecutablePath = '{{input:Installer path}}' })
        }
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $Verb -eq 'RunAs' -and
            $command.Contains($testConfigurationFile) -and
            $command -notmatch 'Installer path|password'
        }
        Should -Invoke Read-RestoreInputHC -Times 0 -Exactly
        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It ('reports a configuration problem before confirmation and ' +
        'elevation, also with placeholders') {
        $document.Settings.RunElevated = $true
        $document.Items.UserAccounts = @(
            @{ Name = 'Example'; Password = '{{password:Password}}' }
        )
        $document.Items.Software = @{
            Install = @(@{ ExecutablePath = 'Missing\setup.exe' })
        }
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
        }
        { . $testScript @testParams } |
            Should -Throw "*ExecutablePath: file 'Missing\setup.exe'*"

        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It ('passes placeholder configurations to the executor without ' +
        'collecting answers in the launcher') {
        $document.Items.Software = @{
            Install = @(@{ ExecutablePath = '{{input:Installer path}}' })
        }
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly -ParameterFilter {
            $Arguments.Count -eq 2
        }
        Should -Invoke Read-RestoreInputHC -Times 0 -Exactly
    }
    It 'preserves selection and runtime settings when relaunching elevated' {
        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile   = $testConfigurationFile
            StartScript         = $testStartScript
            SkipConfirmation    = $true
            Items               = 'UserAccounts'
            RebootComputer      = $true
            RestartDelaySeconds = 0
            OpenReportInBrowser = $false
        }
        . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $Verb -eq 'RunAs' -and
            $command.Contains("-Items @('UserAccounts')") -and
            $command.Contains('-RestartDelaySeconds 0') -and
            $command.Contains('-RebootComputer $true') -and
            $command.Contains('-OpenReportInBrowser $false')
        }
        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It ('asks for confirmation without -SkipConfirmation and stops on ' +
        'another answer than y') {
        Mock Read-Host { 'n' }

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
        }
        . $testScript @testParams

        Should -Invoke Read-Host -Times 1 -Exactly
        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It 'still accepts the old name -Confirm, for existing shortcuts' {
        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            Confirm           = $true
        }
        . $testScript @testParams

        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly
    }
    It 'waits for the elevated restore and passes on its exit code' {
        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8
        Mock Start-Process { [pscustomobject]@{ ExitCode = 1 } }
        $global:LASTEXITCODE = 0

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        $null = . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $Wait -and $PassThru
        }
        $global:LASTEXITCODE | Should -Be 1
    }
    It 'keeps an error of the elevated restore on screen until it is read' {
        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command -match '^try \{ .+ \} catch \{ .*Read-Host.*exit 1 \}; exit \$LASTEXITCODE$'
        }
    }
    It 'relaunches elevated with -SkipConfirmation' {
        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains(' -SkipConfirmation') -and
            -not $command.Contains(' -Confirm')
        }
    }
    It ('passes the answer-file path and unattended flag without asking ' +
        'for confirmation') {
        Mock Test-ElevatedHC { $true }

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            AnswerFile        = "Answers\kiosk's answers.json"
            Unattended        = $true
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly -ParameterFilter {
            $Arguments.Unattended -and
            $Arguments.AnswerFile -like "*\Answers\kiosk's answers.json"
        }
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Read-RestoreInputHC -Times 0 -Exactly
    }
    It ('passes only the quoted answer-file path through elevation, not ' +
        'file contents') {
        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            AnswerFile        = "Answers\kiosk's answers.json"
            SkipConfirmation  = $true
        }
        . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains("\Answers\kiosk''s answers.json'") -and
            $command.Contains(' -AnswerFile ')
        }
    }
    It ('keeps typographic single quotes in paths through elevation, so the ' +
        'command parses') {
        $curly = [string][char]0x2019
        $configurationFile = Join-Path (Split-Path $testConfigurationFile) (
            "O${curly}Brien.json"
        )
        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $configurationFile -Encoding UTF8
        $launched = [System.Collections.Generic.List[string]]::new()
        Mock Start-Process {
            $launched.Add([Text.Encoding]::Unicode.GetString(
                    [Convert]::FromBase64String($ArgumentList[-1])
                ))
        }

        $testParams = @{
            ConfigurationFile = $configurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        . $testScript @testParams

        $launched.Count | Should -Be 1
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput(
            $launched[0], [ref]$null, [ref]$errors
        )
        $errors.Count | Should -Be 0 -Because (
            "$($errors.Message -join '; ') in: $($launched[0])"
        )
        $elements = $ast.Find({
                $args[0] -is [Management.Automation.Language.CommandAst] -and
                $args[0].CommandElements.ParameterName -contains 'ConfigurationFile'
            }, $true).CommandElements
        $index = 0..($elements.Count - 2) | Where-Object {
            $elements[$_] -is [Management.Automation.Language.CommandParameterAst] -and
            $elements[$_].ParameterName -eq 'ConfigurationFile'
        }
        $elements[$index + 1].Value | Should -BeExactly $configurationFile
    }
    It ('passes the answer pipe of the wizard to the main script and ' +
        'through elevation') {
        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            AnswerPipe        = 'ComputerSnapshot-0123'
            SkipConfirmation  = $true
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly -ParameterFilter {
            $Arguments.AnswerPipe -eq 'ComputerSnapshot-0123'
        }

        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains(" -AnswerPipe 'ComputerSnapshot-0123'")
        }
    }
    It ('passes the unchecked installers to the main script and through ' +
        'elevation') {
        $testParams = @{
            ConfigurationFile   = $testConfigurationFile
            StartScript         = $testStartScript
            SkipSoftwareInstall = @(0, 2)
            SkipConfirmation    = $true
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly -ParameterFilter {
            ($Arguments.SkipSoftwareInstall -join ',') -eq '0,2'
        }

        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        . $testScript @testParams

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains(' -SkipSoftwareInstall @(0,2)')
        }
    }
    It 'never displays a picker or UAC prompt in unattended mode' {
        $testParams = @{
            StartScript = $testStartScript
            Unattended  = $true
        }
        { . $testScript @testParams } |
            Should -Throw '*requires ConfigurationFile*'

        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            Unattended        = $true
        }
        { . $testScript @testParams } |
            Should -Throw '*administrator rights*'

        Should -Invoke Out-GridView -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It ('refuses unattended without administrator rights, RunElevated ' +
        '<RunElevated>, before reading the configuration') -ForEach @(
        @{ RunElevated = $true }
        @{ RunElevated = $false }
    ) {
        $document.Settings.RunElevated = $RunElevated
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8
        Mock Read-ConfigurationHC {
            throw 'The configuration must not be read.'
        }

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            Unattended        = $true
        }
        {
            . $testScript @testParams
        } | Should -Throw 'Unattended restore requires administrator rights.*'

        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Invoke-ScriptHC -Times 0 -Exactly
    }
    It ('runs an elevation-requesting configuration unattended when ' +
        'already elevated') {
        $document.Settings.RunElevated = $true
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $testConfigurationFile -Encoding UTF8
        Mock Test-ElevatedHC { $true }

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            Unattended        = $true
        }
        . $testScript @testParams

        Should -Invoke Invoke-ScriptHC -Times 1 -Exactly -ParameterFilter {
            $Arguments.Unattended
        }
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It 'sets a failing exit code when the restore reports a failed section' {
        Mock Invoke-ScriptHC { [pscustomobject]@{ Success = $false } }
        $global:LASTEXITCODE = 0

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        $null = . $testScript @testParams

        $global:LASTEXITCODE | Should -Be 1
    }
    It 'leaves the exit code alone when every section succeeded' {
        Mock Invoke-ScriptHC { [pscustomobject]@{ Success = $true } }
        $global:LASTEXITCODE = 0

        $testParams = @{
            ConfigurationFile = $testConfigurationFile
            StartScript       = $testStartScript
            SkipConfirmation  = $true
        }
        $null = . $testScript @testParams

        $global:LASTEXITCODE | Should -Be 0
    }
}

Describe 'Exit code of the scripts run as a process' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -Path $folder -ItemType Directory
        $configurationFile = Join-Path $folder 'Example.json'
        # A folder that cannot be created, so the section fails
        $document = @{
            SchemaVersion = 3
            Settings      = @{
                RunElevated         = $false
                OpenReportInBrowser = $false
            }
            Items         = @{
                CreateFolders = @{ FolderPaths = @('C:\<>|invalid') }
            }
        }
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $configurationFile -Encoding UTF8
    }
    It 'exits with 1 when Invoke scripts restores a section that fails' {
        $null = powershell.exe -NoProfile -NonInteractive -File $testStartScript `
            -Action RestoreSnapshot -ConfigurationFile $configurationFile `
            -ReportsFolder (Join-Path $folder 'Log') 2>&1

        $LASTEXITCODE | Should -Be 1
    }
    It 'exits with 0 when Invoke scripts restores an empty section' {
        $document.Items.CreateFolders = @{ FolderPaths = @() }
        $document | ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $configurationFile -Encoding UTF8

        $null = powershell.exe -NoProfile -NonInteractive -File $testStartScript `
            -Action RestoreSnapshot -ConfigurationFile $configurationFile `
            -ReportsFolder (Join-Path $folder 'Log') 2>&1

        $LASTEXITCODE | Should -Be 0
    }
    It 'exits with 1 when Invoke configuration restores a section that fails' {
        $stub = Join-Path $folder 'Stub.ps1'
        'param($Action, $ConfigurationFile); [pscustomobject]@{ Success = $false }' |
            Set-Content -LiteralPath $stub

        $null = powershell.exe -NoProfile -NonInteractive -File $testScript `
            -ConfigurationFile $configurationFile -StartScript $stub `
            -SkipConfirmation 2>&1

        $LASTEXITCODE | Should -Be 1
    }
}