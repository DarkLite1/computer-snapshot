#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

BeforeAll {
    Import-Module "$PSScriptRoot\..\Common\Configuration.psm1" -Force
    . "$PSScriptRoot\..\Common\Section.ps1"
    . "$PSScriptRoot\..\Common\RestoreInput.ps1"
    . "$PSScriptRoot\Common\Restore input.ps1"
}

Describe 'Answers handed over by the wizard' {
    BeforeEach {
        $dictionaryType = (
            'System.Collections.Generic.Dictionary[string,string]'
        )
        $wizardAnswers = New-Object $dictionaryType ([StringComparer]::Ordinal)
        $wizardAnswers['{{input:Name}}'] = 'kiosk'
        $wizardAnswers['{{input:name}}'] = 'other'
        $wizardAnswers['{{password:Password}}'] = "Test-only`r`n""pass""!"
        $server = $null
    }
    AfterEach {
        if ($server) {
            Stop-RestoreAnswerServerHC -Server $server
        }
    }
    It 'closes at once when stopped before anyone connected' {
        $server = Start-RestoreAnswerServerHC -Answers $wizardAnswers -TimeoutSeconds 120
        # Let the server start waiting for a connection
        Start-Sleep -Milliseconds 500

        $stopwatch = [Diagnostics.Stopwatch]::StartNew()
        Stop-RestoreAnswerServerHC -Server $server
        $server = $null

        $stopwatch.Elapsed.TotalSeconds | Should -BeLessThan 10
    }
    It 'hands every answer over once, from memory, with case-sensitive keys' {
        $server = Start-RestoreAnswerServerHC -Answers $wizardAnswers

        $received = Receive-RestoreAnswersHC -PipeName $server.PipeName

        $received.Count | Should -Be 3
        $received['{{input:Name}}'] | Should -BeExactly 'kiosk'
        $received['{{input:name}}'] | Should -BeExactly 'other'
        $received['{{password:Password}}'] |
            Should -BeExactly "Test-only`r`n""pass""!"
        $server.PipeName | Should -Match '^ComputerSnapshot-[0-9a-f]{32}$'
        $server.PipeName | Should -Not -Match 'kiosk'

        {
            $receiveParams = @{
                PipeName       = $server.PipeName
                TimeoutSeconds = 1
            }
            Receive-RestoreAnswersHC @receiveParams
        } | Should -Throw
    }
    It 'fails quickly when no wizard serves the answers' {
        $pipeName = 'ComputerSnapshot-' + [guid]::NewGuid().ToString('N')

        { Receive-RestoreAnswersHC -PipeName $pipeName -TimeoutSeconds 1 } |
            Should -Throw
    }
}

