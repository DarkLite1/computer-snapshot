#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

$childContract = @{
    ScriptPath = "$PSScriptRoot\..\Scripts\NTP time servers import export.ps1"
    Name       = 'NTP time servers'
}
. "$PSScriptRoot\Common\Child contract.ps1" @childContract

Describe 'NTP peer capture' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\" +
            'NTP time servers import export.ps1'
    }

    BeforeEach {
        Mock Get-ItemProperty {
            [pscustomobject]@{
                Type      = 'NTP'
                NtpServer = "  server1,0x9`tserver2,0x8   server3  "
            }
        }
        Mock w32tm { throw 'Manual peers must not query the current source' }
    }
    It ('exports every manual peer in order rather than only the first ' +
        'comma-delimited value') {
        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $result.Data.SyncTimeWithDomain | Should -BeFalse
        $result.Data.TimeServerNames |
            Should -Be @('server1', 'server2', 'server3')
        Should -Invoke Get-ItemProperty -Times 1 -Exactly -ParameterFilter {
            $LiteralPath -eq (
                'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters'
            ) -and
            $ErrorAction -eq 'Stop'
        }
        Should -Invoke w32tm -Times 0 -Exactly
    }
    It 'preserves the array shape for one peer' {
        Mock Get-ItemProperty {
            [pscustomobject]@{ Type = 'NTP'; NtpServer = 'server1,0x9' }
        }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $result.Data.TimeServerNames.GetType().IsArray | Should -BeTrue
        $result.Data.TimeServerNames | Should -Be @('server1')
    }
    It 'exports no time servers for domain synchronization' {
        Mock Get-ItemProperty {
            [pscustomobject]@{ Type = 'NT5DS'; NtpServer = 'time.windows.com' }
        }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0
        $result.Messages | Should -Be @('Exported NTP time servers')
        $result.Data.SyncTimeWithDomain | Should -BeTrue
        $result.Data.TimeServerNames.Count | Should -Be 0
        Should -Invoke w32tm -Times 0 -Exactly
    }
    It 'exports the configured servers for type <Type>' -ForEach @(
        @{ Type = 'AllSync' }
        @{ Type = 'NoSync' }
    ) {
        Mock Get-ItemProperty {
            [pscustomobject]@{ Type = $Type; NtpServer = 'server1,0x9' }
        }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0
        $result.Messages[1] | Should -BeLike "*type is '$Type'*"
        $result.Data.SyncTimeWithDomain | Should -BeFalse
        $result.Data.TimeServerNames | Should -Be @('server1')
        Should -Invoke w32tm -Times 0 -Exactly
    }
    It 'exports whether the computer is announced as a reliable time source' {
        Mock Get-ItemProperty {
            [pscustomobject]@{ AnnounceFlags = 5 }
        } -ParameterFilter { $LiteralPath -like '*\W32Time\Config' }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive
        $result.Data.Reliable | Should -BeTrue

        Mock Get-ItemProperty {
            [pscustomobject]@{ AnnounceFlags = 10 }
        } -ParameterFilter { $LiteralPath -like '*\W32Time\Config' }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive
        $result.Data.Reliable | Should -BeFalse
    }
    It 'fails export when time-service settings cannot be read' {
        Mock Get-ItemProperty { throw 'Registry unavailable' }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors | Should -Be @(
            'Failed to read the time service settings: Registry unavailable'
        )
        $result.Data | Should -BeNullOrEmpty
    }
}

