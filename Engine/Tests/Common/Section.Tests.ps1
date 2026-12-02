#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

BeforeAll {
    . "$PSScriptRoot\..\..\Common\Section.ps1"
}

Describe 'Software installers to skip' {
    It 'shows an install entry by its installer file and arguments' {
        $entry = @{
            ExecutablePath = 'Software\Setup tool.exe'
            Arguments      = '/S'
        }
        Get-SoftwareInstallLabelHC -Entry $entry |
            Should -Be 'Setup tool.exe /S'
        Get-SoftwareInstallLabelHC -Entry @{} |
            Should -Be '(no ExecutablePath)'
        Get-SoftwareInstallLabelHC -Entry $null | Should -Be '(empty entry)'
    }
    It ('takes the install entries out at their position and returns ' +
        'their labels, for an object or a dictionary') {
        foreach ($software in @(
                [ordered]@{
                    Install = @(
                        @{ ExecutablePath = 'a.exe' }
                        @{ ExecutablePath = 'b.exe' }
                        @{ ExecutablePath = 'c.exe' }
                    )
                }
                [pscustomobject]@{
                    Install = @(
                        [pscustomobject]@{ ExecutablePath = 'a.exe' }
                        [pscustomobject]@{ ExecutablePath = 'b.exe' }
                        [pscustomobject]@{ ExecutablePath = 'c.exe' }
                    )
                }
            )) {
            $items = [ordered]@{ Software = $software }

            Skip-SoftwareInstallHC -Items $items -Skip 0, 2 |
                Should -Be @('a.exe', 'c.exe')
            @($items.Software.Install.ExecutablePath) | Should -Be @('b.exe')
        }
    }
    It 'refuses a position that is not an install entry' {
        $items = [ordered]@{
            Software = @{ Install = @(@{ ExecutablePath = 'a.exe' }) }
        }
        { Skip-SoftwareInstallHC -Items $items -Skip 1 } |
            Should -Throw '*no Software.Install entry 1*'
        { Skip-SoftwareInstallHC -Items ([ordered]@{}) -Skip 0 } |
            Should -Throw '*no Software.Install entry 0*'
        $items = [ordered]@{ Software = @{} }
        { Skip-SoftwareInstallHC -Items $items -Skip 0 } |
            Should -Throw '*no Software.Install entry 0*'
    }
}

Describe 'Get-EmptySectionValueHC' {
    BeforeAll {
        $configurationModule = "$PSScriptRoot\..\..\Common\" +
            'Configuration.psm1'
        Import-Module $configurationModule -Force
    }
    It ('gives every section an empty value that the schema accepts and ' +
        'that a restore skips') {
        foreach ($name in @((Get-SnapshotScriptsHC).Keys)) {
            $empty = Get-EmptySectionValueHC -Name $name

            Test-EmptySectionHC $empty | Should -BeTrue -Because $name
            $configuration = @{
                SchemaVersion = 3
                Items         = [ordered]@{ $name = $empty }
            }
            @(Test-ConfigurationHC $configuration $TestDrive) |
                Should -BeNullOrEmpty -Because $name
        }
    }
}

Describe 'New-SectionResultHC' {
    It 'returns string arrays for lists, one message and nothing' {
        $messages = New-Object 'System.Collections.Generic.List[string]'
        $messages.Add('one')
        $messages.Add('two')

        $result = New-SectionResultHC -Messages $messages
        $single = New-SectionResultHC -Messages 'only'
        $empty = New-SectionResultHC -Messages $null -Errors $null

        $result.Messages | Should -Be @('one', 'two')
        $result.Messages.GetType() | Should -Be ([string[]])
        $result.Errors.GetType() | Should -Be ([string[]])
        $result.Errors.Count | Should -Be 0
        $single.Messages.GetType() | Should -Be ([string[]])
        $single.Messages | Should -Be @('only')
        $empty.Messages.GetType() | Should -Be ([string[]])
        $empty.Errors.GetType() | Should -Be ([string[]])
        $empty.Data | Should -BeNullOrEmpty
    }
    It 'keeps the shape of the data' {
        $data = @([ordered]@{ Name = 'only' })

        $result = New-SectionResultHC -Data $data

        $result.Data.GetType().IsArray | Should -BeTrue
        $result.Data.Count | Should -Be 1
    }
}

Describe 'Test-ElevatedHC' {
    It 'tells whether the current process runs as administrator' {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $expected = ([Security.Principal.WindowsPrincipal]$identity).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator
        )
        $identity.Dispose()

        $result = Test-ElevatedHC

        $result | Should -BeOfType [bool]
        $result | Should -Be $expected
    }
}