Describe 'Answer file reading and resolution' {
    BeforeEach {
        $answerPath = Join-Path $TestDrive 'answers.json'
        $items = @{
            UserAccounts = @(
                @{
                    Name     = '{{input:Account}}'
                    Password = '{{password:Password}}'
                }
            )
        }
    }
    It ('uses supplied answers without prompting, deduplicates fields ' +
        'and records secrets') {
        ('{"Answers":{"{{input:Account}}":"Example",' +
            '"{{password:Password}}":"Test-secret!42"}}') |
            Set-Content -LiteralPath $answerPath
        $items.UserAccounts += @{ Name = '{{input:Account}}' }
        $answers = Read-RestoreAnswerFileHC $answerPath
        $params = @{
            Items      = $items
            Answers    = $answers
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }
        $result = Resolve-RestoreInputHC @params
        $items.UserAccounts[0].Name | Should -Be 'Example'
        $items.UserAccounts[1].Name | Should -Be 'Example'
        $result.Values.Count | Should -Be 2
        $result.SecretValues | Should -Be @('Test-secret!42')
    }
    It 'prompts only for missing or null answers' {
        ('{"Answers":{"{{input:Account}}":"Example",' +
            '"{{password:Password}}":null}}') |
            Set-Content -LiteralPath $answerPath
        $answers = Read-RestoreAnswerFileHC $answerPath
        $params = @{
            Items      = $items
            Answers    = $answers
            ReadValues = (New-FakeReadValuesHC {
                param($field)
                $field.Placeholder | Should -Be '{{password:Password}}'
                'Prompt-secret!42'
            })
        }
        $result = Resolve-RestoreInputHC @params
        $result.Values['{{input:Account}}'] | Should -Be 'Example'
        $result.SecretValues | Should -Be @('Prompt-secret!42')
    }
    It ('fails unattended on all missing answers before mutating data ' +
        'or prompting') {
        $before = $items | ConvertTo-Json -Depth 10
        $params = @{
            Items      = $items
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }
        $failure = { Resolve-RestoreInputHC @params } |
            Should -Throw '*missing answers*' -PassThru
        $failure.Exception.Message | Should -Match '\{\{input:Account\}\}'
        $failure.Exception.Message |
            Should -Match '\{\{password:Password\}\}'
        ($items | ConvertTo-Json -Depth 10) | Should -BeExactly $before
    }
    It 'refuses an answer key with text around the placeholder' {
        '{"Answers":{"Kiosk {{input:Account}}":"Example"}}' |
            Set-Content -LiteralPath $answerPath
        { Read-RestoreAnswerFileHC $answerPath } |
            Should -Throw '*every answer key must be a complete placeholder*'
    }
    It 'matches complete placeholder keys exactly, including case' {
        '{"Answers":{"{{input:account}}":"Example"}}' |
            Set-Content -LiteralPath $answerPath
        {
            $params = @{
                Items      = $items
                Answers    = (Read-RestoreAnswerFileHC $answerPath)
                Unattended = $true
                ReadValues = { throw 'Unexpected prompt' }
            }
            Resolve-RestoreInputHC @params
        } |
            Should -Throw '*missing answers*{{input:Account}}*'
    }
    It ('supports unattended configurations without placeholders or ' +
        'an answer file') {
        $params = @{
            Items      = @{ UserAccounts = @(@{ Name = 'Existing' }) }
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }
        $result = Resolve-RestoreInputHC @params
        $result.Values.Count | Should -Be 0
    }
    It ('preserves distinct case-sensitive keys and literal escaped values ' +
        'on both PowerShell versions') {
        ('{"Answers":{"{{input:Name}}":"Example","{{input:name}}":"Other",' +
            '"{{password:Secret}}":"line1\n\"&<>\\line2"}}') |
            Set-Content -LiteralPath $answerPath
        $answers = Read-RestoreAnswerFileHC $answerPath
        $answers['{{input:Name}}'] | Should -BeExactly 'Example'
        $answers['{{input:name}}'] | Should -BeExactly 'Other'
        $answers['{{password:Secret}}'] |
            Should -BeExactly ("line1`n" + '"&<>\line2')
    }
    It 'rejects duplicate answer keys rather than silently choosing a value' {
        ('{"Answers":{"{{input:Account}}":null,' +
            '"{{input:Account}}":"Example"}}') |
            Set-Content -LiteralPath $answerPath
        { Read-RestoreAnswerFileHC $answerPath } |
            Should -Throw '*duplicate answer key*'
    }
    It 'keeps interactive cancellation behavior when an answer is missing' {
        { Resolve-RestoreInputHC -Items $items -ReadValues { $null } } |
            Should -Throw '*Restore cancelled*'
    }
    It 'validates IPv4 and prefix answers and converts a prefix to an integer' {
        ('{"Answers":{"{{ipv4address:Server}}":"192.0.2.10",' +
            '"{{ipv4prefix:Prefix}}":"24"}}') |
            Set-Content -LiteralPath $answerPath
        $data = @{
            Address = '{{ipv4address:Server}}'
            Prefix  = '{{ipv4prefix:Prefix}}'
        }
        $params = @{
            Items      = $data
            Answers    = (Read-RestoreAnswerFileHC $answerPath)
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }
        $null = Resolve-RestoreInputHC @params
        $data.Address | Should -Be '192.0.2.10'
        $data.Prefix | Should -BeOfType ([int])
        $data.Prefix | Should -Be 24
    }
    It ('rejects invalid supplied answers without revealing ' +
        'their values') -ForEach @(
        @{ Key = '{{ipv4address:Server}}'; Value = 'INVALID-secret-value' }
        @{ Key = '{{ipv4prefix:Prefix}}'; Value = '33-secret-value' }
        @{ Key = '{{ipv4address:Server}}'; Value = 24 }
        @{ Key = '{{ipv6address:Server}}'; Value = '192.0.2.10' }
        @{ Key = '{{ipv6prefix:Prefix}}'; Value = '129-secret-value' }
        @{ Key = '{{password:Password}}'; Value = '' }
        @{ Key = '{{input:Account}}'; Value = @('secret-value') }
    ) {
        @{ Answers = @{ $Key = $Value } } | ConvertTo-Json -Depth 10 |
            Set-Content -LiteralPath $answerPath
        { Read-RestoreAnswerFileHC $answerPath } |
            Should -Throw '*must be a nonempty, valid*string*'
        try { Read-RestoreAnswerFileHC $answerPath }
        catch { [string]$_ | Should -Not -Match 'secret-value' }
    }
    It 'accepts a prefix answer written as a number or as text' -ForEach @(
        @{ Value = '24' }
        @{ Value = '"24"' }
    ) {
        ('{"Answers":{"{{ipv4prefix:Prefix}}":' + $Value + '}}') |
            Set-Content -LiteralPath $answerPath

        $answers = Read-RestoreAnswerFileHC $answerPath

        $answers['{{ipv4prefix:Prefix}}'] | Should -BeExactly '24'
    }
    It 'accepts IPv6 answers, and an IPv6 prefix as a number or as text' {
        ('{"Answers":{"{{ipv6address:Server}}":"2001:DB8::10",' +
            '"{{ipv6prefix:Prefix}}":64}}') |
            Set-Content -LiteralPath $answerPath

        $answers = Read-RestoreAnswerFileHC $answerPath

        $answers['{{ipv6address:Server}}'] | Should -BeExactly '2001:DB8::10'
        $answers['{{ipv6prefix:Prefix}}'] | Should -BeExactly '64'
    }
    It ('rejects the prefix answer <Value> without revealing other ' +
        'answers') -ForEach @(
        @{ Value = '24.5' }
        @{ Value = '0' }
        @{ Value = '33' }
        @{ Value = 'true' }
    ) {
        ('{"Answers":{"{{password:Password}}":"Other-secret-value",' +
            '"{{ipv4prefix:Prefix}}":' + $Value + '}}') |
            Set-Content -LiteralPath $answerPath

        $failure = { Read-RestoreAnswerFileHC $answerPath } |
            Should -Throw '*valid ipv4prefix string or number*' -PassThru
        $failure.Exception.Message | Should -Not -Match 'secret-value'
    }
    It 'accepts a number answer written as a number or as text' -ForEach @(
        @{ Value = '15' }
        @{ Value = '"15"' }
    ) {
        ('{"Answers":{"{{number:Minutes}}":' + $Value + '}}') |
            Set-Content -LiteralPath $answerPath

        $answers = Read-RestoreAnswerFileHC $answerPath

        $answers['{{number:Minutes}}'] | Should -BeExactly '15'
    }
    It ('rejects the number answer <Value> without revealing other ' +
        'answers') -ForEach @(
        @{ Value = '1.5' }
        @{ Value = 'true' }
        @{ Value = '"015"' }
        @{ Value = '"abc"' }
        @{ Value = '1e3' }
        @{ Value = '9223372036854775808' }
    ) {
        ('{"Answers":{"{{password:Password}}":"Other-secret-value",' +
            '"{{number:Minutes}}":' + $Value + '}}') |
            Set-Content -LiteralPath $answerPath

        $failure = { Read-RestoreAnswerFileHC $answerPath } |
            Should -Throw '*valid number string or number*' -PassThru
        $failure.Exception.Message | Should -Not -Match 'secret-value'
    }
    It 'fills in a number answer from an answer file as a number' {
        '{"Answers":{"{{number:Minutes}}":30}}' |
            Set-Content -LiteralPath $answerPath
        $data = @{
            Software = @{
                Install = @(
                    @{
                        ExecutablePath = 'Setup.exe'
                        TimeoutMinutes = '{{number:Minutes}}'
                    }
                )
            }
        }
        $params = @{
            Items      = $data
            Answers    = (Read-RestoreAnswerFileHC $answerPath)
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }

        $null = Resolve-RestoreInputHC @params

        $data.Software.Install[0].TimeoutMinutes | Should -BeOfType ([int])
        $data.Software.Install[0].TimeoutMinutes | Should -Be 30
    }
    It 'accepts supplied answers that are numbers, not text' {
        $data = @{
            Prefix  = '{{ipv4prefix:Prefix}}'
            Minutes = '{{number:Minutes}}'
            Name    = 'Kiosk {{input:Site}}'
        }
        $params = @{
            Items      = $data
            Answers    = @{
                '{{ipv4prefix:Prefix}}' = 24
                '{{number:Minutes}}'    = 15.0
                '{{input:Site}}'        = 7
            }
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }

        $null = Resolve-RestoreInputHC @params

        $data.Prefix | Should -Be 24
        $data.Minutes | Should -Be 15
        $data.Name | Should -BeExactly 'Kiosk 7'
    }
    It 'fails an unattended restore before any item when a source is missing' {
        $data = @{
            CopyFilesFolders = @(
                @{
                    From             = 'missing-template.txt'
                    To               = 'C:\Example\template.txt'
                    FillPlaceholders = $true
                }
            )
        }
        $params = @{
            Items      = $data
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }

        { Resolve-RestoreInputHC @params -RootFolder $TestDrive } |
            Should -Throw '*Cannot discover file placeholders*'
        { Resolve-RestoreInputHC @params } |
            Should -Throw '*needs a RootFolder*'
    }
    It 'rejects invalid document shapes, keys and malformed JSON' -ForEach @(
        @{ Json = '[]' }
        @{ Json = '{"Answers":[]}' }
        @{ Json = '{"answers":{}}' }
        @{ Json = '{"Answers":{},"Unexpected":true}' }
        @{ Json = '{"Answers":{"Account":"Example"}}' }
        @{ Json = '{"Answers":{"{{input:Account}}":"SECRET-MALFORMED"' }
    ) {
        $Json | Set-Content -LiteralPath $answerPath
        { Read-RestoreAnswerFileHC $answerPath } | Should -Throw
        try { Read-RestoreAnswerFileHC $answerPath }
        catch { [string]$_ | Should -Not -Match 'SECRET-MALFORMED' }
    }
    It 'fails on a missing file instead of treating it as empty answers' {
        {
            Read-RestoreAnswerFileHC (Join-Path $TestDrive 'missing.json')
        } | Should -Throw
    }
    It ('uses the same answers for configuration and copied-file ' +
        'placeholders without changing the source') {
        $source = Join-Path $TestDrive 'template.txt'
        'host={{ipv4address:Server}};prefix={{ipv4prefix:Prefix}}' |
            Set-Content -LiteralPath $source
        $before = Get-Content -LiteralPath $source -Raw
        ('{"Answers":{"{{ipv4address:Server}}":"192.0.2.10",' +
            '"{{ipv4prefix:Prefix}}":"24"}}') |
            Set-Content -LiteralPath $answerPath
        $data = @{
            NtpTimeServers   = @{
                TimeServerNames = @('{{ipv4address:Server}}')
            }
            CopyFilesFolders = @(@{ From = $source; FillPlaceholders = $true })
        }
        $params = @{
            Items      = $data
            RootFolder = $TestDrive
            Answers    = (Read-RestoreAnswerFileHC $answerPath)
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }
        $result = Resolve-RestoreInputHC @params
        $result.Values.Count | Should -Be 2
        $data.NtpTimeServers.TimeServerNames[0] | Should -Be '192.0.2.10'
        (Get-Content -LiteralPath $source -Raw) | Should -BeExactly $before
    }
}