Describe 'NTP command failures' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\" +
            'NTP time servers import export.ps1'
        function w32tm {
            param(
                [Parameter(ValueFromRemainingArguments)][string[]]$Arguments
            )
            throw 'An unmocked time-service command must never run in tests'
        }
    }
    BeforeEach {
        $savedExitCode = $global:LASTEXITCODE
        Mock w32tm { $global:LASTEXITCODE = 0 }
        Mock Restart-Service
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
        Mock Start-Service
        Mock Test-Connection { $true }
        Mock Get-ItemProperty { [pscustomobject]@{ Type = 'NT5DS' } }
        $domainData = [pscustomobject]@{ SyncTimeWithDomain = $true }
        $manualData = [pscustomobject]@{
            SyncTimeWithDomain = $false
            TimeServerNames    = @('server1', 'server2')
        }
    }
    AfterEach {
        $global:LASTEXITCODE = $savedExitCode
    }
    It 'stops a domain import when configuration fails' {
        Mock w32tm {
            $global:LASTEXITCODE = 5; 'Access denied'
        } -ParameterFilter { $Arguments -contains '/config' }

        $testParams = @{
            Action     = 'Import'
            Data       = $domainData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @testParams

        $result.Errors[0] |
            Should -BeLike 'Failed to configure the time service:*exit code 5*'
        Should -Invoke Restart-Service -Times 0 -Exactly
        Should -Invoke w32tm -Times 0 -Exactly -ParameterFilter {
            $Arguments -contains '/resync'
        }
    }
    It 'stops a manual import when configuration fails' {
        Mock w32tm {
            $global:LASTEXITCODE = 87; 'Invalid parameter'
        } -ParameterFilter { $Arguments -contains '/config' }

        $testParams = @{
            Action     = 'Import'
            Data       = $manualData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @testParams

        $result.Errors[0] | Should -BeLike '*exit code 87*Invalid parameter*'
        Should -Invoke Restart-Service -Times 0 -Exactly
    }
    It ('reports resynchronization failures rather than returning a ' +
        'success result') {
        Mock w32tm {
            $global:LASTEXITCODE = 1; 'No time data available'
        } -ParameterFilter { $Arguments -contains '/resync' }

        $testParams = @{
            Action     = 'Import'
            Data       = $domainData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @testParams

        $result.Errors[0] | Should -BeLike (
            'Failed to synchronize the time now (the settings were ' +
            'applied):*exit code 1*No time data available*'
        )
        $result.Messages |
            Should -Not -Contain 'Time synchronized with the domain'
    }
    It 'stops before resynchronization if restarting the service fails' {
        Mock Restart-Service { Write-Error 'Service restart failed' }

        $testParams = @{
            Action     = 'Import'
            Data       = $domainData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @testParams

        $result.Errors | Should -Be @(
            'Failed to restart the time service: Service restart failed'
        )
        Should -Invoke w32tm -Times 0 -Exactly -ParameterFilter {
            $Arguments -contains '/resync'
        }
    }
    It 'configures all manual peers in one argument and resynchronizes once' {
        $testParams = @{
            Action     = 'Import'
            Data       = $manualData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @testParams

        $result.Messages | Should -Contain (
            "Time synchronized with custom time servers 'server1 server2'"
        )
        Should -Invoke w32tm -Times 1 -Exactly -ParameterFilter {
            $Arguments -contains '/config' -and
            $Arguments -contains '/manualpeerlist:server1 server2' -and
            $Arguments -contains '/update' -and
            $Arguments -contains '/reliable:NO' -and
            $Arguments -notcontains '/reliable:YES'
        }
        Should -Invoke Restart-Service -Times 1 -Exactly -ParameterFilter {
            $ErrorAction -eq 'Stop'
        }
        Should -Invoke w32tm -Times 1 -Exactly -ParameterFilter {
            $Arguments -contains '/resync'
        }
        Should -Invoke w32tm -Times 2 -Exactly
    }
    It 'announces the computer as a reliable time source only when Reliable is true' {
        foreach ($data in @($domainData, $manualData)) {
            $data | Add-Member -NotePropertyName Reliable -NotePropertyValue $true
            $null = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        }

        Should -Invoke w32tm -Times 2 -Exactly -ParameterFilter {
            $Arguments -contains '/config' -and
            $Arguments -contains '/reliable:YES' -and
            $Arguments -notcontains '/reliable:NO'
        }
    }
    It 'starts a stopped time service before configuring it' {
        $order = [System.Collections.Generic.List[string]]::new()
        Mock Get-Service { [pscustomobject]@{ Status = 'Stopped' } }
        Mock Start-Service { $order.Add('start') }
        Mock w32tm {
            $global:LASTEXITCODE = 0
            $order.Add($Arguments[0])
        }

        $result = . $scriptPath -Action Import -Data $manualData -RootFolder $TestDrive

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        $order | Should -Be @('start', '/config', '/resync')
    }
    It 'does not require ICMP reachability to configure and synchronize NTP' {
        Mock Test-Connection { $false }

        $testParams = @{
            Action      = 'Import'
            Data        = $manualData
            RootFolder  = $TestDrive
            ErrorAction = 'Stop'
        }
        $result = . $scriptPath @testParams

        $result.Messages | Should -Contain (
            "Time synchronized with custom time servers 'server1 server2'"
        )
        Should -Invoke Test-Connection -Times 0 -Exactly
        Should -Invoke w32tm -Times 1 -Exactly -ParameterFilter {
            $Arguments -contains '/resync'
        }
    }
    It 'reports an invalid time server name without touching the time service' {
        foreach ($name in 'a b', 'pool"x', 'pool;x', 'pool,0x9,1', 'a%b') {
            $data = [pscustomobject]@{
                SyncTimeWithDomain = $false
                TimeServerNames    = @('server1', $name)
            }

            $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

            $result.Errors | Should -Be @(
                "Failed to configure the time service: '$name' is not a " +
                'valid time server name; use a host name or IP address, ' +
                "optionally followed by ',flags' such as ',0x9'"
            )
        }
        Should -Invoke w32tm -Times 0 -Exactly
        Should -Invoke Restart-Service -Times 0 -Exactly
        Should -Invoke Start-Service -Times 0 -Exactly
    }
    It 'accepts host names, IP addresses and flags' {
        $data = [pscustomobject]@{
            SyncTimeWithDomain = $false
            TimeServerNames    = @(
                'time.windows.com,0x9', '10.0.0.1', 'fd00::1', 'ntp_1,8'
            )
        }

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke w32tm -Times 1 -Exactly -ParameterFilter {
            $Arguments -contains (
                '/manualpeerlist:time.windows.com,0x9 10.0.0.1 fd00::1 ntp_1,8'
            )
        }
    }
    It 'reports missing time servers without touching the time service' {
        $data = [pscustomobject]@{
            SyncTimeWithDomain = $false
            TimeServerNames    = @('', ' ')
        }

        $testParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @testParams

        $result.Errors[0] |
            Should -BeLike '*no time server names are configured*'
        Should -Invoke w32tm -Times 0 -Exactly
        Should -Invoke Restart-Service -Times 0 -Exactly
    }
}