#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }
BeforeAll {
    . "$PSScriptRoot\..\Scripts\Invoke GUI.ps1" -NoShow
    . "$PSScriptRoot\..\Common\RestoreInput.ps1"
}

Describe 'Answer grid password masking' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing

        function Invoke-CellFormattingHC {
            param($Grid, [int]$Column, [int]$Row, $Value)
            $style = New-Object Windows.Forms.DataGridViewCellStyle
            $eventArgs = New-Object Windows.Forms.DataGridViewCellFormattingEventArgs @(
                $Column, $Row, $Value, [string], $style
            )
            $flags = [Reflection.BindingFlags]'Instance,NonPublic'
            $method = $Grid.GetType().GetMethod(
                'OnCellFormatting', $flags, $null,
                [Type[]]@([Windows.Forms.DataGridViewCellFormattingEventArgs]),
                $null
            )
            $method.Invoke($Grid, [object[]]@($eventArgs.PSObject.BaseObject))
            $eventArgs
        }
    }
    BeforeEach {
        $question = [pscustomobject]@{
            Section       = 'User accounts'
            Description   = 'Password'
            Placeholder   = '{{password:Password}}'
            Kind          = 'password'
            Path          = 'Items.UserAccounts[0].Password'
            OtherSections = @()
            Rule          = [pscustomobject]@{ Values = @() }
        }
        $grid = New-RestoreAnswerGridHC -Questions @($question) -Software @() -Values @{
            '{{password:Password}}' = 'Typed-secret!42'
        }
    }
    AfterEach { $grid.Dispose() }
    It 'masks the answer of a password' {
        $row = $grid.Rows.Count - 1
        $result = Invoke-CellFormattingHC $grid 1 $row 'Typed-secret!42'

        $result.Value | Should -Be ([string]([char]0x25CF) * 8)
    }
    It 'does not mask the Answer column header when the last row is a password' {
        $result = Invoke-CellFormattingHC $grid 1 -1 'Answer'

        $result.Value | Should -Be 'Answer'
        $result.FormattingApplied | Should -BeFalse
    }
    It 'disposes the fonts it created together with the grid' {
        $fonts = @($grid.Tag.Fonts)

        $fonts.Count | Should -Be 2
        $grid.Dispose()

        foreach ($font in $fonts) {
            { $font.GetHeight() } | Should -Throw
        }
    }
}

Describe 'Answer file listing' {
    It 'lists the readable answer files when a subfolder cannot be read' {
        $root = Join-Path $TestDrive 'listing'
        $locked = "$root\Answers\Locked"
        $null = New-Item -Path "$root\Answers\Open", $locked -ItemType Directory
        '{"Answers":{}}' | Set-Content -LiteralPath "$root\Answers\Open\A.json"
        '{"Answers":{}}' | Set-Content -LiteralPath "$locked\B.json"
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $deny = New-Object Security.AccessControl.FileSystemAccessRule @(
            $user, 'ListDirectory', 'Deny'
        )
        $acl = Get-Acl -LiteralPath $locked
        $acl.AddAccessRule($deny)
        Set-Acl -LiteralPath $locked -AclObject $acl

        Mock Write-Warning
        try {
            $entries = @(
                Get-RestoreAnswerFileEntriesHC -RootFolder $root -Questions @()
            )
        }
        finally {
            $acl.RemoveAccessRule($deny) | Out-Null
            Set-Acl -LiteralPath $locked -AclObject $acl
        }

        $entries.Path | Should -Be @('Open\A.json')
        Should -Invoke Write-Warning -Times 1 -Exactly
    }
}

Describe 'Answer grid installers' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
    }
    It 'lists the installers under Software, before the questions of later sections' {
        $labels = Get-SnapshotSectionLabelsHC
        $newQuestion = {
            param($Key, $Name)
            [pscustomobject]@{
                Section       = $labels[$Key][0]
                Description   = $Name
                Placeholder   = "{{input:$Name}}"
                Kind          = 'input'
                Path          = "Items.$Key[0].$Name"
                OtherSections = @()
                Rule          = [pscustomobject]@{ Values = @() }
            }
        }
        $questions = @(
            (& $newQuestion 'Software' 'SoftwareQuestion')
            (& $newQuestion 'Services' 'ServicesQuestion')
        )
        $software = @([pscustomobject]@{
                Index = 0; Label = 'App'; Path = 'C:\App.exe'; Comment = $null
            })

        $grid = New-RestoreAnswerGridHC -Questions $questions -Software $software
        try {
            $rows = @($grid.Rows | ForEach-Object { $_.Cells[0].Value })
        }
        finally { $grid.Dispose() }

        $rows | Should -Be @(
            $labels['Software'][0], 'SoftwareQuestion', 'Install App',
            $labels['Services'][0], 'ServicesQuestion'
        )
    }
}

Describe 'Restore input form' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
    }
    BeforeEach {
        $items = [ordered]@{
            Software     = [ordered]@{
                Install = @(
                    [ordered]@{
                        ExecutablePath = 'Setup.exe'
                        TimeoutMinutes = '{{number:Minutes}}'
                    }
                )
            }
            RegistryKeys = [ordered]@{
                RunAsCurrentUser = [ordered]@{
                    RegistryKeys = @(
                        [ordered]@{
                            Path  = 'HKCU:\Software\Example'
                            Name  = '{{input:Account}}'
                            Type  = '{{input:Value type}}'
                            Value = '1'
                        }
                    )
                }
            }
            UserAccounts = @(
                [ordered]@{
                    Name     = '{{input:Account}}'
                    Password = '{{password:Password}}'
                }
            )
        }
        $fields = @(Get-RestoreInputFieldsHC -Data $items)
        $questions = @(Get-RestoreInputQuestionHC -Fields $fields)
        $dialog = New-RestoreInputFormHC -Questions $questions
        $dialog.Show()
        $answer = @{}
        foreach ($control in $dialog.Tag.Inputs) {
            $answer[$control.Tag.Question.Placeholder] = $control
        }
    }
    AfterEach {
        $dialog.Dispose()
    }
    It ('shows every question once, under the header of the section that ' +
        'runs first') {
        @($dialog.Controls.Find('SectionHeader', $true).Text) |
            Should -Be @('User accounts', 'Registry keys', 'Software')
        @($dialog.Tag.Inputs.Count) | Should -Be 4
        @($dialog.Controls.Find('QuestionDescription', $true).Text) |
            Should -Be @('Account', 'Password', 'Value type', 'Minutes')
        $dialog.Controls.Find('QuestionLocation', $true)[0].Text |
            Should -BeLike (
                "Items.UserAccounts[[]0].Name*Also used by: Registry keys"
            )
    }
    It 'masks a password and offers the fixed values of a setting as a list' {
        $answer['{{password:Password}}'].UseSystemPasswordChar |
            Should -BeTrue
        $answer['{{input:Account}}'].UseSystemPasswordChar | Should -BeFalse

        $list = $answer['{{input:Value type}}']
        $list | Should -BeOfType [Windows.Forms.ComboBox]
        $list.DropDownStyle | Should -Be 'DropDownList'
        @($list.Items) -ccontains 'DWord' | Should -BeTrue
        @($list.Items) -ccontains 'REG_DWORD' | Should -BeTrue
        @($list.Items) -ccontains 'DWORD' | Should -BeFalse
        @($list.Items).Count | Should -Be 12
    }
    It ('shows what an answer must look like, and why it is wrong once ' +
        'the field was left') {
        $minutes = $answer['{{number:Minutes}}']
        $message = $minutes.Tag.Message

        $message.Text | Should -Be 'Enter a whole number from 1 to 1440.'
        $message.ForeColor | Should -Be ([Drawing.Color]::DimGray)

        $minutes.Text = '0'
        $minutes.Tag.Touched = $true
        Update-RestoreInputPanelHC -Panel $dialog.Tag.Panel

        $message.Text | Should -Be 'Enter a whole number from 1 to 1440.'
        $message.ForeColor | Should -Be ([Drawing.Color]::Firebrick)

        $minutes.Text = '30'

        $message.Text | Should -Be ''
    }
    It ('enables Continue only when every answer is valid and returns the ' +
        'answers by placeholder') {
        $confirm = $dialog.Controls.Find('ConfirmInput', $true)[0]
        $summary = $dialog.Controls.Find('InputSummary', $true)[0]

        $confirm.Enabled | Should -BeFalse
        $summary.Text | Should -Be '4 of 4 answer(s) still needed'

        $answer['{{input:Account}}'].Text = 'kiosk'
        $answer['{{password:Password}}'].Text = 'Test-only password!"\$'
        $answer['{{input:Value type}}'].SelectedItem = 'DWord'
        $answer['{{number:Minutes}}'].Text = '1441'

        $confirm.Enabled | Should -BeFalse
        $summary.Text | Should -Be '1 of 4 answer(s) still needed'

        $answer['{{number:Minutes}}'].Text = '1440'

        $confirm.Enabled | Should -BeTrue
        $summary.Text | Should -Be 'All answers are valid'

        $confirm.PerformClick()

        $dialog.DialogResult | Should -Be ([Windows.Forms.DialogResult]::OK)
        $dialog.Tag.Values.Count | Should -Be 4
        $dialog.Tag.Values['{{input:Account}}'] | Should -BeExactly 'kiosk'
        $dialog.Tag.Values['{{password:Password}}'] |
            Should -BeExactly 'Test-only password!"\$'
        $dialog.Tag.Values['{{input:Value type}}'] | Should -BeExactly 'DWord'
        $dialog.Tag.Values['{{number:Minutes}}'] | Should -BeExactly '1440'
    }
    It 'returns no answers when the form is cancelled' {
        $answer['{{input:Account}}'].Text = 'kiosk'

        $dialog.CancelButton.PerformClick()

        $dialog.DialogResult |
            Should -Be ([Windows.Forms.DialogResult]::Cancel)
        $dialog.Tag.Values | Should -BeNullOrEmpty
    }
}

