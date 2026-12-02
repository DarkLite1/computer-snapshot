#Requires -Version 5.1
<#
.SYNOPSIS
    Export or import Firewall rules as a configuration section.
.DESCRIPTION
    Import creates each rule in the persistent store. An existing rule with
    the same Name is replaced, but only once the new rule has been created:
    when creating fails, the existing rule is kept. A rule that already is
    what the configuration describes is left alone and reported as already
    correct: the new rule is made under another name, read back the way an
    export reads rules, compared with the existing one and removed again;
    when that comparison is not possible the rule is replaced. Settings that
    are empty or missing from the configuration use the Windows defaults.
    A rule without a Name is reported, as the next run could not find it.
    Each failed rule is reported in Errors and the remaining rules are still
    processed.
.PARAMETER Action
    Export captures data in memory. Import applies Data to Windows.
.PARAMETER Data
    Resolved section data. An empty section performs no operations.
.PARAMETER RootFolder
    Absolute USB root for asset paths. No configuration files are written here.
.OUTPUTS
    Exactly one object: Data (export only), a string array of Messages and a
    string array of Errors.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Export', 'Import')][string]$Action,
    $Data,
    [Parameter(Mandatory)][string]$RootFolder
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Common\Section.ps1"

#region Windows helpers
Function Get-FirewallRuleByNameHC {
    # -Name reads [ ] * ? as wildcards, so a rule named 'My [x] rule' is
    # not found by its own name. Such a name is matched exactly instead.
    Param (
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$PolicyStore
    )
    $params = @{
        PolicyStore = $PolicyStore
        ErrorAction = 'Ignore'
    }
    if ($Name -notmatch '[\[\]*?]') {
        return @(Get-NetFirewallRule -Name $Name @params)
    }
    @(
        Get-NetFirewallRule @params |
        Where-Object { $_.Name -eq $Name }
    )
}

