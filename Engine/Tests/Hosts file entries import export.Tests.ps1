#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

$childContract = @{
    ScriptPath  = "$PSScriptRoot\..\Scripts\" +
        'Hosts file entries import export.ps1'
    Name        = 'Hosts file entries'
    EmptyExport = $true
}
. "$PSScriptRoot\Common\Child contract.ps1" @childContract

Describe 'Hosts file entries' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\" +
            'Hosts file entries import export.ps1'
        function Get-HostsFilePathHC {}
    }
    BeforeEach {
        $testHostsFile = Join-Path $TestDrive 'hosts'
        @(
            '# Copyright (c) Microsoft Corp.'
            '#'
            '# 127.0.0.1       localhost'
            ''
            '10.0.0.5    oldserver   belsdaise0001   # moved later'
            '10.0.0.9 keep.contoso.com'
        ) | Set-Content -LiteralPath $testHostsFile -Encoding Ascii
        Remove-Item -LiteralPath "$testHostsFile.bak" -ErrorAction Ignore

        Mock Get-HostsFilePathHC { $testHostsFile }
        Mock Clear-DnsClientCache
    }
    It ('adds names, moves a name that points elsewhere and keeps every ' +
        'other line as it was') {
        $data = @(
            [pscustomobject]@{
                IPAddress = '10.20.60.47'
                Hostnames = @('belsdaise0001', 'belsdaise0001.contoso.com')
            }
            [pscustomobject]@{
                IPAddress = 'fd00::47'
                Hostnames = @('belsdaise0001-v6')
            }
        )

        $testParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $result = & $scriptPath @testParams

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        $result.Messages | Should -Be @(
            ("Host name 'belsdaise0001' pointed to 10.0.0.5; it now points " +
                'to 10.20.60.47')
            "Added host name 'belsdaise0001.contoso.com' for 10.20.60.47"
            "Added host name 'belsdaise0001-v6' for fd00::47"
        )
        @(Get-Content -LiteralPath $testHostsFile) | Should -Be @(
            '# Copyright (c) Microsoft Corp.'
            '#'
            '# 127.0.0.1       localhost'
            ''
            "10.0.0.5`toldserver # moved later"
            '10.0.0.9 keep.contoso.com'
            "10.20.60.47`tbelsdaise0001 belsdaise0001.contoso.com"
            "fd00::47`tbelsdaise0001-v6"
        )
        "$testHostsFile.bak" | Should -Exist
        Should -Invoke Clear-DnsClientCache -Times 1 -Exactly
    }
    It ('does not write the file when every name already points to its ' +
        'address') {
        $before = [IO.File]::ReadAllBytes($testHostsFile)
        $data = @(
            [pscustomobject]@{
                IPAddress = '10.0.0.9'
                Hostnames = @('KEEP.contoso.com')
            }
        )

        $testParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $result = & $scriptPath @testParams

        $result.Messages | Should -Be @(
            "Host name 'KEEP.contoso.com' already points to 10.0.0.9"
        )
        [IO.File]::ReadAllBytes($testHostsFile) | Should -Be $before
        "$testHostsFile.bak" | Should -Not -Exist
        Should -Invoke Clear-DnsClientCache -Times 0 -Exactly
    }
    It ('removes names, drops a line without names and reports a name ' +
        'that is not there') {
        $data = @(
            [pscustomobject]@{
                Action    = 'Remove'
                Hostnames = @('keep.contoso.com', 'missing')
            }
        )

        $testParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $result = & $scriptPath @testParams

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        $result.Messages | Should -Be @(
            ("Removed host name 'keep.contoso.com' (pointed to 10.0.0.9) " +
                'from the hosts file')
            "Host name 'missing' is not in the hosts file, nothing to remove"
        )
        Get-Content -LiteralPath $testHostsFile |
            Should -Not -Contain '10.0.0.9 keep.contoso.com'
        @(Get-Content -LiteralPath $testHostsFile).Count | Should -Be 5
    }
    It 'reports an invalid entry and still applies the others' {
        $data = @(
            [pscustomobject]@{
                IPAddress = '10.0.0.300'; Hostnames = @('bad')
            }
            [pscustomobject]@{
                IPAddress = '10.20.60.47'; Hostnames = @('good')
            }
        )

        $testParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $result = & $scriptPath @testParams

        $result.Errors | Should -Be @(
            ("Failed to apply hosts file entry '10.0.0.300': '10.0.0.300' " +
                'is not an IPv4 or IPv6 address')
        )
        Get-Content -LiteralPath $testHostsFile |
            Should -Contain "10.20.60.47`tgood"
    }
    It 'keeps the previous content as hosts.bak after a change' {
        $before = [IO.File]::ReadAllBytes($testHostsFile)
        $data = @(
            [pscustomobject]@{
                IPAddress = '10.20.60.47'
                Hostnames = @('new')
            }
        )

        $testParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $result = & $scriptPath @testParams

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        [IO.File]::ReadAllBytes("$testHostsFile.bak") | Should -Be $before
    }
    It ('keeps the hosts file and leaves no temporary file when the ' +
        'write fails') {
        $before = [IO.File]::ReadAllBytes($testHostsFile)
        $data = @(
            [pscustomobject]@{
                IPAddress = '10.20.60.47'
                Hostnames = @('new')
            }
        )
        $testParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }

        # Others may read the file, but it cannot be replaced
        $stream = [IO.File]::Open($testHostsFile, 'Open', 'Read', 'Read')
        try {
            $result = & $scriptPath @testParams
        }
        finally {
            $stream.Dispose()
        }

        $result.Errors.Count | Should -Be 1
        $result.Errors[0] |
            Should -BeLike "Failed to write the hosts file '$testHostsFile':*"
        [IO.File]::ReadAllBytes($testHostsFile) | Should -Be $before
        "$testHostsFile.computer-snapshot.tmp" | Should -Not -Exist
        Should -Invoke Clear-DnsClientCache -Times 0 -Exactly
    }
    It 'keeps the encoding of the hosts file, also in the Windows code page' {
        $codePage = [Text.Encoding]::GetEncoding(
            [Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage
        )
        [IO.File]::WriteAllLines(
            $testHostsFile,
            [string[]]@("# caf$([char]0xE9)", '10.0.0.9 keep.contoso.com'),
            $codePage
        )
        $data = @(
            [pscustomobject]@{ IPAddress = '10.20.60.47'; Hostnames = @('new1') }
        )

        $result = & $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        [IO.File]::ReadAllBytes($testHostsFile) | Should -Be (
            $codePage.GetBytes(
                "# caf$([char]0xE9)`r`n10.0.0.9 keep.contoso.com`r`n" +
                "10.20.60.47`tnew1`r`n"
            )
        )
    }
    It 'changes a read-only hosts file and leaves it read-only' {
        Set-ItemProperty -LiteralPath $testHostsFile -Name IsReadOnly -Value $true
        $data = @(
            [pscustomobject]@{ IPAddress = '10.20.60.47'; Hostnames = @('new1') }
        )

        try {
            $result = & $scriptPath -Action Import -Data $data -RootFolder $TestDrive

            $result.Errors.Count |
                Should -Be 0 -Because ($result.Errors -join '; ')
            @(Get-Content -LiteralPath $testHostsFile) |
                Should -Contain "10.20.60.47`tnew1"
            (Get-Item -LiteralPath $testHostsFile).IsReadOnly | Should -BeTrue
        }
        finally {
            Set-ItemProperty -LiteralPath $testHostsFile -Name IsReadOnly -Value $false
        }
    }
    It 'reports a DNS cache that cannot be cleared as a message, not as a failed write' {
        Mock Clear-DnsClientCache { throw 'The DNS client is not running' }
        $data = @(
            [pscustomobject]@{ IPAddress = '10.20.60.47'; Hostnames = @('new1') }
        )

        $result = & $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        $result.Messages | Should -Contain (
            'The hosts file was written, but the DNS client cache could ' +
            'not be cleared: The DNS client is not running'
        )
        @(Get-Content -LiteralPath $testHostsFile) |
            Should -Contain "10.20.60.47`tnew1"
    }
    It ('exports only what an import accepts: a name once, valid addresses ' +
        'and valid host names') {
        Add-Content -LiteralPath $testHostsFile -Value @(
            '127.0.0.1 localhost'
            '::1 localhost'
            'fe80::1%12 scoped'
            'notanaddress badline'
            '10.0.0.7 good bad_name!'
        )

        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0
        @($result.Data.IPAddress) |
            Should -Be @('10.0.0.5', '10.0.0.9', '127.0.0.1', '10.0.0.7')
        ($result.Data | Where-Object IPAddress -eq '127.0.0.1').Hostnames |
            Should -Be @('localhost')
        ($result.Data | Where-Object IPAddress -eq '10.0.0.7').Hostnames |
            Should -Be @('good')
        $result.Messages | Should -Contain (
            "Host name 'localhost' also points to ::1; only 127.0.0.1 was " +
            'exported'
        )
        @($result.Messages -like '*notanaddress*').Count | Should -Be 1
        @($result.Messages -like '*fe80::1%12*').Count | Should -Be 1
        @($result.Messages -like "*'bad_name!'*").Count | Should -Be 1

        # What was exported passes the validation of the section
        Import-Module "$PSScriptRoot\..\Common\Configuration.psm1" -Force
        $document = @{
            SchemaVersion = 3
            Items         = @{ HostsFileEntries = @($result.Data) }
        }
        @(Test-ConfigurationHC $document $TestDrive) |
            Should -BeNullOrEmpty
    }
    It ('writes a name once when it is listed twice, and sees an IPv6 ' +
        'address written another way as the same address') {
        Add-Content -LiteralPath $testHostsFile -Value '0:0:0:0:0:0:0:1 v6name'
        $data = @(
            [pscustomobject]@{
                IPAddress = '::1'
                Hostnames = @('v6name', 'V6NAME', 'newname', 'NewName')
            }
        )

        $result = & $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        $result.Messages | Should -Be @(
            "Host name 'v6name' already points to ::1"
            "Added host name 'newname' for ::1"
        )
        @(Get-Content -LiteralPath $testHostsFile) | Select-Object -Skip 6 |
            Should -Be @('0:0:0:0:0:0:0:1 v6name', "::1`tnewname")
    }
    It 'rewrites a short IPv4 address instead of seeing it as the canonical one' {
        Add-Content -LiteralPath $testHostsFile -Value '10.1 web'
        $data = @(
            [pscustomobject]@{ IPAddress = '10.0.0.1'; Hostnames = @('web') }
        )

        $result = & $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        $result.Messages | Should -Not -Contain (
            "Host name 'web' already points to 10.0.0.1"
        )
        @(Get-Content -LiteralPath $testHostsFile) | Select-Object -Skip 6 |
            Should -Be @("10.0.0.1`tweb")
    }
    It 'exports every active line, one entry per address' {
        Add-Content -LiteralPath $testHostsFile -Value '10.0.0.5 another'

        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0
        $result.Data.Count | Should -Be 2
        $result.Data[0].IPAddress | Should -Be '10.0.0.5'
        $result.Data[0].Hostnames |
            Should -Be @('oldserver', 'belsdaise0001', 'another')
        $result.Data[1].Hostnames | Should -Be @('keep.contoso.com')
    }
    It 'exports one entry for an IPv6 address written in two ways' {
        Add-Content -LiteralPath $testHostsFile -Value @(
            '::1 one'
            '0:0:0:0:0:0:0:1 two one'
        )

        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $ipv6 = @($result.Data | Where-Object IPAddress -like '*:*')
        $ipv6.Count | Should -Be 1
        $ipv6[0].Hostnames | Should -Be @('one', 'two')
        @($result.Messages -like '*also points to*').Count | Should -Be 0
    }
}