Describe 'Placeholders inside text' {
    It 'refuses a mistyped kind or case inside text, like a whole value' -ForEach @(
        @{ Text = 'Kiosk {{Input:Site}}' }
        @{ Text = 'Kiosk {{inptu:Site}} and {{input:Room}}' }
        @{ Text = '{{Input:Site}}' }
    ) {
        { Get-RestoreInputFieldsHC -Data @{ Name = $Text } } |
            Should -Throw '*use a complete*'
    }
    It 'leaves text that only looks similar alone' {
        $fields = @(
            Get-RestoreInputFieldsHC -Data @{
                A = 'Use {{ input }} or {{1:2}} here'
                B = 'Kiosk {{input:Site}}'
            }
        )

        $fields.Count | Should -Be 1
        $fields[0].Path | Should -Be 'Items.B'
    }
}

Describe 'Secret redaction in text' {
    It 'redacts a URL encoded secret written with lowercase hex digits' {
        $protectParams = @{
            Text         = 'path=a%2fb&x=1'
            SecretValues = @('a/b')
        }
        Protect-RestoreInputTextHC @protectParams |
            Should -Be 'path=[redacted]&x=1'
    }
    It 'redacts the JSON escaped form of a secret ending in a quote' {
        $protectParams = @{
            Text         = '{"password":"ab\""}'
            SecretValues = @('ab"')
        }
        Protect-RestoreInputTextHC @protectParams |
            Should -Be '{"password":"[redacted]"}'
    }
}