Function Export-FirewallRulesHC {
    Param(
        [String]$Name = '*',
        # The rule with exactly this Name only
        [String]$RuleName,
        [String]$PolicyStore = 'ActiveStore',
        [Switch]$Inbound,
        [Switch]$Outbound,
        [Switch]$Enabled,
        [Switch]$Disabled,
        [Switch]$Block,
        [Switch]$Allow
    )

    Function ConvertTo-BooleanHC {
        Param (
            $Value
        )
        if ($Value -is [Boolean]) {
            $Value
        }
        else {
            if (($Value -eq 'True') -or ($Value -eq '1')) {
                $true
            }
            else {
                $false
            }
        }
    }

    Function ConvertTo-StringArrayHC {
        Param(
            $StringArray
        )
        $Result = ''
        if ($StringArray) {
            Foreach ($Value In $StringArray) {
                if ($Result -ne '') { $Result += ',' }
                $Result += $Value
            }
        }
        $Result
    }

    Try {
        #region Filter rules
        $Direction = '*'
        if ($Inbound -And !$Outbound) { $Direction = 'Inbound' }
        if (!$Inbound -And $Outbound) { $Direction = 'Outbound' }

        $RuleState = '*'
        if ($Enabled -And !$Disabled) { $RuleState = 'True' }
        if (!$Enabled -And $Disabled) { $RuleState = 'False' }

        $Action = '*'
        if ($Allow -And !$Block) { $Action = 'Allow' }
        if (!$Allow -And $Block) { $Action = 'Block' }
        #endregion

        #region Get firewall rules
        Write-Verbose "Get firewall rules from '$PolicyStore'"

        $params = @{
            DisplayName = $Name
            PolicyStore = $PolicyStore
        }
        $firewallRules = @(
            if ($RuleName) {
                Get-FirewallRuleByNameHC -Name $RuleName -PolicyStore $PolicyStore
            }
            else {
                Get-NetFirewallRule @params | Where-Object {
                    $_.Direction -like $Direction -and
                    $_.Enabled -like $RuleState -and
                    $_.Action -like $Action
                }
            }
        ) | Where-Object {
            # The active store also holds Group Policy rules: exporting them
            # would turn them into local rules on restore
            $PolicyStore -ne 'ActiveStore' -or
            $null -eq $_.PolicyStoreSourceType -or
            [string]$_.PolicyStoreSourceType -eq 'Local'
        }
        $firewallRules = @($firewallRules)
        #endregion

        #region Get the filters of all rules at once
        # One query per filter type instead of seven per rule: with
        # hundreds of rules, asking per rule takes minutes. Without
        # administrator rights Windows denies some of these queries; the
        # filters they miss are then asked per rule, which is allowed. A
        # single rule is always asked per rule: reading every filter of
        # every rule to compare one takes seconds
        $filters = @{}
        foreach ($type in @(
                'Address', 'Port', 'Application', 'Service', 'Interface',
                'InterfaceType', 'Security'
            )) {
            $filters[$type] = @{}
            if ($RuleName) { continue }

            $progressParams = @{
                Id       = 1
                ParentId = 0
                Activity = 'Firewall rules'
                Status   = (
                    "Read the $type filters of $($firewallRules.Count) rules"
                )
            }
            Write-Progress @progressParams
            $filterParams = @{
                All         = $true
                PolicyStore = $PolicyStore
                ErrorAction = 'Stop'
            }
            try {
                foreach ($filter in @(
                        & "Get-NetFirewall${type}Filter" @filterParams
                    )) {
                    $filters[$type][[string]$filter.InstanceID] = $filter
                }
            }
            catch {
                Write-Verbose "Read the $type filters per rule: $_"
            }
        }
        #endregion

        #region Create firewall rule details for export
        # Known folders in program paths become environment variables; the
        # folder must be the start of the path, and is absent on 32-bit
        # Windows for ProgramFiles(x86)
        $knownFolders = foreach ($folder in @(
                @{ Path = $ENV:SystemRoot; Variable = '%SystemRoot%\' }
                @{
                    Path     = ${ENV:ProgramFiles(x86)}
                    Variable = '%ProgramFiles(x86)%\'
                }
                @{ Path = $ENV:ProgramFiles; Variable = '%ProgramFiles%\' }
            )) {
            if ($folder.Path) {
                @{
                    Pattern  = '^' + [regex]::Escape($folder.Path) + '\\'
                    Variable = $folder.Variable
                }
            }
        }
        $ruleNumber = 0

        $firewallRuleSet = ForEach ($rule In $firewallRules) {
            $ruleNumber++
            if ($ruleNumber % 25 -eq 1) {
                $progressParams = @{
                    Id              = 1
                    ParentId        = 0
                    Activity        = 'Firewall rules'
                    Status          = (
                        "Rule $ruleNumber of $($firewallRules.Count)"
                    )
                    PercentComplete = [int](
                        100 * $ruleNumber / $firewallRules.Count
                    )
                }
                Write-Progress @progressParams
            }
            Write-Verbose (
                "Firewall rule `"$($rule.DisplayName)`" ($($rule.Name))"
            )
            try {
                $id = [string]$rule.InstanceID
                foreach ($type in @($filters.Keys)) {
                    if ($filters[$type].ContainsKey($id)) { continue }
                    $filterParams = @{
                        AssociatedNetFirewallRule = $rule
                        ErrorAction               = 'Stop'
                    }
                    try {
                        $filter = @(
                            & "Get-NetFirewall${type}Filter" @filterParams
                        ) | Select-Object -First 1
                        if ($filter) { $filters[$type][$id] = $filter }
                    }
                    catch {
                        Write-Verbose "No $type filter for rule '$id': $_"
                    }
                }
                $missing = @(
                    $filters.Keys | Where-Object {
                        -not $filters[$_].ContainsKey($id)
                    } | Sort-Object
                )
                if ($missing.Count) {
                    throw "no $($missing -join ', ') filter found"
                }
                $AddressFilter = $filters.Address[$id]
                $PortFilter = $filters.Port[$id]
                $ApplicationFilter = $filters.Application[$id]
                $ServiceFilter = $filters.Service[$id]
                $InterfaceFilter = $filters.Interface[$id]
                $InterfaceTypeFilter = $filters.InterfaceType[$id]
                $SecurityFilter = $filters.Security[$id]

                $prog = $ApplicationFilter.Program
                foreach ($knownFolder in $knownFolders) {
                    $replacement = $knownFolder.Pattern, $knownFolder.Variable
                    $prog = $prog -Replace $replacement
                }

                [Ordered]@{
                    Name                = $rule.Name
                    DisplayName         = $rule.DisplayName
                    Description         = $rule.Description
                    Action              = [String]$rule.Action
                    Direction           = [String]$rule.Direction
                    Enabled             = ConvertTo-BooleanHC $rule.Enabled
                    Profile             = [String]$rule.Profile -replace ' '
                    Protocol            = $PortFilter.Protocol
                    LocalPort           = ConvertTo-StringArrayHC (
                        $PortFilter.LocalPort
                    )
                    RemotePort          = ConvertTo-StringArrayHC (
                        $PortFilter.RemotePort
                    )
                    IcmpType            = ConvertTo-StringArrayHC (
                        $PortFilter.IcmpType
                    )
                    DynamicTarget       = [String]$PortFilter.DynamicTarget
                    Group               = $rule.Group
                    Platform            = ConvertTo-StringArrayHC $rule.Platform
                    EdgeTraversalPolicy = [String]$rule.EdgeTraversalPolicy
                    LooseSourceMapping  = ConvertTo-BooleanHC (
                        $rule.LooseSourceMapping
                    )
                    LocalOnlyMapping    = ConvertTo-BooleanHC (
                        $rule.LocalOnlyMapping
                    )
                    Owner               = $rule.Owner
                    LocalAddress        = ConvertTo-StringArrayHC (
                        $AddressFilter.LocalAddress
                    )
                    RemoteAddress       = ConvertTo-StringArrayHC (
                        $AddressFilter.RemoteAddress
                    )
                    Program             = $prog
                    Package             = $ApplicationFilter.Package
                    Service             = $ServiceFilter.Service
                    InterfaceAlias      = ConvertTo-StringArrayHC (
                        $InterfaceFilter.InterfaceAlias
                    )
                    InterfaceType       = (
                        [String]$InterfaceTypeFilter.InterfaceType
                    )
                    LocalUser           = $SecurityFilter.LocalUser
                    RemoteUser          = $SecurityFilter.RemoteUser
                    RemoteMachine       = $SecurityFilter.RemoteMachine
                    Authentication      = (
                        [String]$SecurityFilter.Authentication
                    )
                    Encryption          = [String]$SecurityFilter.Encryption
                    OverrideBlockRules  = ConvertTo-BooleanHC (
                        $SecurityFilter.OverrideBlockRules
                    )
                }
            }
            catch {
                $errors.Add(
                    'Failed to export firewall rule ' +
                    "'$($rule.DisplayName)' ($($rule.Name)): " +
                    "$($_.Exception.Message)"
                )
            }
        }
        #endregion

        Write-Progress -Id 1 -Activity 'Firewall rules' -Completed
        return @($firewallRuleSet)
    }
    Catch {
        throw "Failed to export the firewall rules: $_"
    }
}

Function Import-FirewallRulesHC {
    Param(
        [Parameter(Mandatory)]
        $Data,
        [String]$PolicyStore = 'PersistentStore'
    )

    Function ConvertTo-StringArrayHC {
        Param (
            $List,
            [String]$DefaultValue = 'Any'
        )
        # A comma separated string, or a list of such strings
        $items = @(
            @($List) | Where-Object { $null -ne $_ } |
            ForEach-Object { [String]$_ -split ',' } |
            Where-Object { $_ -ne '' }
        )
        if ($items.Count) {
            return $items
        }
        else {
            return $DefaultValue
        }
    }

    Function ConvertTo-BooleanHC {
        Param (
            $Value
        )
        if ($Value -is [Boolean]) {
            $Value
        }
        else {
            if (($Value -eq 'True') -or ($Value -eq '1')) {
                $true
            }
            else {
                $false
            }
        }
    }

    Try {
        $firewallRules = $Data

        ForEach ($rule In $firewallRules) {
            $newRuleParams = @{
                Name                = $rule.Name
                DisplayName         = $rule.DisplayName
                Description         = $rule.Description
                Group               = $rule.Group
                Enabled             = if (
                    $null -eq $rule.Enabled -or
                    ($rule.Enabled -is [string] -and $rule.Enabled -eq '')
                ) {
                    # Missing: the Windows default, an enabled rule
                    $null
                }
                elseif (ConvertTo-BooleanHC $rule.Enabled) {
                    # only accepts a string not a boolean
                    'true'
                }
                else {
                    'false'
                }
                Profile             = $rule.Profile
                Direction           = $rule.Direction
                Action              = $rule.Action
                EdgeTraversalPolicy = $rule.EdgeTraversalPolicy
                LooseSourceMapping  = ConvertTo-BooleanHC (
                    $rule.LooseSourceMapping
                )
                LocalOnlyMapping    = ConvertTo-BooleanHC $rule.LocalOnlyMapping
                LocalAddress        = ConvertTo-StringArrayHC $rule.LocalAddress
                RemoteAddress       = ConvertTo-StringArrayHC (
                    $rule.RemoteAddress
                )
                Protocol            = $rule.Protocol
                LocalPort           = ConvertTo-StringArrayHC $rule.LocalPort
                RemotePort          = ConvertTo-StringArrayHC $rule.RemotePort
                IcmpType            = ConvertTo-StringArrayHC $rule.IcmpType
                DynamicTarget       = $rule.DynamicTarget
                Program             = $rule.Program
                Service             = $rule.Service
                InterfaceAlias      = ConvertTo-StringArrayHC (
                    $rule.InterfaceAlias
                )
                InterfaceType       = $rule.InterfaceType
                LocalUser           = $rule.LocalUser
                RemoteUser          = $rule.RemoteUser
                RemoteMachine       = $rule.RemoteMachine
                Authentication      = $rule.Authentication
                Encryption          = $rule.Encryption
                OverrideBlockRules  = ConvertTo-BooleanHC (
                    $rule.OverrideBlockRules
                )
            }
            if ($rule.Platform) {
                $newRuleParams.Platform = ConvertTo-StringArrayHC (
                    $rule.Platform
                )
            }
            if ($rule.Owner) {
                $newRuleParams.Owner = $rule.Owner
            }
            if ($rule.Package) {
                $newRuleParams.Package = $rule.Package
            }

            # Empty or missing settings use the Windows default; passing
            # $null to an enumeration parameter such as Profile or Direction
            # fails
            foreach ($key in @($newRuleParams.Keys)) {
                $value = $newRuleParams[$key]
                if (
                    $null -eq $value -or
                    ($value -is [string] -and $value -eq '')
                ) {
                    $newRuleParams.Remove($key)
                }
            }

            Try {
                Write-Verbose (
                    "Create firewall rule '$($rule.DisplayName)' " +
                    "'($($rule.Name))'"
                )
                $newRuleCreated = $false
                # Windows would give the rule a new name on every run, so
                # each run would add the rule again
                if ([string]::IsNullOrWhiteSpace($rule.Name)) {
                    throw 'the rule has no Name, so it cannot be found again'
                }

                #region Move an existing rule aside, so it can be restored
                $backupName = $null
                $newRuleCreated = $false
                if ($rule.Name) {
                    $existingRule = @(
                        Get-FirewallRuleByNameHC -Name $rule.Name `
                            -PolicyStore $PolicyStore
                    )

                    #region Leave a rule alone that already is as configured
                    # The new rule is made under another name and read back
                    # the way an export reads rules, so both sides have the
                    # same defaults. Any problem here means: replace it.
                    if ($existingRule.Count -eq 1) {
                        $sameRule = $false
                        $compareName = '{0}.compare-{1}' -f $rule.Name, (
                            [guid]::NewGuid().ToString('N')
                        )
                        $compareCreated = $false
                        $errorCount = $errors.Count
                        try {
                            $compareParams = $newRuleParams.Clone()
                            $compareParams.Name = $compareName
                            $compareParams.PolicyStore = $PolicyStore
                            $null = New-NetFirewallRule @compareParams
                            $compareCreated = $true

                            $oldData = @(
                                Export-FirewallRulesHC -RuleName $rule.Name `
                                    -PolicyStore $PolicyStore
                            )
                            $newData = @(
                                Export-FirewallRulesHC -RuleName $compareName `
                                    -PolicyStore $PolicyStore
                            )
                            if (
                                $errors.Count -eq $errorCount -and
                                $oldData.Count -eq 1 -and
                                $newData.Count -eq 1
                            ) {
                                $keys = @($oldData[0].Keys) | Where-Object {
                                    $_ -ne 'Name'
                                }
                                $sameRule = (
                                    @($keys).Count -eq
                                    (@($newData[0].Keys).Count - 1)
                                )
                                foreach ($key in $keys) {
                                    if (
                                        [string]$oldData[0][$key] -cne
                                        [string]$newData[0][$key]
                                    ) {
                                        $sameRule = $false
                                        break
                                    }
                                }
                            }
                        }
                        catch {
                            Write-Verbose "Compare firewall rule: $_"
                        }
                        finally {
                            # Failures while reading are not failures of
                            # this rule
                            while ($errors.Count -gt $errorCount) {
                                $errors.RemoveAt($errors.Count - 1)
                            }
                            if ($compareCreated) {
                                try {
                                    Get-FirewallRuleByNameHC `
                                        -Name $compareName `
                                        -PolicyStore $PolicyStore |
                                    Remove-NetFirewallRule
                                }
                                catch {
                                    Write-Verbose "Remove compare rule: $_"
                                }
                            }
                        }

                        if ($sameRule) {
                            $messages.Add(
                                "Firewall rule '$($rule.DisplayName)' " +
                                "($($rule.Name)) is already correct"
                            )
                            continue
                        }
                    }
                    #endregion

                    if ($existingRule.Count) {
                        $backupName = '{0}.backup-{1}' -f $rule.Name, (
                            [guid]::NewGuid().ToString('N')
                        )
                        Write-Verbose (
                            "Rename existing rule '$($rule.Name)' " +
                            "to '$backupName'"
                        )
                        $existingRule |
                            Rename-NetFirewallRule -NewName $backupName
                    }
                }
                #endregion

                try {
                    $newRuleParams.PolicyStore = $PolicyStore
                    $null = New-NetFirewallRule @newRuleParams
                    $newRuleCreated = $true
                }
                catch {
                    $createError = $_
                    if ($backupName) {
                        Write-Verbose (
                            "Restore existing rule '$($rule.Name)' " +
                            "from '$backupName'"
                        )
                        try {
                            Get-FirewallRuleByNameHC -Name $backupName `
                                -PolicyStore $PolicyStore |
                            Rename-NetFirewallRule -NewName $rule.Name
                        }
                        catch {
                            throw (
                                "$($createError.Exception.Message); " +
                                'the existing rule could not be restored ' +
                                "and is kept as '$backupName': " +
                                "$($_.Exception.Message)"
                            )
                        }
                    }
                    throw $createError
                }

                if ($backupName) {
                    Write-Verbose "Remove backup rule '$backupName'"
                    Get-FirewallRuleByNameHC -Name $backupName `
                        -PolicyStore $PolicyStore |
                    Remove-NetFirewallRule
                    $messages.Add(
                        "Replaced firewall rule '$($rule.DisplayName)' " +
                        "($($rule.Name))"
                    )
                }
                else {
                    $messages.Add(
                        "Created firewall rule '$($rule.DisplayName)' " +
                        "($($rule.Name))"
                    )
                }
            }
            Catch {
                if ($newRuleCreated) {
                    # The old rule is still there next to the new one
                    $errors.Add(
                        "Firewall rule '$($rule.DisplayName)' " +
                        "($($rule.Name)) was created, but the old rule " +
                        "could not be removed and is kept as " +
                        "'$backupName': $($_.Exception.Message)"
                    )
                }
                else {
                    $errors.Add(
                        'Failed to create firewall rule ' +
                        "'$($rule.DisplayName)' ($($rule.Name)): " +
                        "$($_.Exception.Message)"
                    )
                }
            }
        }
    }
    Catch {
        throw "Failed to import the firewall rules: $_"
    }
}
#endregion

$exportData = $null

# Lists, so the helper functions can add to them from their own scope
$messages = New-Object 'System.Collections.Generic.List[string]'
$errors = New-Object 'System.Collections.Generic.List[string]'

if ($Action -eq 'Import' -and (Test-EmptySectionHC $Data)) {
    Write-Verbose 'Import Firewall rules: empty section, nothing to do'
    return New-SectionResultHC -Messages 'Nothing to do'
}

if ($Action -eq 'Export') {
    #region Capture section
    Write-Verbose 'Export Firewall rules'
    $exportData = @(Export-FirewallRulesHC)
    #endregion

    $messages.Add("Exported $($exportData.Count) firewall rules")
}
else {
    #region Apply section
    Write-Verbose 'Import Firewall rules'
    Import-FirewallRulesHC -Data $Data
    #endregion
}

$resultParams = @{
    Data     = $exportData
    Messages = $messages
    Errors   = $errors
}
New-SectionResultHC @resultParams