Describe 'Account names' {
    Context 'Convert-AccountNameHC' {
        BeforeEach {
            $knownAccounts = @(
                'CONTOSO\Domain Admins'
                "$env:COMPUTERNAME\bob"
            )
            Mock Test-AccountExistsHC { $knownAccounts -contains $Name }
        }
        It 'keeps a domain account that this computer can resolve' {
            Convert-AccountNameHC -Name 'CONTOSO\Domain Admins' |
                Should -Be 'CONTOSO\Domain Admins'
        }
        It 'maps a local account of the exported computer to this computer' {
            Convert-AccountNameHC -Name 'PC1\bob' |
                Should -Be "$env:COMPUTERNAME\bob"
        }
        It 'keeps a name that cannot be resolved in any form' {
            Convert-AccountNameHC -Name 'PC1\ghost' | Should -Be 'PC1\ghost'
            Convert-AccountNameHC -Name 'CONTOSO\ghost' |
                Should -Be 'CONTOSO\ghost'
        }
        It ('keeps names without a prefix, service accounts and ' +
            'this computer''s accounts') {
            foreach ($name in @(
                    'kiosk'
                    'NT SERVICE\TrustedInstaller'
                    "$env:COMPUTERNAME\alice"
                )) {
                Convert-AccountNameHC -Name $name | Should -Be $name
            }
            Should -Invoke Test-AccountExistsHC -Times 0 -Exactly
        }
    }
    Context 'Built-in accounts by English name' {
        It ('exports a built-in account by English name, a local or domain ' +
            'or service account by name, and an unknown built-in by SID') {
            $params = @{
                Name = 'Iedereen'
                Sid  = 'S-1-1-0'
            }
            ConvertTo-PortableAccountNameHC @params | Should -Be 'Everyone'

            $params = @{
                Name = 'BUILTIN\Administratoren'
                Sid  = 'S-1-5-32-544'
            }
            ConvertTo-PortableAccountNameHC @params |
                Should -Be 'BUILTIN\Administrators'

            $params = @{
                Name = 'PC1\bob'
                Sid  = 'S-1-5-21-1-2-3-1001'
            }
            ConvertTo-PortableAccountNameHC @params | Should -Be 'PC1\bob'

            $params = @{
                Name = 'NT SERVICE\TrustedInstaller'
                Sid  = 'S-1-5-80-956008885-3418522649-1831038044-' +
                    '1853292631-2271478464'
            }
            ConvertTo-PortableAccountNameHC @params |
                Should -Be 'NT SERVICE\TrustedInstaller'

            $params = @{
                Name = 'APPLICATION PACKAGE AUTHORITY\Some capability'
                Sid  = 'S-1-15-3-1024-1'
            }
            ConvertTo-PortableAccountNameHC @params |
                Should -Be 'S-1-15-3-1024-1'

            ConvertTo-PortableAccountNameHC -Name 'NoSuchAccount8f3a' |
                Should -Be 'NoSuchAccount8f3a'
        }
        It 'keeps the name of application pool, Entra ID and logon accounts' {
            $accounts = @{
                'IIS APPPOOL\Site'         = 'S-1-5-82-1-2-3-4-5'
                'NT VIRTUAL MACHINE\VM'    = 'S-1-5-83-1-2-3'
                'Window Manager\DWM-1'     = 'S-1-5-90-0-1'
                'Font Driver Host\UMFD-0'  = 'S-1-5-96-0-0'
                'AzureAD\BobSmith'         = 'S-1-12-1-1-2-3-4'
                'NT AUTHORITY\LogonSessio' = 'S-1-5-5-0-123456'
            }
            foreach ($name in $accounts.Keys) {
                $params = @{
                    Name = $name
                    Sid  = $accounts[$name]
                }
                ConvertTo-PortableAccountNameHC @params | Should -Be $name
            }
        }
        It ('finds the SID of an English name, with or without prefix, ' +
            'and of a SID') {
            Get-WellKnownAccountSidHC -Name 'BUILTIN\Administrators' |
                Should -Be 'S-1-5-32-544'
            Get-WellKnownAccountSidHC -Name 'administrators' |
                Should -Be 'S-1-5-32-544'
            Get-WellKnownAccountSidHC -Name 'NT AUTHORITY\SYSTEM' |
                Should -Be 'S-1-5-18'
            Get-WellKnownAccountSidHC -Name 'Everyone' | Should -Be 'S-1-1-0'
            Get-WellKnownAccountSidHC -Name 's-1-5-32-545' |
                Should -Be 'S-1-5-32-545'
            Get-WellKnownAccountSidHC -Name 'kiosk' | Should -BeNullOrEmpty
            Get-WellKnownAccountSidHC -Name 'CONTOSO\Administrators' |
                Should -BeNullOrEmpty
        }
        It ('has a unique, valid SID and English name for every built-in ' +
            'account') {
            $accounts = Get-WellKnownAccountHC
            foreach ($sid in $accounts.Keys) {
                $sid | Should -Match '^S-1-\d+(-\d+)+$'
                Get-WellKnownAccountSidHC -Name $accounts[$sid] |
                    Should -Be $sid -Because $accounts[$sid]
            }
        }
        It ('turns an English name or SID into the account name of this ' +
            'Windows language') {
            $sid = [System.Security.Principal.SecurityIdentifier]'S-1-1-0'
            $everyone = $sid.Translate(
                [System.Security.Principal.NTAccount]
            ).Value
            Convert-AccountNameHC -Name 'S-1-1-0' | Should -Be $everyone
            Convert-AccountNameHC -Name 'Everyone' | Should -Be $everyone
            ConvertTo-PortableAccountNameHC -Name $everyone |
                Should -Be 'Everyone'

            $sid = [System.Security.Principal.SecurityIdentifier](
                'S-1-5-32-544'
            )
            $administrators = $sid.Translate(
                [System.Security.Principal.NTAccount]
            ).Value
            Convert-AccountNameHC -Name 'BUILTIN\Administrators' |
                Should -Be $administrators
            Convert-AccountNameHC -Name 'Administrators' |
                Should -Be $administrators
        }
        It 'keeps a SID that this computer does not know' {
            Convert-AccountNameHC -Name 'S-1-5-21-1-2-3-99999' |
                Should -Be 'S-1-5-21-1-2-3-99999'
        }
    }
    Context 'Test-AccountExistsHC' {
        It 'resolves real accounts and rejects unknown ones' {
            # Well-known names differ per Windows language, so use the SID
            $sid = [System.Security.Principal.SecurityIdentifier]'S-1-1-0'
            $everyone = $sid.Translate(
                [System.Security.Principal.NTAccount]
            ).Value
            Test-AccountExistsHC -Name $everyone | Should -BeTrue
            Test-AccountExistsHC -Name 'NoSuchAccount8f3a' | Should -BeFalse
        }
    }
}

