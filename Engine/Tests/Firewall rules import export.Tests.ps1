#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

$childContract = @{
    ScriptPath = "$PSScriptRoot\..\Scripts\Firewall rules import export.ps1"
    Name       = 'Firewall rules'
}
. "$PSScriptRoot\Common\Child contract.ps1" @childContract

Describe 'Firewall rules import errors' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\" +
            'Firewall rules import export.ps1'
        # Pipeline-friendly stand-ins, like in the shared child contract tests
        function Remove-NetFirewallRule {
            param([Parameter(ValueFromPipeline)]$InputObject)
        }
        function Rename-NetFirewallRule {
            param([Parameter(ValueFromPipeline)]$InputObject, $NewName)
        }
        # The real filter cmdlets only accept a CIM rule, not a test object
        foreach ($type in 'Address', 'Port', 'Application', 'Service',
            'Interface', 'InterfaceType', 'Security') {
            $stub = 'param($AssociatedNetFirewallRule, [switch]$All, ' +
                '$PolicyStore)'
            Set-Item -Path "function:Get-NetFirewall${type}Filter" -Value (
                [scriptblock]::Create($stub)
            )
        }
    }
    BeforeEach {
        Mock Get-NetFirewallRule {
            [pscustomobject]@{ Name = $Name }
        } -ParameterFilter { $Name -like 'Existing*' }
        Mock Get-NetFirewallRule { } -ParameterFilter {
            $Name -notlike 'Existing*'
        }
        Mock New-NetFirewallRule
        Mock New-NetFirewallRule {
            throw 'The parameter is incorrect'
        } -ParameterFilter { $Protocol -eq 'BOGUS' }
        Mock Rename-NetFirewallRule
        Mock Remove-NetFirewallRule
        # Reading a rule back finds no filters: such a rule is replaced
        foreach ($type in 'Address', 'Port', 'Application', 'Service',
            'Interface', 'InterfaceType', 'Security') {
            Mock "Get-NetFirewall${type}Filter" { }
        }
        Mock Write-Progress
    }
    It 'creates the bundled example rule, which leaves most settings empty' {
        $data = @(
            @(
                Get-Content -Raw -LiteralPath (
                    "$PSScriptRoot\..\..\Shared\Examples\FirewallRules.json"
                ) | ConvertFrom-Json
            )[0]
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages |
            Should -Be @("Created firewall rule 'Example' (Example)")
        Should -Invoke New-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            -not $PesterBoundParameters.ContainsKey('EdgeTraversalPolicy') -and
            -not $PesterBoundParameters.ContainsKey('InterfaceType')
        }
    }
    It 'creates every bundled example rule without errors' {
        $data = @(
            Get-Content -Raw -LiteralPath (
                "$PSScriptRoot\..\..\Shared\Examples\FirewallRules.json"
            ) | ConvertFrom-Json
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages.Count | Should -Be $data.Count
        Should -Invoke New-NetFirewallRule -Times $data.Count -Exactly
    }
    It 'creates a rule enabled unless the configuration disables it' {
        $data = @(
            [pscustomobject]@{
                Name = 'Missing'; DisplayName = 'Missing'; Direction = 'Inbound'
            }
            [pscustomobject]@{
                Name = 'Off'; DisplayName = 'Off'; Direction = 'Inbound'
                Enabled = $false
            }
            [pscustomobject]@{
                Name = 'On'; DisplayName = 'On'; Direction = 'Inbound'
                Enabled = $true
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        Should -Invoke New-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Missing' -and
            -not $PesterBoundParameters.ContainsKey('Enabled')
        }
        Should -Invoke New-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Off' -and $Enabled -eq 'false'
        }
        Should -Invoke New-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'On' -and $Enabled -eq 'true'
        }
    }
    It 'replaces an existing rule only after the new rule was created' {
        $data = @(
            [pscustomobject]@{
                Name        = 'Existing'
                DisplayName = 'Existing'
                Direction   = 'Inbound'
                Action      = 'Allow'
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Messages |
            Should -Be @("Replaced firewall rule 'Existing' (Existing)")
        $invokeParams = @{
            CommandName = 'Rename-NetFirewallRule'
            Times       = 1
            Exactly     = $true
        }
        Should -Invoke @invokeParams -ParameterFilter {
            $NewName -like 'Existing.backup-*'
        }
        # The backup, and the rule made only to compare with the old one
        Should -Invoke Remove-NetFirewallRule -Times 2 -Exactly
    }
    It 'leaves a rule alone that reads back the same as the existing rule' {
        $fake = @{ Differ = $false }
        Mock Get-NetFirewallRule {
            [pscustomobject]@{
                Name = $Name; InstanceID = "id-$Name"; DisplayName = 'Web'
                Direction = 'Inbound'; Action = 'Allow'; Enabled = 'True'
                Profile = 'Any'
            }
        } -ParameterFilter { $Name -like 'Web*' }
        foreach ($type in 'Address', 'Port', 'Application', 'Service',
            'Interface', 'InterfaceType', 'Security') {
            Mock "Get-NetFirewall${type}Filter" {
                # Asked for one rule, a filter is returned for that rule only
                $ids = if ($AssociatedNetFirewallRule) {
                    @($AssociatedNetFirewallRule.InstanceID)
                }
                else {
                    'id-Web', 'id-Web.compare'
                }
                foreach ($id in $ids) {
                    $port = if ($fake.Differ -and $id -ne 'id-Web') {
                        '8080'
                    }
                    else {
                        '80'
                    }
                    [pscustomobject]@{
                        InstanceID = $id; Protocol = 'TCP'; LocalPort = $port
                    }
                }
            }
        }
        Mock Get-NetFirewallRule {
            $id = if ($Name -like 'Web.compare-*') { 'id-Web.compare' }
            else { "id-$Name" }
            [pscustomobject]@{
                Name = $Name; InstanceID = $id; DisplayName = 'Web'
                Direction = 'Inbound'; Action = 'Allow'; Enabled = 'True'
                Profile = 'Any'
            }
        } -ParameterFilter { $Name -like 'Web*' }
        $data = @(
            [pscustomobject]@{
                Name = 'Web'; DisplayName = 'Web'; Direction = 'Inbound'
                Action = 'Allow'; Protocol = 'TCP'; LocalPort = '80'
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages | Should -Be @(
            "Firewall rule 'Web' (Web) is already correct"
        )
        Should -Invoke Rename-NetFirewallRule -Times 0 -Exactly
        # Comparing two rules must not read the filters of every rule
        Should -Invoke Get-NetFirewallPortFilter -Times 0 -Exactly -ParameterFilter {
            $All
        }
        # Only the rule made to compare is removed again
        Should -Invoke Remove-NetFirewallRule -Times 1 -Exactly

        $fake.Differ = $true
        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Messages |
            Should -Be @("Replaced firewall rule 'Web' (Web)")
        Should -Invoke Rename-NetFirewallRule -Times 1 -Exactly
    }
    It 'finds an existing rule whose name contains wildcard characters' {
        # Get-NetFirewallRule -Name reads [x] as a wildcard set
        Mock Get-NetFirewallRule {
            [pscustomobject]@{ Name = 'My [x] rule' }
            [pscustomobject]@{ Name = 'My x rule' }
        } -ParameterFilter { -not $Name }
        Mock Get-NetFirewallRule { } -ParameterFilter { $Name }
        $data = @(
            [pscustomobject]@{
                Name        = 'My [x] rule'
                DisplayName = 'My [x] rule'
                Direction   = 'Inbound'
                Action      = 'Allow'
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors.Count |
            Should -Be 0 -Because ($result[0].Errors -join '; ')
        $result[0].Messages |
            Should -Be @("Replaced firewall rule 'My [x] rule' (My [x] rule)")
        Should -Invoke Rename-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'My [x] rule' -and
            $NewName -like 'My [[]x] rule.backup-*'
        }
    }
    It 'says the new rule exists when the old rule cannot be removed' {
        Mock Remove-NetFirewallRule { throw 'Access is denied' }
        $data = @(
            [pscustomobject]@{
                Name        = 'Existing'
                DisplayName = 'Existing'
                Direction   = 'Inbound'
                Action      = 'Allow'
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors.Count | Should -Be 1
        $result[0].Errors[0] | Should -BeLike (
            "Firewall rule 'Existing' (Existing) was created, but the old " +
            "rule could not be removed and is kept as 'Existing.backup-*': " +
            'Access is denied'
        )
    }
    It 'keeps the existing rule when the new rule cannot be created' {
        $data = @(
            [pscustomobject]@{
                Name        = 'Existing'
                DisplayName = 'Existing'
                Direction   = 'Inbound'
                Action      = 'Allow'
                Protocol    = 'BOGUS'
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors | Should -Be @(
            ("Failed to create firewall rule 'Existing' (Existing): " +
                'The parameter is incorrect')
        )
        $invokeParams = @{
            CommandName = 'Rename-NetFirewallRule'
            Times       = 1
            Exactly     = $true
        }
        Should -Invoke @invokeParams -ParameterFilter {
            $NewName -eq 'Existing'
        }
        Should -Invoke Remove-NetFirewallRule -Times 0 -Exactly
    }
    It 'reports a failed rule and still creates the next rule' {
        $data = @(
            [pscustomobject]@{
                Name        = 'Bad'
                DisplayName = 'Bad'
                Direction   = 'Inbound'
                Action      = 'Allow'
                Protocol    = 'BOGUS'
            }
            [pscustomobject]@{
                Name        = 'Fresh'
                DisplayName = 'Fresh'
                Direction   = 'Outbound'
                Action      = 'Block'
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        $result[0].Errors | Should -Be @(
            ("Failed to create firewall rule 'Bad' (Bad): " +
                'The parameter is incorrect')
        )
        $result[0].Messages |
            Should -Be @("Created firewall rule 'Fresh' (Fresh)")
    }
    It 'joins a list of ports and reports a rule without a Name' {
        $data = @(
            [pscustomobject]@{
                Name        = 'Web'
                DisplayName = 'Web'
                Direction   = 'Inbound'
                Protocol    = 'TCP'
                LocalPort   = @('80', '443,8080')
            }
            [pscustomobject]@{
                Name        = ''
                DisplayName = 'Nameless'
                Direction   = 'Inbound'
            }
        )

        $result = @(
            & $scriptPath -Action Import -Data $data -RootFolder $TestDrive
        )

        Should -Invoke New-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Web' -and
            ($LocalPort -join '|') -eq '80|443|8080'
        }
        Should -Invoke New-NetFirewallRule -Times 1 -Exactly
        $result[0].Errors | Should -Be @(
            ("Failed to create firewall rule 'Nameless' (): " +
                'the rule has no Name, so it cannot be found again')
        )
    }
}

Describe 'Firewall rules export' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\" +
            'Firewall rules import export.ps1'
        $filterTypes = @(
            'Address', 'Port', 'Application', 'Service', 'Interface',
            'InterfaceType', 'Security'
        )
    }
    BeforeEach {
        # Real CIM instances, so a rule binds to -AssociatedNetFirewallRule
        Mock Get-NetFirewallRule {
            foreach ($id in @('{A}', '{B}', '{C}')) {
                $ruleParams = @{
                    ClassName  = 'TestFirewallRule'
                    Namespace  = 'root/standardcimv2'
                    ClientOnly = $true
                    Property   = @{
                        Name        = $id
                        InstanceID  = $id
                        DisplayName = "Rule $id"
                        Direction   = 'Inbound'
                        Enabled     = 'True'
                        Action      = 'Allow'
                        Profile     = 'Domain, Private'
                    }
                }
                $rule = New-CimInstance @ruleParams
                $rule.PSObject.TypeNames.Insert(0, (
                        'Microsoft.Management.Infrastructure.CimInstance#' +
                        'root/standardcimv2/MSFT_NetFirewallRule'
                    ))
                $rule
            }
        }
        # Every rule has each filter, except rule C its port filter
        foreach ($type in $filterTypes) {
            Mock "Get-NetFirewall${type}Filter" {
                foreach ($id in @('{A}', '{B}', '{C}')) {
                    [pscustomobject]@{
                        InstanceID = $id
                        Protocol   = 'TCP'
                        LocalPort  = @('80', '443')
                        Program    = "$env:ProgramFiles\App\app.exe"
                    }
                }
            }
        }
        Mock Get-NetFirewallPortFilter {
            foreach ($id in @('{A}', '{B}')) {
                [pscustomobject]@{
                    InstanceID = $id
                    Protocol   = 'TCP'
                    LocalPort  = @('80', '443')
                }
            }
        } -ParameterFilter { $All }
        Mock Get-NetFirewallPortFilter { } -ParameterFilter {
            $AssociatedNetFirewallRule
        }
        Mock Write-Progress
    }
    It ('reads each filter type once for all rules, and reports a rule ' +
        'without its filter') {
        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $invokeParams = @{
            Times   = 1
            Exactly = $true
        }
        foreach ($type in $filterTypes) {
            $command = "Get-NetFirewall${type}Filter"
            Should -Invoke $command @invokeParams -ParameterFilter {
                $All -and $PolicyStore -eq 'ActiveStore'
            }
        }
        @($result.Data.Name) | Should -Be @('{A}', '{B}')
        $result.Data[0].LocalPort | Should -Be '80,443'
        $result.Data[0].Profile | Should -Be 'Domain,Private'
        $result.Data[0].Program | Should -Be '%ProgramFiles%\App\app.exe'
        $result.Errors | Should -Be @(
            "Failed to export firewall rule 'Rule {C}' ({C}): " +
            'no Port filter found'
        )
        $result.Messages | Should -Be @('Exported 2 firewall rules')
        Should -Invoke Get-NetFirewallPortFilter -Times 1 -Exactly `
            -ParameterFilter {
                $AssociatedNetFirewallRule.InstanceID -eq '{C}'
            }
    }
    It ('reads a filter per rule when Windows denies reading all at once, ' +
        'as it does without administrator rights') {
        Mock Get-NetFirewallPortFilter {
            throw 'Access is denied.'
        } -ParameterFilter { $All }
        Mock Get-NetFirewallPortFilter {
            [pscustomobject]@{
                InstanceID = $AssociatedNetFirewallRule.InstanceID
                Protocol   = 'UDP'
                LocalPort  = @("$($AssociatedNetFirewallRule.InstanceID)")
            }
        } -ParameterFilter { $AssociatedNetFirewallRule }

        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors | Should -BeNullOrEmpty
        @($result.Data.Name) | Should -Be @('{A}', '{B}', '{C}')
        @($result.Data.LocalPort) | Should -Be @('{A}', '{B}', '{C}')
        $result.Data[0].Protocol | Should -Be 'UDP'
        Should -Invoke Get-NetFirewallPortFilter -Times 3 -Exactly `
            -ParameterFilter { $AssociatedNetFirewallRule }
        Should -Invoke Get-NetFirewallAddressFilter -Times 0 -Exactly `
            -ParameterFilter { $AssociatedNetFirewallRule }
    }
    It 'only replaces known folders at the start of a program path' {
        $programs = @(
            "${env:ProgramFiles(x86)}\App\a.exe"
            "\\?\$env:ProgramFiles\App\b.exe"
            "$env:SystemRoot\System32\c.exe"
        )
        Mock Get-NetFirewallApplicationFilter {
            foreach ($id in @('{A}', '{B}', '{C}')) {
                [pscustomobject]@{
                    InstanceID = $id
                    Program    = $programs[@('{A}', '{B}', '{C}').IndexOf($id)]
                }
            }
        }

        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        @($result.Data.Program) | Should -Be @(
            '%ProgramFiles(x86)%\App\a.exe'
            $programs[1]
        )
    }
    It 'exports on Windows without a Program Files (x86) folder' {
        $x86 = ${env:ProgramFiles(x86)}
        try {
            [Environment]::SetEnvironmentVariable(
                'ProgramFiles(x86)', $null, 'Process'
            )

            $result = & $scriptPath -Action Export -RootFolder $TestDrive
        }
        finally {
            [Environment]::SetEnvironmentVariable(
                'ProgramFiles(x86)', $x86, 'Process'
            )
        }

        $result.Errors.Count | Should -Be 1
        @($result.Data.Name) | Should -Be @('{A}', '{B}')
        $result.Data[0].Program | Should -Be '%ProgramFiles%\App\app.exe'
    }
    It 'does not export Group Policy rules as local rules' {
        Mock Get-NetFirewallRule {
            foreach ($id in 'Local-1', 'GroupPolicy-2', 'Local-3') {
                $source = $id -replace '-.*'
                $ruleParams = @{
                    ClassName  = 'TestFirewallRule'
                    Namespace  = 'root/standardcimv2'
                    ClientOnly = $true
                    Property   = @{
                        Name                  = $id
                        InstanceID            = $id
                        DisplayName           = "Rule $id"
                        Direction             = 'Inbound'
                        Enabled               = 'True'
                        Action                = 'Allow'
                        Profile               = 'Any'
                        PolicyStoreSourceType = $source
                    }
                }
                $rule = New-CimInstance @ruleParams
                $rule.PSObject.TypeNames.Insert(0, (
                        'Microsoft.Management.Infrastructure.CimInstance#' +
                        'root/standardcimv2/MSFT_NetFirewallRule'
                    ))
                $rule
            }
        }
        foreach ($type in $filterTypes) {
            Mock "Get-NetFirewall${type}Filter" {
                foreach ($id in @('Local-1', 'GroupPolicy-2', 'Local-3')) {
                    [pscustomobject]@{
                        InstanceID = $id
                        Protocol   = 'TCP'
                    }
                }
            }
        }
        Mock Get-NetFirewallPortFilter {
            foreach ($id in @('Local-1', 'GroupPolicy-2', 'Local-3')) {
                [pscustomobject]@{ InstanceID = $id; Protocol = 'TCP' }
            }
        } -ParameterFilter { $All }

        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors | Should -BeNullOrEmpty
        @($result.Data.Name) | Should -Be @('Local-1', 'Local-3')
    }
    It 'shows the progress of the rules under the progress of the section' {
        $null = & $scriptPath -Action Export -RootFolder $TestDrive

        Should -Invoke Write-Progress -ParameterFilter {
            $Id -eq 1 -and $ParentId -eq 0 -and
            $Status -eq 'Rule 1 of 3' -and $PercentComplete -eq 33
        }
        Should -Invoke Write-Progress -Times 1 -Exactly -ParameterFilter {
            $Id -eq 1 -and $Completed
        }
    }
}