#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

$childContract = @{
    ScriptPath  = "$PSScriptRoot\..\Scripts\Services import export.ps1"
    Name        = 'Services'
    EmptyExport = $true
}
. "$PSScriptRoot\Common\Child contract.ps1" @childContract

Describe 'Services' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\Services import export.ps1"
        function Get-ServiceStartupTypeHC { param($Name) }
        function Set-ServiceStartupTypeHC { param($Name, $StartupType) }
        # The real cmdlets only accept service controllers, not fake services
        function Start-Service {
            param([Parameter(ValueFromPipeline)]$InputObject)
        }
        function Stop-Service {
            param([Parameter(ValueFromPipeline)]$InputObject, [switch]$Force)
        }
    }
    BeforeEach {
        Mock Get-Service {
            $services = @(
                [pscustomobject]@{
                    Name        = 'Spooler'
                    DisplayName = 'Print Spooler'
                    Status      = 'Running'
                }
                [pscustomobject]@{
                    Name        = 'wuauserv'
                    DisplayName = 'Windows Update'
                    Status      = 'Stopped'
                }
                [pscustomobject]@{
                    Name        = 'Odd [v2]'
                    DisplayName = 'Odd service'
                    Status      = 'Stopped'
                }
                [pscustomobject]@{
                    Name        = 'Odd v'
                    DisplayName = 'Other odd service'
                    Status      = 'Running'
                }
            )
            # -Name reads [ ] * ? as wildcards, like the real cmdlet
            if ($Name) { $services | Where-Object { $_.Name -like $Name } }
            else { $services }
        }
        Mock Get-ServiceStartupTypeHC { 'Automatic' }
        Mock Set-ServiceStartupTypeHC
        Mock Start-Service
        Mock Stop-Service
        $importParams = @{ Action = 'Import'; RootFolder = $TestDrive }
    }
    It 'sets the startup type first and then stops or starts the service' {
        $importParams.Data = @(
            [pscustomobject]@{
                Name        = 'Spooler'
                StartupType = 'Disabled'
                Status      = 'Stopped'
            }
            [pscustomobject]@{ Name = 'wuauserv'; Status = 'Running' }
        )

        $result = & $scriptPath @importParams

        $result.Errors | Should -BeNullOrEmpty
        Should -Invoke Set-ServiceStartupTypeHC -ParameterFilter {
            $Name -eq 'Spooler' -and $StartupType -eq 'Disabled'
        } -Times 1 -Exactly
        Should -Invoke Stop-Service -ParameterFilter {
            $InputObject.Name -eq 'Spooler' -and $Force
        } -Times 1 -Exactly
        Should -Invoke Start-Service -ParameterFilter {
            $InputObject.Name -eq 'wuauserv'
        } -Times 1 -Exactly
        $result.Messages | Should -Be @(
            ("Changed the startup type of service 'Spooler' (Print " +
                "Spooler) from 'Automatic' to 'Disabled'")
            "Stopped service 'Spooler' (Print Spooler)"
            "Started service 'wuauserv' (Windows Update)"
        )
    }
    It 'changes nothing when the service is already correct' {
        $importParams.Data = @(
            [pscustomobject]@{
                Name        = 'Spooler'
                StartupType = 'Automatic'
                Status      = 'Running'
            }
        )

        $result = & $scriptPath @importParams

        Should -Invoke Set-ServiceStartupTypeHC -Times 0 -Exactly
        Should -Invoke Start-Service -Times 0 -Exactly
        $result.Messages | Should -Be @(
            "Service 'Spooler' (Print Spooler) is already correct"
        )
    }
    It 'reports a missing service and still configures the next one' {
        $importParams.Data = @(
            [pscustomobject]@{ Name = 'Missing'; StartupType = 'Manual' }
            [pscustomobject]@{ Name = 'Spooler'; StartupType = 'Manual' }
        )

        $result = & $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure service 'Missing': no service with this name"
        )
        Should -Invoke Set-ServiceStartupTypeHC -ParameterFilter {
            $Name -eq 'Spooler'
        } -Times 1 -Exactly
    }
    It 'matches a name with [ ] exactly and skips an empty list item' {
        $importParams.Data = @(
            $null
            [pscustomobject]@{ Name = 'Odd [v2]'; Status = 'Running' }
        )

        $result = & $scriptPath @importParams

        $result.Errors | Should -BeNullOrEmpty
        $result.Messages | Should -Be @("Started service 'Odd [v2]' (Odd service)")
        Should -Invoke Start-Service -ParameterFilter {
            $InputObject.Name -eq 'Odd [v2]'
        } -Times 1 -Exactly
    }
    It 'finds a driver service that only a lookup by name returns' {
        # PowerShell 7 leaves driver services out of the list of all services
        Mock Get-Service {
            [pscustomobject]@{
                Name        = 'CSC'
                DisplayName = 'Offline Files Driver'
                Status      = 'Running'
            }
        } -ParameterFilter { $Name -eq 'CSC' }
        Mock Get-Service {} -ParameterFilter { -not $Name }
        $importParams.Data = @(
            [pscustomobject]@{ Name = 'CSC'; StartupType = 'Disabled' }
        )

        $result = & $scriptPath @importParams

        $result.Errors | Should -BeNullOrEmpty
        Should -Invoke Set-ServiceStartupTypeHC -ParameterFilter {
            $Name -eq 'CSC' -and $StartupType -eq 'Disabled'
        } -Times 1 -Exactly
    }
    It 'refuses a service listed twice or Disabled and Running' {
        Import-Module (
            "$PSScriptRoot\..\Common\Configuration.psm1"
        ) -Force
        $configuration = @{
            SchemaVersion = 3
            Items         = @{
                Services = @(
                    @{ Name = 'Spooler'; StartupType = 'Manual' }
                    @{ Name = 'spooler'; Status = 'Stopped' }
                    @{
                        Name        = 'wuauserv'
                        StartupType = 'Disabled'
                        Status      = 'Running'
                    }
                )
            }
        }

        $problems = @(Test-ConfigurationHC $configuration $TestDrive) -join ';'

        $problems | Should -Match (
            "\[1\]\.Name: 'spooler' is already configured in \[0\]"
        )
        $problems | Should -Match (
            '\[2\]\.Status: a Disabled service cannot be Running'
        )

        $configuration.Items.Services = @(@{ Name = 'Win*' })
        $problems = @(Test-ConfigurationHC $configuration $TestDrive) -join ';'
        $problems | Should -Match '\[0\]\.Name: expected the exact service name'
    }
}