Describe 'Test-ConfigurationBeforeInputHC' {
    It ('leaves problems of placeholder values for later and reports ' +
        'the others') {
        $configuration = @{
            SchemaVersion = 3
            Items         = @{
                NetworkCards = @(
                    @{
                        FindBy = @{ Name = 'Ethernet' }
                        Change = @{
                            IPv4Settings = @{
                                IPAddress    = '{{ipv4address:Address}}'
                                PrefixLength = '{{ipv4prefix:Prefix}}'
                            }
                        }
                    }
                )
                Software     = @{
                    Install = @(
                        @{ ExecutablePath = '{{input:Installer}}' }
                        @{ ExecutablePath = 'Missing\setup.exe' }
                    )
                }
            }
        }

        $problems = @(
            Test-ConfigurationBeforeInputHC $configuration $TestDrive
        )

        $problems.Count | Should -Be 1 -Because ($problems -join '; ')
        $problems[0] |
            Should -BeLike "*Install[[]1].ExecutablePath: file 'Missing*"
    }
    It 'leaves a host name with a placeholder inside it for later' {
        $configuration = @{
            SchemaVersion = 3
            Items         = @{
                HostsFileEntries = @(
                    @{
                        IPAddress = '192.0.2.10'
                        Hostnames = @('printer-{{input:Site}}', 'bad name')
                    }
                )
            }
        }

        $problems = @(
            Test-ConfigurationBeforeInputHC $configuration $TestDrive
        )

        $problems.Count | Should -Be 1 -Because ($problems -join '; ')
        $problems[0] | Should -BeLike "*Hostnames[[]1]: 'bad name'*"
    }
    It 'leaves a registry value that is still a placeholder for later' {
        $configuration = @{
            SchemaVersion = 3
            Items         = @{
                RegistryKeys = @{
                    RunAsCurrentUser = @{
                        RegistryKeys = @(
                            @{
                                Path  = 'HKCU:\Software\Example'
                                Name  = 'Port'
                                Type  = 'DWord'
                                Value = '{{input:Port number}}'
                            }
                            @{
                                Path  = 'HKCU:\Software\Example'
                                Name  = 'Retries'
                                Type  = 'DWord'
                                Value = 'many'
                            }
                            @{
                                Path   = 'HKCU:\Software\Example'
                                Action = 'RemoveValue'
                            }
                        )
                    }
                }
            }
        }

        $problems = @(
            Test-ConfigurationBeforeInputHC $configuration $TestDrive
        )

        $problems.Count | Should -Be 2 -Because ($problems -join '; ')
        $problems[0] | Should -BeLike (
            '*RunAsCurrentUser.RegistryKeys[[]1].Value: ' +
            "'many' is not a number*"
        )
        $problems[1] | Should -BeLike (
            '*RunAsCurrentUser.RegistryKeys[[]2].Name: ' +
            'required for Action RemoveValue'
        )
    }
}