Describe 'Wizard console welcome' {
    BeforeEach {
        Mock Clear-Host
        Mock Write-Host
        Mock Test-ElevatedHC { $false }
        $console = [pscustomobject]@{
            BackgroundColor = [ConsoleColor]::DarkBlue
            ForegroundColor = [ConsoleColor]::Yellow
            WindowTitle     = 'PowerShell'
        }
    }
    It 'sets a black console and shows ASCII art with launch details' {
        $params = @{
            ConsoleUI    = $console
            ComputerName = 'TEST-PC'
            UserName     = 'DOMAIN\Example'
            StartedAt    = [datetime]'2026-10-22T08:42:04'
        }
        Show-WizardConsoleHC @params

        $console.BackgroundColor | Should -Be ([ConsoleColor]::Black)
        $console.ForegroundColor | Should -Be ([ConsoleColor]::Gray)
        $console.WindowTitle | Should -Be 'Computer Snapshot | TEST-PC'
        Should -Invoke Clear-Host -Times 1 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter {
            $Object -like '*COMPUTER SNAPSHOT*' -and
            $Object -like '*[[] SNAPSHOT ]*' -and
            $Object -notmatch '[^\x00-\x7F]' -and $BackgroundColor -eq 'Black'
        }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter {
            $Object -like '*Hostname   : TEST-PC*' -and
            $Object -like '*2026-10-22 08:42:04*' -and
            $Object -like '*User       : DOMAIN\Example*' -and
            $Object -like '*PowerShell :*' -and
            $Object -like '*Standard (not elevated)*' -and
            $BackgroundColor -eq 'Black'
        }
    }
    It 'identifies an elevated session' {
        Mock Test-ElevatedHC { $true }
        Show-WizardConsoleHC -ConsoleUI $console
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter {
            $Object -like '*Access     : Administrator*'
        }
    }
    It 'continues when console customization is unavailable' {
        Mock Clear-Host { throw 'Unsupported console operation' }
        { Show-WizardConsoleHC -ConsoleUI $console } | Should -Not -Throw
        Should -Invoke Write-Host -Times 3 -Exactly
    }
    It 'supports hosts without a raw console' {
        { Show-WizardConsoleHC -ConsoleUI $null } | Should -Not -Throw
        Should -Invoke Clear-Host -Times 0 -Exactly
        Should -Invoke Write-Host -Times 3 -Exactly
    }
    It 'does not clear or print a welcome when loading with NoShow' {
        . "$PSScriptRoot\..\Scripts\Invoke GUI.ps1" -NoShow
        Should -Invoke Clear-Host -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
    }
}

Describe 'Single-file wizard commands' {
    BeforeEach {
        Mock Start-Process
    }
    It ('launches an export without creating a configuration or temporary ' +
        'files') {
        $before = @(Get-ChildItem -LiteralPath $TestDrive -Recurse).Count
        $params = @{
            Action              = 'CreateSnapshot'
            RootFolder          = $TestDrive
            Name                = 'Kiosk example'
            Items               = 'UserAccounts', 'Software'
            OpenReportInBrowser = $false
        }
        Mock Start-Process { 'process' }
        Start-ConfigurationJobHC @params | Should -Be 'process'

        @(Get-ChildItem -LiteralPath $TestDrive -Recurse).Count |
            Should -Be $before
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $PassThru -and
            $command -like '*-Action CreateSnapshot*' -and
            $command -like '*Configurations\Kiosk example.json*' -and
            $command -like '*-Items*UserAccounts*Software*'
        }
    }
    It 'includes HHmmss in the suggested export filename' {
        Mock Get-Date { '2026-10-21 142536' } -ParameterFilter {
            $Format -eq 'yyyy-MM-dd HHmmss'
        }
        $name = Get-DefaultConfigurationNameHC
        $name | Should -BeExactly "$env:COMPUTERNAME 2026-10-21 142536"

        $params = @{
            Action     = 'CreateSnapshot'
            RootFolder = $TestDrive
            Name       = $name
            Items      = 'UserAccounts'
        }
        Start-ConfigurationJobHC @params
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command -like '* 2026-10-21 142536.json*'
        }
    }
    It 'rejects directory traversal in a configuration name' {
        $params = @{
            Action     = 'CreateSnapshot'
            RootFolder = $TestDrive
            Name       = '..\outside'
            Items      = 'UserAccounts'
        }
        { Start-ConfigurationJobHC @params } | Should -Throw '*file name*'
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It 'requires at least one selected export item' {
        $params = @{
            Action     = 'CreateSnapshot'
            RootFolder = $TestDrive
            Name       = 'Example'
            Items      = @()
        }
        { Start-ConfigurationJobHC @params } |
            Should -Throw '*Select at least one*'
    }
    It 'launches restore through the configuration launcher' {
        $testFile = Join-Path $TestDrive 'Example.json'
        '{}' | Set-Content -LiteralPath $testFile
        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $testFile
        }
        Start-ConfigurationJobHC @params
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command -like
            '*Invoke configuration.ps1*-ConfigurationFile*Example.json*'
        }
    }
    It ('passes a quoted answer-file path and unattended mode without ' +
        'putting answers in the command') {
        $file = Join-Path $TestDrive 'answer-configuration.json'
        '{"SchemaVersion":3,"Items":{"UserAccounts":[]}}' |
            Set-Content -LiteralPath $file
        $answerFile = Join-Path $TestDrive "kiosk's answers.json"
        '{"Answers":{"{{password:Password}}":"PRIVATE-ANSWER"}}' |
            Set-Content -LiteralPath $answerFile
        Mock Test-ElevatedHC { $true }
        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $file
            AnswerFile        = $answerFile
            Unattended        = $true
        }
        Start-ConfigurationJobHC @params

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains("kiosk''s answers.json'") -and
            $command.Contains(' -AnswerFile ') -and
            $command.Contains(' -Unattended') -and
            $command -notmatch 'PRIVATE-ANSWER' -and
            $ArgumentList -contains '-NonInteractive' -and -not $Verb
        }
    }
    It ('quotes typographic single quotes in paths, so the command parses ' +
        'and keeps the paths') {
        $curly = [string][char]0x2019
        $file = Join-Path $TestDrive "O${curly}Brien.json"
        '{"SchemaVersion":3,"Items":{"UserAccounts":[]}}' |
            Set-Content -LiteralPath $file
        $answerFile = Join-Path $TestDrive "O${curly}Brien answers.json"
        '{"Answers":{}}' | Set-Content -LiteralPath $answerFile
        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $file
            AnswerFile        = $answerFile
        }
        $launched = [System.Collections.Generic.List[string]]::new()
        Mock Start-Process {
            $launched.Add([Text.Encoding]::Unicode.GetString(
                    [Convert]::FromBase64String($ArgumentList[-1])
                ))
        }
        Start-ConfigurationJobHC @params

        $launched.Count | Should -Be 1
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput(
            $launched[0], [ref]$null, [ref]$errors
        )
        $errors.Count | Should -Be 0 -Because ($errors.Message -join '; ')
        $values = @{}
        $elements = $ast.EndBlock.Statements[0].PipelineElements[0].CommandElements
        for ($index = 0; $index -lt $elements.Count - 1; $index++) {
            if (
                $elements[$index] -is
                [Management.Automation.Language.CommandParameterAst]
            ) {
                $values[$elements[$index].ParameterName] = (
                    $elements[$index + 1].Value
                )
            }
        }
        $values['ConfigurationFile'] | Should -BeExactly $file
        $values['AnswerFile'] | Should -BeExactly $answerFile
    }
    It ('refuses a missing answer file or an unattended UAC requirement ' +
        'before launching') {
        $file = Join-Path $TestDrive 'elevated-answer-configuration.json'
        ('{"SchemaVersion":3,"Settings":{"RunElevated":true},' +
            '"Items":{"UserAccounts":[]}}') | Set-Content -LiteralPath $file
        Mock Test-ElevatedHC { $false }
        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $file
        }
        {
            Start-ConfigurationJobHC @params -AnswerFile 'missing.answers.json'
        } | Should -Throw '*not found*'
        { Start-ConfigurationJobHC @params -Unattended } |
            Should -Throw '*administrator rights*'
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It ('refuses unattended without administrator rights, RunElevated ' +
        '<RunElevated>') -ForEach @(
        @{ RunElevated = 'true' }
        @{ RunElevated = 'false' }
    ) {
        $file = Join-Path $TestDrive 'unattended-configuration.json'
        '{"SchemaVersion":3,"Settings":{"RunElevated":' + $RunElevated +
            '},"Items":{"UserAccounts":[]}}' |
            Set-Content -LiteralPath $file
        Mock Test-ElevatedHC { $false }

        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $file
            Unattended        = $true
        }
        { Start-ConfigurationJobHC @params } |
            Should -Throw 'Unattended restore requires administrator rights.*'

        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It 'passes checked restore keys to the configuration launcher' {
        $testFile = Join-Path $TestDrive 'Example.json'
        '{}' | Set-Content -LiteralPath $testFile
        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $testFile
            Items             = 'UserAccounts', 'Software'
        }
        Start-ConfigurationJobHC @params
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains("-Items @('UserAccounts','Software')")
        }
    }
    It ('passes only the name of the answer pipe to the restore, and ' +
        'refuses it on export') {
        $testFile = Join-Path $TestDrive 'Example.json'
        '{}' | Set-Content -LiteralPath $testFile
        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $testFile
            AnswerPipe        = 'ComputerSnapshot-0123'
        }

        Start-ConfigurationJobHC @params

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains(" -AnswerPipe 'ComputerSnapshot-0123'")
        }

        $exportParams = @{
            Action     = 'CreateSnapshot'
            RootFolder = $TestDrive
            Name       = 'Example'
            Items      = 'UserAccounts'
            AnswerPipe = 'ComputerSnapshot-0123'
        }
        { Start-ConfigurationJobHC @exportParams } |
            Should -Throw '*restore-only*'
    }
    It ('passes the unchecked installers to the restore, and refuses them ' +
        'on export') {
        $testFile = Join-Path $TestDrive 'Example.json'
        '{}' | Set-Content -LiteralPath $testFile
        $params = @{
            Action              = 'RestoreSnapshot'
            RootFolder          = $TestDrive
            ConfigurationFile   = $testFile
            SkipSoftwareInstall = @(1, 3)
        }

        Start-ConfigurationJobHC @params

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains(' -SkipSoftwareInstall @(1,3)')
        }

        $exportParams = @{
            Action              = 'CreateSnapshot'
            RootFolder          = $TestDrive
            Name                = 'Example'
            Items               = 'Software'
            SkipSoftwareInstall = @(1)
        }
        { Start-ConfigurationJobHC @exportParams } |
            Should -Throw '*restore-only*'
    }
    It 'rejects an empty restore selection before launching' {
        $testFile = Join-Path $TestDrive 'Example.json'
        '{}' | Set-Content -LiteralPath $testFile
        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $testFile
            Items             = @()
        }
        { Start-ConfigurationJobHC @params } |
            Should -Throw '*Select at least one*'
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It ('passes explicit restore setting choices without adding defaults ' +
        'when omitted') {
        $testFile = Join-Path $TestDrive 'Example.json'
        '{}' | Set-Content -LiteralPath $testFile
        $params = @{
            Action              = 'RestoreSnapshot'
            RootFolder          = $TestDrive
            ConfigurationFile   = $testFile
            Items               = 'UserAccounts'
            RebootComputer      = $true
            RestartDelaySeconds = 300
            OpenReportInBrowser = $false
        }
        Start-ConfigurationJobHC @params
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command.Contains('-RebootComputer $true') -and
            $command.Contains('-RestartDelaySeconds 300') -and
            $command.Contains('-OpenReportInBrowser $false')
        }

        $params = @{
            Action            = 'RestoreSnapshot'
            RootFolder        = $TestDrive
            ConfigurationFile = $testFile
            Items             = 'UserAccounts'
        }
        Start-ConfigurationJobHC @params
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command -notmatch
            'RebootComputer|RestartDelaySeconds|OpenReportInBrowser'
        }
    }
    It ('uses configuration defaults when restore settings are missing and ' +
        'rejects non-Boolean values') {
        $testFile = Join-Path $TestDrive 'Settings.json'
        '{"SchemaVersion":3,"Items":{"UserAccounts":[]}}' |
            Set-Content -LiteralPath $testFile
        $settings = Get-RestoreSettingsHC -ConfigurationFile $testFile
        $settings.RebootComputer | Should -BeFalse
        $settings.OpenReportInBrowser | Should -BeTrue
        $settings.RestartDelaySeconds | Should -Be 60

        '{"Settings":{"RebootComputer":"false"}}' |
            Set-Content -LiteralPath $testFile
        { Get-RestoreSettingsHC -ConfigurationFile $testFile } |
            Should -Throw '*must be a Boolean*'

        '{"Settings":{"RestartDelaySeconds":601}}' |
            Set-Content -LiteralPath $testFile
        { Get-RestoreSettingsHC -ConfigurationFile $testFile } |
            Should -Throw '*0 to 600*'
    }
    It 'provides readable labels and descriptions for every supported item' {
        $entries = @(Get-SnapshotItemEntriesHC)
        @($entries.Key) | Should -Be @((Get-SnapshotScriptsHC).Keys)
        foreach ($entry in $entries) {
            $entry.Name | Should -Not -BeNullOrEmpty
            $entry.Description | Should -Not -BeNullOrEmpty
            $entry.Available | Should -BeTrue
        }
        ($entries | Where-Object Key -eq 'CopyFilesFolders').Name |
            Should -Be 'Copy files and folders'
    }
    It ('lists all sections but only marks configured sections available ' +
        'without resolving references') {
        $testFile = Join-Path $TestDrive 'Example.json'
        ('{"SchemaVersion":3,"Items":{"Software":{"Install":' +
            '[{"ExecutablePath":"example.exe"}]},' +
            '"UserAccounts":"missing.json","Comment":"Example"}}') |
            Set-Content -LiteralPath $testFile
        $entries = @(Get-RestoreItemEntriesHC -ConfigurationFile $testFile)
        @($entries.Key) | Should -Be @((Get-SnapshotScriptsHC).Keys)
        @($entries | Where-Object Available | ForEach-Object Key) |
            Should -Be @('UserAccounts', 'Software')
        @($entries | Where-Object { -not $_.Available }).Count |
            Should -Be ($entries.Count - 2)
    }
    It ('disables empty arrays, objects, nulls, blank references and ' +
        'comment-only sections') {
        $testFile = Join-Path $TestDrive 'Empty sections.json'
        ('{"SchemaVersion":3,"Items":{"UserAccounts":[],"Software":{},' +
            '"RegionalSettings":null,"UserGroups":" ",' +
            '"CreateFolders":{"Comment":"No folders"}}}') |
            Set-Content -LiteralPath $testFile
        $entries = @(Get-RestoreItemEntriesHC -ConfigurationFile $testFile)
        @($entries | Where-Object Available).Count | Should -Be 0
    }
    It 'rejects legacy or empty configurations in the restore overview' {
        $testFile = Join-Path $TestDrive 'Example.json'
        '{"StartScript":{}}' | Set-Content -LiteralPath $testFile
        { Get-RestoreItemEntriesHC -ConfigurationFile $testFile } |
            Should -Throw '*version-3*'
        '{"SchemaVersion":3,"Items":{}}' | Set-Content -LiteralPath $testFile
        { Get-RestoreItemEntriesHC -ConfigurationFile $testFile } |
            Should -Throw '*no items*'
    }
}