Describe 'Get-ExportTaskFolderHC' {
    It 'removes duplicate folders regardless of case, keeping the first' {
        $options = @{ TaskPath = @('\HC\', '\hc\', 'HC', 'Vendor') }

        Get-ExportTaskFolderHC -Options $options |
            Should -BeExactly @('\HC\', '\Vendor\')
    }
}

Describe 'Resolve-RootPathHC' {
    It 'normalises a rooted path and resolves a relative one in the root' {
        $drive = [IO.Path]::GetPathRoot($TestDrive)

        Resolve-RootPathHC -Path "${drive}a\..\b" -RootFolder $TestDrive |
            Should -Be "${drive}b"
        Resolve-RootPathHC -Path '\foo\..\bar' -RootFolder $TestDrive |
            Should -Be "${drive}bar"
        Resolve-RootPathHC -Path 'a\..\b' -RootFolder $TestDrive |
            Should -Be (Join-Path $TestDrive 'b')
    }
    It 'resolves a path without a drive against the drive of the root folder' {
        $root = '\\server\share\Root'

        Resolve-RootPathHC -Path '\foo\..\bar' -RootFolder $root |
            Should -Be '\\server\share\bar'
        Resolve-RootPathHC -Path '/Configurations/PC1.json' -RootFolder $root |
            Should -Be '\\server\share\Configurations\PC1.json'
    }
    It 'keeps a path with a drive or a UNC share as it is' {
        Resolve-RootPathHC -Path 'D:\a\..\b' -RootFolder '\\server\share\Root' |
            Should -Be 'D:\b'
        Resolve-RootPathHC -Path '\\other\share\a' -RootFolder 'C:\Root' |
            Should -Be '\\other\share\a'
    }
}

Describe 'Expand-PathVariableHC' {
    BeforeEach {
        $env:CS_TEST_PERCENT = 'a%b%c'
    }
    AfterEach {
        Remove-Item Env:\CS_TEST_PERCENT -ErrorAction SilentlyContinue
    }
    It 'keeps a percent pattern that comes from a variable value' {
        Expand-PathVariableHC -Path '%CS_TEST_PERCENT%\x' |
            Should -Be 'a%b%c\x'
    }
    It 'throws for a variable in the path that does not exist' {
        { Expand-PathVariableHC -Path '%CS_TEST_NO_SUCH_VAR%\x' } |
            Should -Throw "*unknown environment variable*"
    }
}

Describe 'Test-EmptySectionHC' {
    It 'treats an empty list like an empty array' {
        $list = New-Object 'System.Collections.Generic.List[object]'

        Test-EmptySectionHC $list | Should -BeTrue
        Test-EmptySectionHC @() | Should -BeTrue
        $list.Add('x')
        Test-EmptySectionHC $list | Should -BeFalse
    }
}

Describe 'Test-HostsIPAddressHC' {
    It 'accepts plain addresses and rejects a bracketed IPv6 address' {
        Test-HostsIPAddressHC '10.0.0.1' | Should -BeTrue
        Test-HostsIPAddressHC '::1' | Should -BeTrue
        Test-HostsIPAddressHC '[::1]' | Should -BeFalse
    }
}