Describe 'Answer template generation' {
    BeforeEach {
        $configurationPath = Join-Path $TestDrive 'configuration.json'
        $answerPath = Join-Path $TestDrive (
            ([guid]::NewGuid().ToString('N')) + '.answers.json'
        )
        $sharedPath = Join-Path $TestDrive 'users.json'
        $sourcePath = Join-Path $TestDrive 'template.txt'
        ('[{"Name":"{{input:Account}}","Password":"{{password:Password}}",' +
            '"Description":"{{input:Account}}"}]') |
            Set-Content -LiteralPath $sharedPath
        'host={{ipv4address:Server}};prefix={{ipv4prefix:Prefix}}' |
            Set-Content -LiteralPath $sourcePath
        Write-ConfigurationHC @{
            SchemaVersion = 3
            Items         = @{
                UserAccounts     = 'users.json'
                CopyFilesFolders = @(
                    @{
                        From             = 'template.txt'
                        To               = 'C:\Example\template.txt'
                        FillPlaceholders = $true
                    }
                )
                Software         = 'missing-unselected.json'
            }
        } $configurationPath
    }
    It ('generates null answers from selected shared sections and ' +
        'template files without changing sources') {
        $files = @($configurationPath, $sharedPath, $sourcePath)
        $before = @(Get-Content -LiteralPath $files -Raw)
        $params = @{
            ConfigurationFile = $configurationPath
            AnswerFile        = $answerPath
            RootFolder        = $TestDrive
            Items             = @('UserAccounts', 'CopyFilesFolders')
        }
        $result = New-RestoreAnswerFileHC @params
        $result | Should -Be $answerPath
        $document = Get-Content -LiteralPath $answerPath -Raw |
            ConvertFrom-Json
        @($document.Answers.PSObject.Properties).Count | Should -Be 4
        foreach ($property in $document.Answers.PSObject.Properties) {
            $property.Value | Should -BeNullOrEmpty
        }
        (Read-RestoreAnswerFileHC $answerPath).Count | Should -Be 0
        @(Get-Content -LiteralPath $files -Raw) | Should -Be $before
        $tempFiles = @{
            LiteralPath = $TestDrive
            Filter      = '.answers-*.tmp'
            Force       = $true
        }
        @(Get-ChildItem @tempFiles).Count | Should -Be 0
    }
    It 'lists number placeholders of the configuration and of files' {
        'wait={{number:Seconds}}' | Set-Content -LiteralPath $sourcePath
        Write-ConfigurationHC @{
            SchemaVersion = 3
            Items         = @{
                Software         = @{
                    Install = @(
                        @{
                            ExecutablePath = 'C:\Windows\notepad.exe'
                            TimeoutMinutes = '{{number:Minutes}}'
                        }
                    )
                }
                CopyFilesFolders = @(
                    @{
                        From             = $sourcePath
                        To               = 'C:\Example\template.txt'
                        FillPlaceholders = $true
                    }
                )
            }
        } $configurationPath
        $script = Join-Path $PSScriptRoot '..\Scripts\New answer file.ps1'

        $null = & $script -ConfigurationFile $configurationPath -AnswerFile (
            $answerPath
        )

        $document = Get-Content -LiteralPath $answerPath -Raw |
            ConvertFrom-Json
        @($document.Answers.PSObject.Properties.Name | Sort-Object) |
            Should -Be @('{{number:Minutes}}', '{{number:Seconds}}')
    }
    It 'protects existing answer files unless Force is explicitly used' {
        'existing answers' | Set-Content -LiteralPath $answerPath
        $params = @{
            ConfigurationFile = $configurationPath
            AnswerFile        = $answerPath
            RootFolder        = $TestDrive
            Items             = 'UserAccounts'
        }
        { New-RestoreAnswerFileHC @params } |
            Should -Throw '*already exists*'
        (Get-Content -LiteralPath $answerPath -Raw).Trim() |
            Should -Be 'existing answers'
        $null = New-RestoreAnswerFileHC @params -Force
        $document = Get-Content -LiteralPath $answerPath -Raw |
            ConvertFrom-Json
        $document.Answers.PSObject.Properties.Name |
            Should -Contain '{{password:Password}}'
    }
    It 'never overwrites the configuration itself, even with Force' {
        $params = @{
            ConfigurationFile = $configurationPath
            AnswerFile        = $configurationPath
            RootFolder        = $TestDrive
            Items             = 'UserAccounts'
            Force             = $true
        }
        { New-RestoreAnswerFileHC @params } |
            Should -Throw '*must not replace the configuration*'
    }
    It 'never overwrites the configuration through a path that is not normalized' {
        $folder = Split-Path $configurationPath -Parent
        $params = @{
            ConfigurationFile = $configurationPath
            AnswerFile        = (
                Join-Path $folder "Sub\..\$(Split-Path $configurationPath -Leaf)"
            )
            RootFolder        = $TestDrive
            Items             = 'UserAccounts'
            Force             = $true
        }
        { New-RestoreAnswerFileHC @params } |
            Should -Throw '*must not replace the configuration*'
    }
    It ('fails on missing template files instead of producing an ' +
        'incomplete answer template') {
        Remove-Item -LiteralPath $sourcePath
        $params = @{
            ConfigurationFile = $configurationPath
            AnswerFile        = $answerPath
            RootFolder        = $TestDrive
            Items             = 'CopyFilesFolders'
        }
        { New-RestoreAnswerFileHC @params } |
            Should -Throw '*Cannot discover file placeholders*'
    }
    It 'provides a CLI generator that only writes the answer file' {
        $repository = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
        $params = @{
            ConfigurationFile = (
                "$repository\Configurations\Examples\Prompted Setup.json"
            )
            AnswerFile        = $answerPath
        }
        $null = & "$repository\Engine\Scripts\New answer file.ps1" @params
        $document = Get-Content -LiteralPath $answerPath -Raw |
            ConvertFrom-Json
        @($document.Answers.PSObject.Properties).Count | Should -Be 3
    }
    It ('ships partial examples in Answers whose keys exactly match the ' +
        'prompted configuration, without a password') {
        $repository = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
        $examplesFolder = Join-Path $repository 'Answers\Examples'
        $examples = @(
            Get-ChildItem -LiteralPath $examplesFolder -Recurse -File |
            Where-Object Name -eq 'Prompted Setup.json'
        )
        $configurationFile = Join-Path $repository (
            'Configurations\Examples\Prompted Setup.json'
        )
        $configuration = Read-ConfigurationHC $configurationFile $repository
        $fields = @(Get-RestoreInputFieldsHC -Data $configuration.Items)

        $examples.Count | Should -Be 3
        foreach ($example in $examples) {
            $document = Get-Content -LiteralPath $example.FullName -Raw |
                ConvertFrom-Json
            @($document.Answers.PSObject.Properties.Name | Sort-Object) |
                Should -Be @($fields.Placeholder | Sort-Object)
            $answers = Read-RestoreAnswerFileHC $example.FullName
            $answers.Count | Should -Be 2
            foreach ($field in @($fields | Where-Object Kind -eq 'password')) {
                $document.Answers.($field.Placeholder) | Should -BeNullOrEmpty
            }
        }
    }
    It ('ships an IPv4 and IPv6 answer example that fills in every ' +
        'placeholder of the dual-stack configuration, which is then valid') {
        $repository = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
        $configurationFile = Join-Path $repository (
            'Configurations\Examples\Dual Stack PC.json'
        )
        $answerFile = Join-Path $repository (
            'Answers\Examples\Dual Stack PC.json'
        )
        $configuration = Read-ConfigurationHC $configurationFile $repository
        $fields = @(Get-RestoreInputFieldsHC -Data $configuration.Items)
        $document = Get-Content -LiteralPath $answerFile -Raw |
            ConvertFrom-Json

        @($fields.Kind | Sort-Object -Unique) | Should -Be @(
            'ipv4address', 'ipv4prefix', 'ipv6address', 'ipv6prefix'
        )
        @($document.Answers.PSObject.Properties.Name | Sort-Object) |
            Should -Be @($fields.Placeholder | Sort-Object -Unique)

        $resolveParams = @{
            Items      = $configuration.Items
            Answers    = (Read-RestoreAnswerFileHC $answerFile)
            Unattended = $true
            ReadValues = { throw 'Unexpected prompt' }
        }
        $null = Resolve-RestoreInputHC @resolveParams

        $wired = $configuration.Items.NetworkCards[0].Change
        $wired.IPv4Settings.PrefixLength | Should -Be 24
        $wired.IPv6Settings.IPAddress | Should -Be '2001:db8:10::20'
        $wired.IPv6Settings.PrefixLength | Should -Be 64
        $wired.IPv6Settings.PrefixLength | Should -BeOfType ([int])
        @(Test-ConfigurationHC $configuration $repository) |
            Should -BeNullOrEmpty
    }
}