Describe 'Export scheduled task folders' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
    }
    BeforeEach {
        Mock Start-Process
    }
    It ('passes the folders as export options, quoted so a name cannot ' +
        'break the command') {
        $params = @{
            Action      = 'CreateSnapshot'
            RootFolder  = $TestDrive
            Name        = 'Tasks'
            Items       = 'ScheduledTasks'
            TaskFolders = '\HC\', "\It's\"
        }
        Start-ConfigurationJobHC @params
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $parseErrors = $null
            $null = [Management.Automation.Language.Parser]::ParseInput(
                $command, [ref]$null, [ref]$parseErrors
            )
            $command.Contains(
                "-ExportOptions @{ ScheduledTasks = @{ " +
                "TaskPath = @('\HC\','\It''s\') } }"
            ) -and $parseErrors.Count -eq 0
        }
    }
    It 'adds no export options when scheduled tasks are not exported' {
        $params = @{
            Action      = 'CreateSnapshot'
            RootFolder  = $TestDrive
            Name        = 'Users'
            Items       = 'UserAccounts'
            TaskFolders = '\HC\'
        }
        Start-ConfigurationJobHC @params
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $command -notmatch 'ExportOptions'
        }
    }
    It ('reads comma-separated folders, uses the export default when empty ' +
        'and rejects invalid names') {
        @(Get-WizardTaskFolderHC -Text '') | Should -Be @('\HC\')
        @(Get-WizardTaskFolderHC -Text ' HC, Vendor\Sub ,, \HC\ ') |
            Should -Be @('\HC\', '\Vendor\Sub\')
        @(Get-WizardTaskFolderHC -Text '\') | Should -Be @('\')
        { Get-WizardTaskFolderHC -Text '\HC\, Ven|dor' } |
            Should -Throw "*'\Ven|dor\'*not allowed*"
        { Get-WizardTaskFolderHC -Text 'HC\..\Other' } |
            Should -Throw "*'\HC\..\Other\'*not allowed*"
        { Get-WizardTaskFolderHC -Text '.' } | Should -Throw "*not allowed*"
    }
    It 'asks for confirmation only for the root folder' {
        Mock Show-WizardQuestionHC { [Windows.Forms.DialogResult]::No }
        Confirm-WizardTaskFolderHC -Folders '\HC\', '\Vendor\' | Should -BeTrue
        Should -Invoke Show-WizardQuestionHC -Times 0 -Exactly
        Confirm-WizardTaskFolderHC -Folders '\HC\', '\' | Should -BeFalse

        Mock Show-WizardQuestionHC { [Windows.Forms.DialogResult]::Yes }
        Confirm-WizardTaskFolderHC -Folders '\' | Should -BeTrue
        $invokeParams = @{
            Times   = 2
            Exactly = $true
        }
        Should -Invoke Show-WizardQuestionHC @invokeParams -ParameterFilter {
            $Text -like '*every scheduled task*'
        }
    }
    It ('shows the export default and is enabled only while Scheduled ' +
        'tasks is checked') {
        $form = New-Object Windows.Forms.Form
        try {
            $form.ClientSize = New-Object Drawing.Size 650, 300
            $list = New-SnapshotItemListHC -Entries @(Get-SnapshotItemEntriesHC)
            $panel = New-ExportTaskFolderPanelHC -ItemList $list
            $list.Dock = 'Top'
            $panel.Dock = 'Bottom'
            $form.Controls.AddRange(@($list, $panel))
            $form.Show()

            $box = $panel.Controls.Find('ScheduledTaskFolders', $false)[0]
            $box.Text | Should -BeExactly ((Get-ExportTaskFolderHC) -join ', ')
            $box.Enabled | Should -BeTrue
            $tasks = $list.Items | Where-Object Tag -EQ 'ScheduledTasks'
            $tasks.Checked = $false
            foreach ($control in $panel.Controls) {
                $control.Enabled | Should -BeFalse
            }
            $tasks.Checked = $true
            foreach ($control in $panel.Controls) {
                $control.Enabled | Should -BeTrue
                $control.Right | Should -BeLessOrEqual $panel.ClientSize.Width
            }
        }
        finally { $form.Dispose() }
    }
    It ('keeps Export disabled while the export runs, and enables it ' +
        'again once it has ended') {
        $button = New-Object Windows.Forms.Button
        $button.Text = 'Export'
        $process = [pscustomobject]@{ HasExited = $false; Disposed = $false }
        $process | Add-Member -MemberType ScriptMethod -Name Dispose -Value {
            $this.Disposed = $true
        }
        $waitUntil = {
            param([scriptblock]$Condition, [int]$Milliseconds = 5000)
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while (
                -not (& $Condition) -and
                $clock.ElapsedMilliseconds -lt $Milliseconds
            ) {
                [Windows.Forms.Application]::DoEvents()
                Start-Sleep -Milliseconds 20
            }
        }
        try {
            $button.Enabled = $false
            $waitParams = @{
                Button   = $button
                Process  = $process
                BusyText = 'Exporting...'
                Interval = 20
            }
            Wait-WizardProcessHC @waitParams

            # Several timer ticks while the export still runs
            & $waitUntil { $false } 200
            $button.Enabled | Should -BeFalse
            $button.Text | Should -Be 'Exporting...'

            $process.HasExited = $true
            & $waitUntil { $button.Enabled }
            $button.Enabled | Should -BeTrue
            $button.Text | Should -Be 'Export'
            $process.Disposed | Should -BeTrue

            # Not started, such as a cancelled confirmation or an error
            $button.Enabled = $false
            Wait-WizardProcessHC -Button $button -Process $null
            $button.Enabled | Should -BeTrue

            # A process that can not be watched counts as ended
            $hidden = [pscustomobject]@{}
            $memberParams = @{
                MemberType = 'ScriptProperty'
                Name       = 'HasExited'
                Value      = { throw 'Access is denied' }
            }
            $hidden | Add-Member @memberParams
            $button.Enabled = $false
            Wait-WizardProcessHC -Button $button -Process $hidden
            $button.Enabled | Should -BeTrue
        }
        finally {
            $button.Dispose()
        }
    }
    It ('checks every section or none with the check box in the header ' +
        'of the export list, and keeps the task folders in step') {
        $form = New-Object Windows.Forms.Form
        try {
            $entries = @(
                Get-SnapshotItemEntriesHC | Select-Object -First 3
                [pscustomobject]@{
                    Key         = 'Empty'
                    Name        = 'Empty'
                    Description = 'No data'
                    Available   = $false
                }
                Get-SnapshotItemEntriesHC |
                    Where-Object Key -EQ 'ScheduledTasks'
            )
            $list = New-SnapshotItemListHC -Entries $entries -SelectAllHeader
            $panel = New-ExportTaskFolderPanelHC -ItemList $list
            $list.Dock = 'Fill'
            $panel.Dock = 'Bottom'
            $form.Controls.AddRange(@($list, $panel))
            $form.Show()
            $box = $panel.Controls.Find('ScheduledTaskFolders', $false)[0]
            $flags = [Reflection.BindingFlags]'Instance, NonPublic'
            $onColumnClick = [Windows.Forms.ListView].GetMethod(
                'OnColumnClick', $flags
            )
            $clickHeader = {
                param([int]$Column)
                $arguments = [object[]]@(
                    [Windows.Forms.ColumnClickEventArgs]::new($Column)
                )
                $null = $onColumnClick.Invoke($list, $arguments)
            }
            $available = @($entries.Key | Where-Object { $_ -ne 'Empty' })

            $list.OwnerDraw | Should -BeTrue
            Get-SnapshotItemsCheckStateHC $list | Should -Be 'Checked'

            & $clickHeader 0
            $list.CheckedItems.Count | Should -Be 0
            Get-SnapshotItemsCheckStateHC $list | Should -Be 'Unchecked'
            $box.Enabled | Should -BeFalse

            & $clickHeader 1
            $list.CheckedItems.Count | Should -Be 0

            & $clickHeader 0
            @($list.CheckedItems | ForEach-Object { $_.Tag }) |
                Should -Be $available
            $box.Enabled | Should -BeTrue

            $list.Items[0].Checked = $false
            Get-SnapshotItemsCheckStateHC $list | Should -Be 'Indeterminate'
            & $clickHeader 0
            @($list.CheckedItems | ForEach-Object { $_.Tag }) |
                Should -Be $available

            # Drawing the header must not fail, in every state
            foreach ($checked in @($true, $false)) {
                Set-SnapshotItemsCheckedHC -ItemList $list -Checked $checked
                $bitmap = New-Object Drawing.Bitmap $list.Width, $list.Height
                try {
                    $list.DrawToBitmap($bitmap, $list.ClientRectangle)
                }
                finally {
                    $bitmap.Dispose()
                }
            }

            (New-SnapshotItemListHC -Entries $entries).OwnerDraw |
                Should -BeFalse
        }
        finally { $form.Dispose() }
    }
}

Describe 'Elevated process launch' {
    It 'resolves a relative root folder against the PowerShell location' {
        $folder = Join-Path $TestDrive 'Relative start'
        $null = New-Item -Path $folder -ItemType Directory
        $savedDirectory = [Environment]::CurrentDirectory
        Push-Location $folder
        try {
            # The process directory differs from the PowerShell location
            [Environment]::CurrentDirectory = $env:SystemRoot
            $resolved = & {
                . "$PSScriptRoot\..\Scripts\Invoke GUI.ps1" -NoShow -RootFolder '.'
                $RootFolder
            }
        }
        finally {
            [Environment]::CurrentDirectory = $savedDirectory
            Pop-Location
        }

        $resolved | Should -BeExactly $folder
    }
    It 'throws the Win32Exception of a failed launch, not a wrapper' {
        $caught = $null
        try {
            Start-ElevatedProcessHC -FilePath 'C:\NoSuchFolder8f3a\x.exe'
        }
        catch { $caught = $_.Exception }

        $caught | Should -BeOfType ([System.ComponentModel.Win32Exception])
        $caught.NativeErrorCode | Should -Be 2
    }
    It 'quotes arguments so that Windows reads them back unchanged' {
        if (-not ('CommandLineHC.Native' -as [type])) {
            Add-Type -Namespace CommandLineHC -Name Native -MemberDefinition @'
[DllImport("shell32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr CommandLineToArgvW(
    string commandLine, out int count);
[DllImport("kernel32.dll")]
public static extern IntPtr LocalFree(IntPtr memory);
'@
        }
        $arguments = @(
            'plain', 'with space', 'say "hi"', 'C:\Program Files\App\',
            'C:\NoSpace\', 'back\\"quote', '', '\\server\share\', "tab`tx"
        )

        $line = 'program ' + (
            ($arguments | ForEach-Object { ConvertTo-ProcessArgumentHC $_ }) -join ' '
        )
        $count = 0
        $pointer = [CommandLineHC.Native]::CommandLineToArgvW($line, [ref]$count)
        try {
            $parsed = for ($index = 1; $index -lt $count; $index++) {
                [Runtime.InteropServices.Marshal]::PtrToStringUni(
                    [Runtime.InteropServices.Marshal]::ReadIntPtr(
                        $pointer, $index * [IntPtr]::Size
                    )
                )
            }
        }
        finally { $null = [CommandLineHC.Native]::LocalFree($pointer) }

        $count | Should -Be ($arguments.Count + 1)
        for ($index = 0; $index -lt $arguments.Count; $index++) {
            $parsed[$index] | Should -BeExactly $arguments[$index]
        }
    }
}

Describe 'Optional wizard elevation' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
    }
    BeforeEach {
        Mock Start-ElevatedProcessHC
        Mock Test-ElevatedHC { $false }
    }
    It ('requests native UAC elevation and preserves quoted script and ' +
        'root paths') {
        $root = "C:\Snapshot user's files"
        $scriptPath = "$root\Engine\Scripts\Invoke GUI.ps1"
        Restart-WizardElevatedHC -RootFolder $root -WizardScript $scriptPath |
            Should -BeTrue
        Should -Invoke Start-ElevatedProcessHC -Times 1 -Exactly -ParameterFilter {
            $command = [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            )
            $ArgumentList -contains '-STA' -and
            $command -eq (
                "& 'C:\Snapshot user''s files\Engine\Scripts\Invoke GUI.ps1' " +
                "-RootFolder 'C:\Snapshot user''s files'"
            )
        }
    }
    It 'passes a relative root folder to the elevated copy as a full path' {
        $folder = Join-Path $TestDrive 'Relative root'
        $null = New-Item -Path $folder -ItemType Directory
        Push-Location $TestDrive
        try {
            Restart-WizardElevatedHC -RootFolder '.\Relative root' `
                -WizardScript 'C:\Wizard.ps1' | Should -BeTrue
        }
        finally { Pop-Location }

        Should -Invoke Start-ElevatedProcessHC -Times 1 -Exactly -ParameterFilter {
            [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            ) -like "* -RootFolder '*Relative root'" -and
            [Text.Encoding]::Unicode.GetString(
                [Convert]::FromBase64String($ArgumentList[-1])
            ) -notlike "* -RootFolder '.\*"
        }
    }
    It 'returns without restarting when UAC is cancelled' {
        Mock Start-ElevatedProcessHC {
            throw (New-Object System.ComponentModel.Win32Exception 1223)
        }
        $params = @{ RootFolder = $TestDrive; WizardScript = 'C:\Wizard.ps1' }
        Restart-WizardElevatedHC @params | Should -BeFalse
    }
    It 'propagates launch errors other than cancellation' {
        Mock Start-ElevatedProcessHC {
            throw (New-Object System.ComponentModel.Win32Exception 2)
        }
        $params = @{ RootFolder = $TestDrive; WizardScript = 'C:\Wizard.ps1' }
        { Restart-WizardElevatedHC @params } | Should -Throw
    }
    It ('distinguishes administrator restart with a shield and accessible ' +
        'accent color') {
        $params = @{ RootFolder = $TestDrive; WizardScript = 'C:\Wizard.ps1' }
        $panel = New-WizardElevationPanelHC @params
        try {
            $button = $panel.Controls.Find('RestartAsAdministrator', $true)[0]
            $button.Image | Should -Not -BeNullOrEmpty
            $button.Image.Width | Should -Be 16
            $button.TextImageRelation |
                Should -Be ([Windows.Forms.TextImageRelation]::ImageBeforeText)
            if (-not [Windows.Forms.SystemInformation]::HighContrast) {
                $button.BackColor |
                    Should -Be ([Drawing.Color]::FromArgb(245, 199, 92))
                $button.ForeColor |
                    Should -Be ([Drawing.Color]::FromArgb(40, 35, 20))
            }
        }
        finally { $panel.Dispose() }
    }
    It 'omits the button when already elevated' {
        Mock Test-ElevatedHC { $true }
        $params = @{ RootFolder = $TestDrive; WizardScript = 'C:\Wizard.ps1' }
        New-WizardElevationPanelHC @params | Should -BeNullOrEmpty
        Should -Invoke Start-ElevatedProcessHC -Times 0 -Exactly
    }
    It ('keeps the original wizard open after cancellation and closes it ' +
        'after a successful launch') {
        $window = New-Object Windows.Forms.Form
        try {
            $params = @{
                RootFolder   = $TestDrive
                WizardScript = 'C:\Wizard.ps1'
            }
            $panel = New-WizardElevationPanelHC @params
            $window.Controls.Add($panel)
            $window.Show()
            $button = $window.Controls.Find('RestartAsAdministrator', $true)[0]
            $button.Visible | Should -BeTrue
            Should -Invoke Start-ElevatedProcessHC -Times 0 -Exactly

            Mock Start-ElevatedProcessHC {
                throw (New-Object System.ComponentModel.Win32Exception 1223)
            }
            $button.PerformClick()
            $window.Visible | Should -BeTrue

            Mock Start-ElevatedProcessHC {}
            $button.PerformClick()
            $window.Visible | Should -BeFalse
            Should -Invoke Start-ElevatedProcessHC -Times 2 -Exactly
        }
        finally { $window.Dispose() }
    }
}

Describe 'Restore wizard' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing

        function New-TestWizardHC {
            param([string]$RootFolder)

            $form = New-Object Windows.Forms.Form
            $form.ClientSize = New-Object Drawing.Size 820, 580
            $form.Font = New-Object Drawing.Font 'Segoe UI', 10
            $layout = New-Object Windows.Forms.TableLayoutPanel
            $layout.Dock = 'Fill'
            $layout.RowCount = 2
            $null = $layout.RowStyles.Add(
                (New-Object Windows.Forms.RowStyle 'AutoSize')
            )
            $null = $layout.RowStyles.Add(
                (New-Object Windows.Forms.RowStyle 'Percent', 100)
            )
            $form.Controls.Add($layout)
            $layout.Controls.Add((New-WizardHeaderHC), 0, 0)
            $wizard = New-RestoreWizardHC -RootFolder $RootFolder -Font (
                $form.Font
            )
            $layout.Controls.Add($wizard, 0, 1)
            $form.Show()
            Update-RestoreConfigurationListHC -Wizard $wizard

            return , $wizard
        }

        function Write-TestJsonHC {
            param([string]$Path, $Data)

            $null = New-Item -Path (Split-Path $Path -Parent) -ItemType (
                'Directory'
            ) -Force
            $Data | ConvertTo-Json -Depth 10 |
                Set-Content -LiteralPath $Path -Encoding UTF8
        }
    }
    BeforeEach {
        Mock Show-WizardErrorHC
        Mock Start-ConfigurationJobHC
        $once = @{ Times = 1; Exactly = $true }
        Mock Start-RestoreAnswerServerHC {
            [pscustomobject]@{
                PipeName   = 'ComputerSnapshot-test'
                PowerShell = $null
            }
        }

        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Write-TestJsonHC "$root\Configurations\Prompted.json" ([ordered]@{
                SchemaVersion = 3
                Description   = 'Prompted kiosk'
                Settings      = [ordered]@{
                    RebootComputer      = $true
                    RestartDelaySeconds = 30
                    OpenReportInBrowser = $false
                }
                Items         = [ordered]@{
                    UserAccounts   = @(
                        [ordered]@{
                            Name     = '{{input:Account}}'
                            Password = '{{password:Password}}'
                        }
                    )
                    NtpTimeServers = [ordered]@{
                        SyncTimeWithDomain = $false
                        TimeServerNames    = @('{{ipv4address:Server}}')
                    }
                }
            })
        Write-TestJsonHC "$root\Configurations\Plain.json" ([ordered]@{
                SchemaVersion = 3
                Items         = [ordered]@{
                    UserAccounts = @([ordered]@{ Name = 'Example' })
                }
            })
        Write-TestJsonHC "$root\Answers\Kiosk\Brussels\Kiosk.json" @{
            Answers = [ordered]@{
                '{{input:Account}}'       = 'kiosk-brussels'
                '{{ipv4address:Server}}'  = '192.0.2.10'
            }
        }
        Write-TestJsonHC "$root\Answers\Kiosk\Gent\Kiosk.json" @{
            Answers = [ordered]@{
                '{{input:Account}}'      = 'kiosk-gent'
                '{{password:Password}}'  = 'File-secret!42'
                '{{ipv4address:Server}}' = '192.0.2.20'
            }
        }
        Write-TestJsonHC "$root\Answers\Other.json" @{
            Answers = @{ '{{input:Something else}}' = 'x' }
        }
        '{"Answers":' | Set-Content -LiteralPath "$root\Answers\Broken.json"
        (Get-Item "$root\Answers\Other.json").LastWriteTime = (
            Get-Date '2026-01-01'
        )

        $wizard = New-TestWizardHC -RootFolder $root
        $find = { param($name) Find-RestoreWizardControlHC $wizard $name }
        $next = & $find 'WizardNext'
        $chooseConfiguration = {
            param($name)
            $item = (& $find 'Configurations').Items |
                Where-Object Text -eq $name
            $item.Selected = $true
            $next.PerformClick()
        }
        $answerRows = {
            @($wizard.Tag.AnswerGrid.Rows | Where-Object { $null -ne $_.Tag })
        }
        $chooseAnswerFile = {
            param($path)
            $item = (& $find 'AnswerFiles').Items | Where-Object Text -eq $path
            $item.Selected = $true
            $next.PerformClick()
        }
    }
    AfterEach {
        $wizard.FindForm().Dispose()
    }
    It ('shows one step at a time in the same window, from the ' +
        'configuration to the sections and back') {
        $openForms = [Windows.Forms.Application]::OpenForms.Count

        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 1: Choose a configuration'
        (& $find 'ConfigurationStep').Visible | Should -BeTrue
        (& $find 'SectionsStep').Visible | Should -BeFalse
        (& $find 'WizardBack').Enabled | Should -BeFalse
        (& $find 'RefreshConfigurations').Visible | Should -BeTrue
        @((& $find 'Configurations').Items.Text) |
            Should -Be @('Plain', 'Prompted')
        $next.Enabled | Should -BeFalse

        & $chooseConfiguration 'Prompted'

        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 2: Choose the sections to restore'
        (& $find 'ConfigurationStep').Visible | Should -BeFalse
        (& $find 'SectionsStep').Visible | Should -BeTrue
        (& $find 'ConfigurationDescription').Text | Should -Be 'Prompted kiosk'
        (& $find 'RefreshConfigurations').Visible | Should -BeFalse
        (& $find 'SnapshotItems').OwnerDraw | Should -BeTrue
        (& $find 'WizardBack').Enabled | Should -BeTrue

        (& $find 'WizardBack').PerformClick()

        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 1: Choose a configuration'
        (& $find 'ConfigurationStep').Visible | Should -BeTrue
        [Windows.Forms.Application]::OpenForms.Count | Should -Be $openForms
    }
    It ('lists configurations in subfolders after the own ones, by their ' +
        'path inside Configurations') {
        Write-TestJsonHC "$root\Configurations\Examples\Kiosk.json" @{
            SchemaVersion = 3
            Description   = 'Example kiosk'
            Items         = @{ UserAccounts = @(@{ Name = 'kiosk' }) }
        }

        (& $find 'RefreshConfigurations').PerformClick()

        @((& $find 'Configurations').Items.Text) |
            Should -Be @('Plain', 'Prompted', 'Examples\Kiosk')
        & $chooseConfiguration 'Examples\Kiosk'
        (& $find 'ConfigurationDescription').Text | Should -Be 'Example kiosk'
    }
    It 'reads a configuration again after it is edited and refreshed' {
        & $chooseConfiguration 'Plain'
        (& $find 'ConfigurationDescription').Text |
            Should -Be 'No description provided.'

        Write-TestJsonHC "$root\Configurations\Plain.json" ([ordered]@{
                SchemaVersion = 3
                Description   = 'Edited description'
                Items         = [ordered]@{
                    UserAccounts = @([ordered]@{ Name = 'Example' })
                }
            })
        (& $find 'WizardBack').PerformClick()
        (& $find 'RefreshConfigurations').PerformClick()
        & $chooseConfiguration 'Plain'

        (& $find 'ConfigurationDescription').Text |
            Should -Be 'Edited description'
    }
    It ('grays out sections without data and needs at least one checked ' +
        'section') {
        & $chooseConfiguration 'Prompted'
        $list = & $find 'SnapshotItems'

        @($list.CheckedItems | ForEach-Object Tag) |
            Should -Be @('UserAccounts', 'NtpTimeServers')
        $software = $list.Items | Where-Object Tag -eq 'Software'
        $software.ForeColor | Should -Be ([Drawing.SystemColors]::GrayText)
        $software.Checked = $true
        $software.Checked | Should -BeFalse

        $flags = [Reflection.BindingFlags]'Instance, NonPublic'
        $onColumnClick = [Windows.Forms.ListView].GetMethod(
            'OnColumnClick', $flags
        )
        $clickHeader = {
            $arguments = [object[]]@(
                [Windows.Forms.ColumnClickEventArgs]::new(0)
            )
            $null = $onColumnClick.Invoke($list, $arguments)
        }

        & $clickHeader
        $list.CheckedItems.Count | Should -Be 0
        $next.Enabled | Should -BeFalse
        if (-not [Windows.Forms.SystemInformation]::HighContrast) {
            $next.BackColor | Should -Be ([Drawing.SystemColors]::Control)
        }

        & $clickHeader
        @($list.CheckedItems | ForEach-Object Tag) |
            Should -Be @('UserAccounts', 'NtpTimeServers')
        $next.Enabled | Should -BeTrue
        if (-not [Windows.Forms.SystemInformation]::HighContrast) {
            $next.BackColor |
                Should -Be ([Drawing.Color]::FromArgb(0, 103, 184))
        }
    }
    It ('takes the restart and report options from the configuration and ' +
        'lets unattended turn off the report') {
        & $chooseConfiguration 'Prompted'
        $reboot = & $find 'RebootComputer'
        $delay = & $find 'RestartDelaySeconds'
        $report = & $find 'OpenReportInBrowser'
        $unattended = & $find 'Unattended'

        $reboot.Checked | Should -BeTrue
        $delay.Value | Should -Be 30
        $delay.Enabled | Should -BeTrue
        $report.Checked | Should -BeFalse

        $reboot.Checked = $false
        $delay.Enabled | Should -BeFalse

        $report.Checked = $true
        $unattended.Checked = $true
        $report.Checked | Should -BeFalse
        $report.Enabled | Should -BeFalse
        $unattended.Checked = $false
        $report.Checked | Should -BeTrue
    }
    It ('lists every answer file under Answers with its path and the ' +
        'questions it answers, and grays out the unusable ones') {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        $list = & $find 'AnswerFiles'

        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 3: Choose an answer file'
        @($list.Items.Text) | Should -Be @(
            '(None) - answer the questions in the next step'
            'Broken.json'
            'Kiosk\Brussels\Kiosk.json'
            'Kiosk\Gent\Kiosk.json'
            'Other.json'
        )
        @($list.Items | ForEach-Object { $_.SubItems[1].Text }) |
            Should -Be @('0 of 3', 'Invalid', '2 of 3', '3 of 3', '0 of 3')
        $list.SelectedItems[0].Index | Should -Be 0
        $next.Enabled | Should -BeTrue

        foreach ($index in 1, 4) {
            $list.Items[$index].ForeColor |
                Should -Be ([Drawing.SystemColors]::GrayText)
            $list.Items[$index].Selected = $true
            $list.Items[$index].Selected | Should -BeFalse
            $list.SelectedItems[0].Index | Should -Be 0
        }
        $list.Items[1].ToolTipText | Should -BeLike '*not valid JSON*'
        $list.Items[4].ToolTipText | Should -BeLike '*answers none*'
    }
    It 'sorts the answer files by path or date modified, both ways' {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        $list = & $find 'AnswerFiles'
        $click = {
            param($column)
            $method = $list.GetType().GetMethod(
                'OnColumnClick',
                [Reflection.BindingFlags]'NonPublic, Instance'
            )
            $null = $method.Invoke(
                $list, @([Windows.Forms.ColumnClickEventArgs]::new($column))
            )
        }

        & $click 0

        $list.Columns[0].Text | Should -BeLike "Answer file *$([char]0x25BC)"
        @($list.Items.Text)[1..4] | Should -Be @(
            'Other.json'
            'Kiosk\Gent\Kiosk.json'
            'Kiosk\Brussels\Kiosk.json'
            'Broken.json'
        )

        & $click 2

        $list.Columns[2].Text | Should -BeLike "Date modified *$([char]0x25B2)"
        @($list.Items.Text)[1] | Should -Be 'Other.json'
        $list.Items[0].Text | Should -BeLike '(None)*'
    }
    It ('shows the answers of a complete answer file and reviews every ' +
        'answer with its source') {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        & $chooseAnswerFile 'Kiosk\Gent\Kiosk.json'

        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 4: Answer the questions'
        $rows = & $answerRows
        @($rows | ForEach-Object { $_.Cells[1].Value }) | Should -Be @(
            'kiosk-gent', 'File-secret!42', '192.0.2.20'
        )
        @($rows | ForEach-Object { $_.Cells[2].Value }) |
            Should -Be (@("$([char]0x2713) From the answer file") * 3)
        $next.Enabled | Should -BeTrue
        $next.PerformClick()

        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 5: Review and restore'
        $next.Text | Should -Be 'Restore'
        (& $find 'ReviewConfiguration').Text | Should -Be 'Prompted'
        (& $find 'ReviewAnswerFile').Text |
            Should -Be 'Answers\Kiosk\Gent\Kiosk.json'
        (& $find 'ReviewRestart').Text |
            Should -Be 'After 30 seconds, when nothing failed'
        (& $find 'ReviewReport').Text | Should -Be 'Not opened'
        (& $find 'ReviewUnattended').Visible | Should -BeFalse
        (& $find 'ReviewUnattendedCaption').Visible | Should -BeFalse
        @((& $find 'ReviewSummary').Controls |
            Where-Object { $_.Name -like '*Caption' -and $_.Visible } |
            ForEach-Object { $_.Text }) |
            Should -Be @('Configuration', 'Answer file', 'Restart', 'Report')
        $review = & $find 'ReviewAnswers'
        @($review.Items | ForEach-Object { $_.SubItems[1].Text }) |
            Should -Be @(
            'kiosk-gent', ([string]([char]0x25CF) * 8), '192.0.2.20'
        )
        @($review.Items | ForEach-Object { $_.SubItems[2].Text } |
            Select-Object -Unique) | Should -Be @('Answer file')
        @($review.Items | ForEach-Object { $_.Group.Header } |
            Select-Object -Unique) |
            Should -Be @('User accounts', 'Time synchronization')

        $next.PerformClick()

        Should -Invoke Start-ConfigurationJobHC @once -ParameterFilter {
            $AnswerFile -like '*\Answers\Kiosk\Gent\Kiosk.json' -and
            -not $AnswerPipe -and
            @($Items) -join ',' -eq 'UserAccounts,NtpTimeServers' -and
            $RebootComputer -and $RestartDelaySeconds -eq 30 -and
            -not $OpenReportInBrowser
        }
        Should -Invoke Start-RestoreAnswerServerHC -Times 0 -Exactly
        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 1: Choose a configuration'
    }
    It ('changes an answer of the answer file for this restore only, and ' +
        'keeps the change when another file is chosen') {
        Mock Start-RestoreAnswerServerHC {
            $script:handedOver = @(
                $Answers.Keys | ForEach-Object { "$_=$($Answers[$_])" }
            )
            [pscustomobject]@{
                PipeName   = 'ComputerSnapshot-test'
                PowerShell = $null
            }
        }
        $file = "$root\Answers\Kiosk\Gent\Kiosk.json"
        $before = Get-Content -LiteralPath $file -Raw
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        & $chooseAnswerFile 'Kiosk\Gent\Kiosk.json'

        $rows = & $answerRows
        $rows[2].Cells[1].Value = '192.0.2.99'
        $rows[2].Cells[2].Value |
            Should -Be "$([char]0x2713) Changed for this restore"

        (& $find 'WizardBack').PerformClick()
        & $chooseAnswerFile 'Kiosk\Brussels\Kiosk.json'

        $rows = & $answerRows
        @($rows | ForEach-Object { $_.Cells[1].Value }) | Should -Be @(
            'kiosk-brussels', $null, '192.0.2.99'
        )

        # A grid that sizes its rows hands over an empty colour after a
        # password, which painted the next answer black while typed
        $grid = $wizard.Tag.AnswerGrid
        $grid.CurrentCell = $rows[1].Cells[1]
        $null = $grid.BeginEdit($true)
        $grid.EditingControl.Text = 'Typed-secret!42'
        [Windows.Forms.Application]::DoEvents()
        $grid.CurrentCell = $rows[2].Cells[1]
        $null = $grid.BeginEdit($true)
        $grid.EditingControl.BackColor |
            Should -Be ([Drawing.SystemColors]::Window)
        $grid.EditingPanel.BackColor |
            Should -Be ([Drawing.SystemColors]::Window)
        $null = $grid.EndEdit()

        $rows[1].Cells[1].Value | Should -Be 'Typed-secret!42'
        $next.PerformClick()

        $review = & $find 'ReviewAnswers'
        @($review.Items | ForEach-Object { $_.SubItems[2].Text }) |
            Should -Be @('Answer file', 'Typed', 'Changed')

        $next.PerformClick()

        $handedOver | Should -Be @(
            '{{password:Password}}=Typed-secret!42'
            '{{ipv4address:Server}}=192.0.2.99'
        )
        Should -Invoke Start-ConfigurationJobHC @once -ParameterFilter {
            $AnswerPipe -eq 'ComputerSnapshot-test' -and
            $AnswerFile -like '*\Answers\Kiosk\Brussels\Kiosk.json'
        }
        Get-Content -LiteralPath $file -Raw | Should -BeExactly $before
    }
    It ('reloads the answers of the answer file, also after it is edited, ' +
        'and keeps the answers it leaves open') {
        Mock Show-WizardErrorHC
        $reload = & $find 'ReloadAnswerFile'
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        $reload.Visible | Should -BeFalse

        & $chooseAnswerFile 'Kiosk\Gent\Kiosk.json'
        $reload.Visible | Should -BeTrue
        (& $answerRows)[2].Cells[1].Value = '192.0.2.99'

        (& $find 'WizardBack').PerformClick()
        & $chooseAnswerFile 'Kiosk\Brussels\Kiosk.json'
        $rows = & $answerRows
        $rows[2].Cells[1].Value | Should -Be '192.0.2.99'
        $rows[1].Cells[1].Value = 'Typed-secret!42'

        $reload.PerformClick()

        $rows = & $answerRows
        @($rows | ForEach-Object { $_.Cells[1].Value }) | Should -Be @(
            'kiosk-brussels', 'Typed-secret!42', '192.0.2.10'
        )
        $rows[2].Cells[2].Value |
            Should -Be "$([char]0x2713) From the answer file"
        $next.Enabled | Should -BeTrue

        $file = "$root\Answers\Kiosk\Brussels\Kiosk.json"
        Write-TestJsonHC $file @{
            Answers = [ordered]@{
                '{{input:Account}}'      = 'kiosk-brussels'
                '{{ipv4address:Server}}' = '192.0.2.11'
            }
        }
        $reload.PerformClick()
        (& $answerRows)[2].Cells[1].Value | Should -Be '192.0.2.11'

        Remove-Item -LiteralPath $file
        $reload.PerformClick()
        Should -Invoke Show-WizardErrorHC @once -ParameterFilter {
            $Caption -eq 'Answer file error'
        }
        (& $answerRows)[2].Cells[1].Value | Should -Be '192.0.2.11'

        $next.PerformClick()
        $reload.Visible | Should -BeFalse
    }
    It ('lists the installers under Software to uncheck, hides the ' +
        'questions of an unchecked one and leaves it out of the restore') {
        $null = New-Item -Path "$root\Software" -ItemType Directory
        foreach ($file in @('a.exe', 'b.exe', 'c.exe')) {
            $null = New-Item -Path "$root\Software\$file" -ItemType File
        }
        Write-TestJsonHC "$root\Configurations\Software.json" ([ordered]@{
                SchemaVersion = 3
                Items         = [ordered]@{
                    UserAccounts = @([ordered]@{ Name = '{{input:Account}}' })
                    Software     = [ordered]@{
                        Install = @(
                            [ordered]@{ ExecutablePath = 'Software\a.exe' }
                            [ordered]@{
                                ExecutablePath = 'Software\b.exe'
                                Arguments      = '/S'
                                TimeoutMinutes = '{{number:Minutes for b}}'
                            }
                        )
                    }
                }
            })
        Write-TestJsonHC "$root\Configurations\Installers.json" ([ordered]@{
                SchemaVersion = 3
                Items         = [ordered]@{
                    Software = [ordered]@{
                        Install = @(
                            [ordered]@{ ExecutablePath = 'Software\c.exe' }
                        )
                    }
                }
            })
        (& $find 'RefreshConfigurations').PerformClick()
        & $chooseConfiguration 'Software'
        $next.PerformClick()
        $next.PerformClick()

        $grid = $wizard.Tag.AnswerGrid
        $installers = @($grid.Rows | Where-Object { $_.Tag.Software })
        @($installers | ForEach-Object { $_.Cells[0].Value }) |
            Should -Be @('Install a.exe', 'Install b.exe /S')
        @($installers | ForEach-Object { $_.Cells[1].Value }) |
            Should -Be @($true, $true)
        $minutes = $grid.Rows | Where-Object {
            $_.Tag.Question.Placeholder -eq '{{number:Minutes for b}}'
        }
        $minutes.Index | Should -BeLessThan $installers[0].Index
        (& $find 'AnswerGridSummary').Text |
            Should -Be ('2 of 2 answer(s) still needed; ' +
                '2 of 2 installer(s) checked')

        (& $answerRows)[0].Cells[1].Value = 'kiosk'
        $installers[1].Cells[1].Value = $false

        $minutes.Visible | Should -BeFalse
        $installers[1].Cells[2].Value | Should -Be 'Not installed'
        (& $find 'AnswerGridSummary').Text |
            Should -Be 'All answers are valid; 1 of 2 installer(s) checked'
        $next.Enabled | Should -BeTrue
        $next.PerformClick()

        $review = & $find 'ReviewAnswers'
        @($review.Items | Where-Object { $_.Group.Header -eq 'Software' } |
            ForEach-Object { $_.SubItems[1].Text }) |
            Should -Be @('Installs', 'Not installed')
        $next.PerformClick()

        Should -Invoke Start-ConfigurationJobHC @once -ParameterFilter {
            ($SkipSoftwareInstall -join ',') -eq '1' -and
            $AnswerPipe -eq 'ComputerSnapshot-test'
        }

        # Without questions, the step only chooses the installers
        & $chooseConfiguration 'Installers'
        $next.PerformClick()
        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 3: Choose the software to install'
        $rows = $wizard.Tag.AnswerGrid.Rows
        @($rows | Where-Object { $_.Tag.Software }).Count | Should -Be 1
        $next.PerformClick()
        $next.PerformClick()
        Should -Invoke Start-ConfigurationJobHC -Times 2 -Exactly
        Should -Invoke Start-ConfigurationJobHC @once -ParameterFilter {
            $ConfigurationFile -like '*\Installers.json' -and
            -not $SkipSoftwareInstall
        }
    }
    It ('shows the questions as an editable list like the review and ' +
        'checks each answer while it is typed') {
        Write-TestJsonHC "$root\Configurations\Registry.json" ([ordered]@{
                SchemaVersion = 3
                Items         = [ordered]@{
                    RegistryKeys = [ordered]@{
                        RunAsCurrentUser = [ordered]@{
                            RegistryKeys = @(
                                [ordered]@{
                                    Path  = 'HKCU:\Software\Example'
                                    Name  = 'Port'
                                    Type  = '{{input:Value type}}'
                                    Value = 1
                                }
                            )
                        }
                    }
                }
            })
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        $next.PerformClick()
        $grid = $wizard.Tag.AnswerGrid
        $rows = & $answerRows

        @($grid.Rows | Where-Object { $null -eq $_.Tag } |
            ForEach-Object { $_.Cells[0].Value }) |
            Should -Be @('User accounts', 'Time synchronization')
        @($grid.Columns.HeaderText) |
            Should -Be @('Question', 'Answer', 'Check')
        $rows[0].Cells[2].Value | Should -Be 'A value is required.'
        $rows[2].Cells[2].Value |
            Should -Be 'Enter an IPv4 address, such as 192.0.2.10.'
        $next.Enabled | Should -BeFalse

        $rows[1].Cells[1].Value = 'Typed-secret!42'
        $rows[1].Cells[1].FormattedValue |
            Should -Be ([string]([char]0x25CF) * 8)
        $grid.CurrentCell = $rows[1].Cells[1]
        $null = $grid.BeginEdit($true)
        $grid.EditingControl.UseSystemPasswordChar | Should -BeTrue
        $null = $grid.EndEdit()
        $rows[2].Cells[1].Value = '192.0.2.300'
        $rows[2].Cells[2].Value |
            Should -Be 'Enter an IPv4 address, such as 192.0.2.10.'
        $rows[2].Cells[2].Style.ForeColor |
            Should -Be ([Drawing.Color]::Firebrick)
        $rows[2].Cells[1].Value = '192.0.2.30'

        $grid.CurrentCell = $rows[0].Cells[1]
        $null = $grid.BeginEdit($true)
        $grid.EditingControl.UseSystemPasswordChar | Should -BeFalse
        $grid.EditingControl.Text = 'kiosk'

        $rows[0].Cells[2].Value | Should -Be ([string][char]0x2713)
        $next.Enabled | Should -BeTrue
        (& $find 'AnswerGridSummary').Text | Should -Be 'All answers are valid'

        foreach ($step in 1..3) {
            (& $find 'WizardBack').PerformClick()
        }
        (& $find 'RefreshConfigurations').PerformClick()
        & $chooseConfiguration 'Registry'
        $next.PerformClick()
        $next.PerformClick()

        $cell = (& $answerRows)[0].Cells[1]
        $cell | Should -BeOfType [Windows.Forms.DataGridViewComboBoxCell]
        @($cell.Items) -ccontains 'DWord' | Should -BeTrue
        $cell.Value = 'DWord'
        $next.Enabled | Should -BeTrue
    }
    It ('fills in what the answer file answers, keeps typed answers on ' +
        'Back and hands only those over by pipe') {
        # The wizard forgets the answers once they are handed over
        Mock Start-RestoreAnswerServerHC {
            $script:handedOver = @(
                $Answers.Keys | ForEach-Object { "$_=$($Answers[$_])" }
            )
            [pscustomobject]@{
                PipeName   = 'ComputerSnapshot-test'
                PowerShell = $null
            }
        }
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        & $chooseAnswerFile 'Kiosk\Brussels\Kiosk.json'

        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 4: Answer the questions'
        $rows = & $answerRows
        @($rows | ForEach-Object { $_.Cells[1].Value }) |
            Should -Be @('kiosk-brussels', $null, '192.0.2.10')
        $rows[1].Cells[2].Value | Should -Be 'A value is required.'
        $next.Enabled | Should -BeFalse
        $rows[1].Cells[1].Value = 'Typed-secret!42'

        (& $find 'WizardBack').PerformClick()
        $next.PerformClick()

        (& $answerRows)[1].Cells[1].Value |
            Should -BeExactly 'Typed-secret!42'

        $next.PerformClick()

        $review = & $find 'ReviewAnswers'
        $password = $review.Items[1]
        $password.SubItems[1].Text | Should -Not -Match 'Typed-secret'
        $password.SubItems[2].Text | Should -Be 'Typed'

        $next.PerformClick()

        Should -Invoke Start-RestoreAnswerServerHC @once
        $handedOver | Should -Be @('{{password:Password}}=Typed-secret!42')
        Should -Invoke Start-ConfigurationJobHC @once -ParameterFilter {
            $AnswerPipe -eq 'ComputerSnapshot-test' -and
            $AnswerFile -like '*\Answers\Kiosk\Brussels\Kiosk.json'
        }
        $wizard.Tag.Answers | Should -BeNullOrEmpty
    }
    It ('forgets the answer file and its passwords once the restore has ' +
        'started') {
        Mock Start-RestoreAnswerServerHC {
            [pscustomobject]@{
                PipeName   = 'ComputerSnapshot-test'
                PowerShell = $null
            }
        }
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        & $chooseAnswerFile 'Kiosk\Brussels\Kiosk.json'
        $rows = & $answerRows
        $rows[1].Cells[1].Value = 'Typed-secret!42'
        $grid = $wizard.Tag.AnswerGrid
        $wizard.Tag.FileAnswers.Count | Should -BeGreaterThan 0
        $next.PerformClick()
        $next.PerformClick()

        Should -Invoke Start-ConfigurationJobHC @once
        $wizard.Tag.FileAnswers | Should -BeNullOrEmpty
        $wizard.Tag.AnswerFile | Should -BeNullOrEmpty
        $wizard.Tag.ConfigurationFile | Should -BeNullOrEmpty
        @($grid.Rows | Where-Object { $null -ne $_.Tag.FileValue }) |
            Should -BeNullOrEmpty
    }
    It ('stops and forgets the answer server when the restore cannot start') {
        Mock Stop-RestoreAnswerServerHC
        Mock Start-ConfigurationJobHC { throw 'Could not start' }
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        & $chooseAnswerFile 'Kiosk\Brussels\Kiosk.json'
        (& $answerRows)[1].Cells[1].Value = 'Typed-secret!42'
        $next.PerformClick()

        $next.PerformClick()

        Should -Invoke Stop-RestoreAnswerServerHC @once
        Should -Invoke Show-WizardErrorHC @once
        $wizard.Tag.AnswerServers.Count | Should -Be 0
    }
    It ('asks every question without an answer file, and goes straight to ' +
        'the review when the checked sections ask nothing') {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        $next.PerformClick()

        $rows = & $answerRows
        $rows.Count | Should -Be 3
        $rows[0].Cells[1].Value = 'kiosk'
        $rows[1].Cells[1].Value = 'Typed-secret!42'
        $rows[2].Cells[1].Value = '192.0.2.30'
        $next.PerformClick()

        @((& $find 'ReviewAnswers').Items |
            ForEach-Object { $_.SubItems[2].Text } | Select-Object -Unique) |
            Should -Be @('Typed')
        (& $find 'ReviewAnswerFile').Text | Should -Be 'None'

        foreach ($step in 1..4) {
            (& $find 'WizardBack').PerformClick()
        }
        & $chooseConfiguration 'Plain'
        $next.PerformClick()

        (& $find 'WizardStepTitle').Text |
            Should -Be 'Step 3: Review and restore'
        $review = & $find 'ReviewAnswers'
        $review.Items.Count | Should -Be 1
        $review.Items[0].Text | Should -Be 'No questions'
        $review.Items[0].Group.Header | Should -Be 'User accounts'

        $next.PerformClick()

        Should -Invoke Start-ConfigurationJobHC @once -ParameterFilter {
            $ConfigurationFile -like '*\Plain.json' -and -not $AnswerFile
        }
    }
    It 'accepts only an answer file that answers everything when unattended' {
        & $chooseConfiguration 'Prompted'
        (& $find 'Unattended').Checked = $true
        $next.PerformClick()
        $list = & $find 'AnswerFiles'

        $list.SelectedItems.Count | Should -Be 0
        $next.Enabled | Should -BeFalse
        foreach ($item in @($list.Items)) {
            $usable = $item.Text -eq 'Kiosk\Gent\Kiosk.json'
            $item.Tag.Usable | Should -Be $usable -Because $item.Text
        }

        & $chooseAnswerFile 'Kiosk\Gent\Kiosk.json'
        (& $find 'ReviewUnattended').Visible | Should -BeTrue
        (& $find 'ReviewUnattendedCaption').Visible | Should -BeTrue
        (& $find 'ReviewUnattended').Text | Should -BeLike 'Nothing is asked*'
        $next.PerformClick()

        Should -Invoke Start-ConfigurationJobHC @once -ParameterFilter {
            $Unattended -and -not $OpenReportInBrowser
        }
    }
    It 'creates a new answer file in a subfolder of Answers' {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()

        (& $find 'NewAnswerFile').Text = 'Kiosk\Antwerp\Kiosk'
        (& $find 'CreateAnswerFile').PerformClick()

        $path = "$root\Answers\Kiosk\Antwerp\Kiosk.json"
        $path | Should -Exist
        $document = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $answers = $document.Answers
        @($answers.PSObject.Properties.Name | Sort-Object) | Should -Be @(
            '{{input:Account}}', '{{ipv4address:Server}}', '{{password:Password}}'
        )
        @($answers.PSObject.Properties.Value | Where-Object { $_ }).Count |
            Should -Be 0
        $item = (& $find 'AnswerFiles').Items |
            Where-Object Text -eq 'Kiosk\Antwerp\Kiosk.json'
        $item.SubItems[1].Text | Should -Be '0 of 3'
        (& $find 'AnswerFileStatus').Text |
            Should -BeLike 'Created Answers\Kiosk\Antwerp\Kiosk.json*'

        foreach ($name in @('..\Escape', 'C:\Escape.json', '')) {
            (& $find 'NewAnswerFile').Text = $name
            (& $find 'CreateAnswerFile').PerformClick()
        }
        Should -Invoke Show-WizardErrorHC -Times 3 -Exactly -ParameterFilter {
            $Caption -eq 'Answer file error'
        }
        "$root\Escape.json" | Should -Not -Exist
    }
    It 'refuses answer file names with characters Windows does not allow' {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()

        foreach ($name in @('a:b', 'x*y', 'Kiosk\what?')) {
            (& $find 'NewAnswerFile').Text = $name
            (& $find 'CreateAnswerFile').PerformClick()
        }

        Should -Invoke Show-WizardErrorHC -Times 3 -Exactly -ParameterFilter {
            $Caption -eq 'Answer file error' -and
            $Text -like '*Enter a file name inside the Answers folder*'
        }
        @(Get-ChildItem -LiteralPath "$root\Answers" -Recurse -File).Name |
            Should -Not -Contain 'a:b.json'
    }
    It 'refuses answer file names that end in a folder or are devices' {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()

        foreach ($name in @('Kiosk\', 'Kiosk/', 'CON', 'Kiosk\nul.json')) {
            (& $find 'NewAnswerFile').Text = $name
            (& $find 'CreateAnswerFile').PerformClick()
        }

        Should -Invoke Show-WizardErrorHC -Times 4 -Exactly -ParameterFilter {
            $Caption -eq 'Answer file error' -and
            $Text -like '*Enter a file name inside the Answers folder*'
        }
        "$root\Answers\Kiosk\.json" | Should -Not -Exist
    }
    It 'releases the handle of the process the restore started' {
        $stream = New-Object IO.MemoryStream
        $handle = $stream
        Mock Start-ConfigurationJobHC { $handle }.GetNewClosure()
        & $chooseConfiguration 'Plain'
        $next.PerformClick()
        $next.PerformClick()

        Should -Invoke Start-ConfigurationJobHC @once
        $stream.CanRead | Should -BeFalse
    }
    It 'keeps the state when the chosen answer file cannot be read' {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        $item = (& $find 'AnswerFiles').Items |
            Where-Object Text -eq 'Kiosk\Gent\Kiosk.json'
        $item.Selected = $true
        '{"Answers":' | Set-Content -LiteralPath "$root\Answers\Kiosk\Gent\Kiosk.json"

        $next.PerformClick()

        Should -Invoke Show-WizardErrorHC @once
        $wizard.Tag.AnswerFile | Should -BeNullOrEmpty
        $wizard.Tag.FileAnswers | Should -BeNullOrEmpty
        $wizard.Tag.Step | Should -Be 'AnswerFile'
    }
    It 'keeps the questions grid when a new one cannot be built' {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        $next.PerformClick()
        $oldGrid = $wizard.Tag.AnswerGrid
        Mock New-RestoreAnswerGridHC { throw 'Grid failed' }

        {
            Set-RestoreWizardQuestionsHC -Wizard $wizard -Questions (
                $wizard.Tag.Questions
            )
        } | Should -Throw '*Grid failed*'

        $oldGrid.IsDisposed | Should -BeFalse
        $wizard.Tag.AnswerGrid | Should -Be $oldGrid
        (& $find 'AnswerGridHost').Controls.Contains($oldGrid) |
            Should -BeTrue
    }
    It 'shows the guidance labels without mnemonics' {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()

        (& $find 'AnswerFileStatus').UseMnemonic | Should -BeFalse
        (& $find 'AnswerGridSummary').UseMnemonic | Should -BeFalse
    }
    It 'leaves no new folder behind when the answer file cannot be created' {
        Mock New-RestoreAnswerFileHC { throw 'Template failed' }
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()

        (& $find 'NewAnswerFile').Text = 'Fresh\Sub\Kiosk'
        (& $find 'CreateAnswerFile').PerformClick()

        Should -Invoke Show-WizardErrorHC @once -ParameterFilter {
            $Text -like '*Template failed*'
        }
        "$root\Answers\Fresh" | Should -Not -Exist
        "$root\Answers\Kiosk" | Should -Exist
    }
    It 'reports configuration problems on Next and stays on the sections' {
        Write-TestJsonHC "$root\Configurations\Broken.json" @{
            SchemaVersion = 3
            Items         = @{
                Software = @{
                    Install = @(
                        @{
                            ExecutablePath = 'Missing\setup.exe'
                            Arguments      = '{{input:Arguments}}'
                        }
                    )
                }
            }
        }
        (& $find 'RefreshConfigurations').PerformClick()
        & $chooseConfiguration 'Broken'

        $next.PerformClick()

        $wizard.Tag.Step | Should -Be 'Sections'
        Should -Invoke Show-WizardErrorHC @once -ParameterFilter {
            $Caption -eq 'Restore error' -and
            $Text -like "*Install[[]0].ExecutablePath: file 'Missing*"
        }
    }
    It ('ignores the events of controls that are taken out of the wizard ' +
        'while it closes') {
        & $chooseConfiguration 'Prompted'
        $next.PerformClick()
        $list = & $find 'AnswerFiles'
        $detached = New-Object Windows.Forms.Label

        Get-RestoreWizardHC $detached | Should -BeNullOrEmpty
        { Update-RestoreWizardButtonsHC -Wizard $null } | Should -Not -Throw
        { Update-RestoreAnswerFileListHC -Wizard $null } | Should -Not -Throw
        { Show-RestoreWizardStepHC -Wizard $null -Step 'Sections' } |
            Should -Not -Throw
        Find-RestoreWizardControlHC $null 'WizardNext' | Should -BeNullOrEmpty

        $list.Parent.Controls.Remove($list)
        { $list.Items[2].Selected = $true } | Should -Not -Throw
        $list.Dispose()
        $detached.Dispose()
    }
    It ('shows the configuration and answer file at the top of the window ' +
        'through the steps') {
        $form = $wizard.FindForm()
        $configuration = $form.Controls.Find('SelectedConfiguration', $true)[0]
        $answerFile = $form.Controls.Find('SelectedAnswerFile', $true)[0]

        $configuration.Visible | Should -BeFalse
        $configuration.Font.Size | Should -BeGreaterThan $wizard.Font.Size

        $prompted = (& $find 'Configurations').Items |
            Where-Object Text -eq 'Prompted'
        $prompted.Selected = $true
        $configuration.Text | Should -Be 'Prompted'
        $configuration.Visible | Should -BeTrue
        $answerFile.Visible | Should -BeFalse

        $next.PerformClick()
        $next.PerformClick()
        $answerFile.Text | Should -Be 'Answer file: None'

        $item = (& $find 'AnswerFiles').Items |
            Where-Object Text -eq 'Kiosk\Gent\Kiosk.json'
        $item.Selected = $true
        $answerFile.Text | Should -Be 'Answer file: Kiosk\Gent\Kiosk.json'

        $next.PerformClick()
        $configuration.Text | Should -Be 'Prompted'
        $answerFile.Text | Should -Be 'Answer file: Kiosk\Gent\Kiosk.json'

        foreach ($step in 1..$($wizard.Tag.History.Count - 1)) {
            (& $find 'WizardBack').PerformClick()
        }
        & $chooseConfiguration 'Plain'
        $next.PerformClick()
        $configuration.Text | Should -Be 'Plain'
        $answerFile.Visible | Should -BeFalse
    }
    It ('shows the computer and user, with the administrator restart ' +
        'button to the right of the header') {
        $button = New-Object Windows.Forms.Button
        $button.Name = 'RestartAsAdministrator'
        $panel = New-Object Windows.Forms.FlowLayoutPanel
        $panel.AutoSize = $true
        $panel.Controls.Add($button)
        $form = New-Object Windows.Forms.Form
        $form.ClientSize = New-Object Drawing.Size 820, 200
        try {
            $headerParams = @{
                ElevationPanel = $panel
                ComputerName   = 'KIOSK01'
                UserName       = 'CONTOSO\R&D user'
            }
            $header = New-WizardHeaderHC @headerParams
            $header.Dock = 'Top'
            $form.Controls.Add($header)
            $form.Show()
            Show-WizardHeaderHC -Form $form -Configuration 'Kiosk'

            $label = $form.Controls.Find('SelectedConfiguration', $true)[0]
            $computer = $form.Controls.Find('WizardComputerName', $true)[0]
            $user = $form.Controls.Find('WizardUserName', $true)[0]
            $computer.Text | Should -Be 'KIOSK01'
            $user.Text | Should -Be 'CONTOSO\R&D user'
            $user.UseMnemonic | Should -BeFalse
            $identity = $computer.Parent
            $header.GetColumn($identity) | Should -Be 1
            $header.GetColumn($panel) | Should -Be 2
            $label.Parent.Right | Should -BeLessOrEqual $identity.Left
            $identity.Right | Should -BeLessOrEqual $panel.Left

            # Nothing restored, as on the Export tab: still shown
            Show-WizardHeaderHC -Form $form
            $computer.Visible | Should -BeTrue
            $user.Visible | Should -BeTrue
        }
        finally {
            $form.Dispose()
        }
    }
    It 'shows the computer and user the wizard runs as by default' {
        $form = New-Object Windows.Forms.Form
        try {
            $form.Controls.Add((New-WizardHeaderHC))
            $form.Controls.Find('WizardComputerName', $true)[0].Text |
                Should -Be $env:COMPUTERNAME
            $form.Controls.Find('WizardUserName', $true)[0].Text |
                Should -Be (
                    [Security.Principal.WindowsIdentity]::GetCurrent().Name
                )
        }
        finally {
            $form.Dispose()
        }
    }
    It 'keeps the steps and buttons inside the minimum window size' {
        $form = $wizard.FindForm()
        $form.ClientSize = New-Object Drawing.Size 640, 440
        & $chooseConfiguration 'Prompted'
        [Windows.Forms.Application]::DoEvents()

        foreach ($name in @(
                'SnapshotItems', 'RebootComputer', 'Unattended', 'WizardNext',
                'WizardBack'
            )) {
            $control = & $find $name
            $control.Right |
                Should -BeLessOrEqual $control.Parent.ClientSize.Width
            $control.Bottom |
                Should -BeLessOrEqual $control.Parent.ClientSize.Height
        }
    }
}
