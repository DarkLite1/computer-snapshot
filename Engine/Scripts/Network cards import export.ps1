#Requires -Version 5.1
<#
.SYNOPSIS
    Export or import Network cards as a configuration section.
.DESCRIPTION
    Each entry has two parts: FindBy finds the card, Change says what to
    change on it. FindBy has exactly one of:
    - Description: a card whose description matches exactly is used first,
      otherwise the one card whose description contains the text. The
      description comes from the driver and cannot be changed.
    - Name: the card with this current name, such as 'Ethernet'.
    - OnlyCard: true: the one physical card of the computer, for computers
      with a single network card; 'WiFi', 'Wired' or 'Mobile': the one card
      of that kind, such as the Ethernet card of a laptop that also has
      Wi-Fi, or the mobile broadband (SIM) card. VPN, virtual and Bluetooth
      adapters do not count; with no or several such cards the entry is
      reported.
    Change renames the card (NewName), sets its DnsSuffix, DNS registration
    (RegisterInDns, UseDnsSuffixWhenRegistering), NetworkCategory,
    IPSettings, NetBios and IPv6Enabled, in that order. When a step fails,
    the remaining steps for that card are skipped. Entries that match no
    card or more than one card are reported. Each problem is reported in
    Errors and the remaining cards are still processed.

    IPSettings either makes the card use DHCP ({ Dhcp = $true }), or gives it
    one static IPAddress with PrefixLength, an optional DefaultGateway and
    optional DNSServers. A static address replaces all IPv4 addresses and the
    default gateway of the card. DNSServers replaces the DNS servers, also
    with DHCP, so the address can be automatic while the DNS servers are
    fixed; an empty list makes DNS automatic. When DNSServers is left out,
    a static address leaves DNS unchanged, but Dhcp true makes DNS
    automatic too, also on a card that already uses DHCP, so the card is
    fully automatic. When an IPv4 change fails, the previous DHCP setting,
    addresses, default gateway and DNS servers are restored, best effort,
    and the error says whether that worked.

    Export finds each card by its description and writes its current name
    and settings in Change, including its IPv4 settings: Dhcp true, or its
    static address with gateway, and DNS servers that were set by hand. With
    several static addresses, the one on the subnet of the default gateway
    is written. A card with neither DHCP nor an address gets no IPSettings.
    The static address is written as an {{ipv4:...}} placeholder that
    shows the exported address, so the restore asks for it; the prefix
    length, gateway and DNS servers are written as they are.
.PARAMETER Action
    Export captures data in memory. Import applies Data to Windows.
.PARAMETER Data
    Resolved section data. An empty section performs no operations.
.PARAMETER RootFolder
    Absolute USB root for asset paths. No configuration files are written
    here.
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
$netBiosSettings = @('Default', 'Enabled', 'Disabled')

function Get-NetBiosSettingHC {
    # Default (from DHCP), Enabled or Disabled
    param([Parameter(Mandatory)]$Adapter)
    $params = @{
        LiteralPath = (
            'HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\' +
            "Interfaces\Tcpip_$($Adapter.InterfaceGuid)"
        )
        Name        = 'NetbiosOptions'
        ErrorAction = 'SilentlyContinue'
    }
    $netBiosSettings[[int](Get-ItemProperty @params).NetbiosOptions]
}

function Set-NetBiosSettingHC {
    param(
        [Parameter(Mandatory)]$Adapter,
        [Parameter(Mandatory)][ValidateSet('Default', 'Enabled', 'Disabled')]
        [string]$Setting
    )
    $option = [uint32]$netBiosSettings.IndexOf($Setting)
    $params = @{
        ClassName = 'Win32_NetworkAdapterConfiguration'
        Filter    = "InterfaceIndex = $([int]$Adapter.InterfaceIndex)"
    }
    $configuration = Get-CimInstance @params
    if ($configuration.IPEnabled) {
        $params = @{
            InputObject = $configuration
            MethodName  = 'SetTcpipNetbios'
            Arguments   = @{ TcpipNetbiosOptions = $option }
        }
        $result = Invoke-CimMethod @params
        # 1 means the change needs a restart
        if ($result.ReturnValue -notin 0, 1) {
            throw "SetTcpipNetbios returned $($result.ReturnValue)"
        }
    }
    else {
        # Windows refuses the method without IP, the card reads this later
        $params = @{
            LiteralPath = (
                'HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\' +
                "Interfaces\Tcpip_$($Adapter.InterfaceGuid)"
            )
            Name        = 'NetbiosOptions'
            Value       = $option
            Type        = 'DWord'
        }
        Set-ItemProperty @params
    }
}

function Find-NetAdapterHC {
    # Exact description first, so identical cards such as 'Intel(R) Ethernet'
    # and 'Intel(R) Ethernet #2' are never confused; otherwise a single
    # card whose description contains the text
    param([Parameter(Mandatory)][string]$Description)
    $exact = @(
        $netAdapters |
        Where-Object { $_.InterfaceDescription -eq $Description }
    )
    if ($exact.Count -eq 1) { return $exact[0] }
    if ($exact.Count -gt 1) {
        throw (
            "$($exact.Count) network cards have the description " +
            "'$Description'"
        )
    }
    $partial = @($netAdapters | Where-Object {
            $_.InterfaceDescription -and
            $_.InterfaceDescription.IndexOf(
                $Description, [StringComparison]::OrdinalIgnoreCase
            ) -ge 0
        })
    if ($partial.Count -eq 0) {
        throw (
            'no network card found with a description containing ' +
            "'$Description'"
        )
    }
    if ($partial.Count -gt 1) {
        $descriptions = (
            $partial | ForEach-Object { $_.InterfaceDescription }
        ) -join ', '
        throw (
            "$($partial.Count) network cards match the description " +
            "'$Description' ($descriptions); use the full description"
        )
    }
    $partial[0]
}

function Get-NetAdapterKindHC {
    <#
    .SYNOPSIS
        WiFi, Wired, Mobile, or nothing for a card that OnlyCard never
        counts: no hardware (VPN and virtual adapters, such as a Hyper-V
        switch) or Bluetooth.
    .DESCRIPTION
        NdisPhysicalMedium says what a card is: 9 Native 802.11 and 1
        Wireless LAN are Wi-Fi, 10 is Bluetooth, 8 Wireless WAN and 12 WiMax
        are mobile broadband. Every other physical card, such as 14 (802.3)
        for Ethernet, is wired. Mobile broadband counts for the only
        physical card, but is neither Wi-Fi nor wired.
    #>
    param([Parameter(Mandatory)]$Adapter)
    if (-not $Adapter.HardwareInterface) {
        return
    }
    switch ([int]$Adapter.NdisPhysicalMedium) {
        { $_ -in 1, 9 } {
            return 'WiFi'
        }
        { $_ -in 8, 12 } {
            return 'Mobile'
        }
        10 {
            return
        }
        default {
            return 'Wired'
        }
    }
}

function Find-OnlyNetAdapterHC {
    # The one physical card of the computer, or of one kind: WiFi, Wired or
    # Mobile
    param(
        [ValidateSet('Any', 'WiFi', 'Wired', 'Mobile')][string]$Kind = 'Any'
    )
    $cards = @(
        $netAdapters | Where-Object {
            $cardKind = Get-NetAdapterKindHC -Adapter $_
            $cardKind -and ($Kind -eq 'Any' -or $cardKind -eq $Kind)
        }
    )
    if ($cards.Count -eq 1) {
        return $cards[0]
    }
    $what = switch ($Kind) {
        'WiFi' {
            'Wi-Fi network card'
        }
        'Wired' {
            'wired network card'
        }
        'Mobile' {
            'mobile broadband network card'
        }
        default {
            'physical network card'
        }
    }
    if (-not $cards.Count) {
        throw "FindBy OnlyCard: this computer has no $what"
    }
    $list = (
        $cards | ForEach-Object {
            "'$($_.Name)' ($($_.InterfaceDescription))"
        }
    ) -join ', '
    throw (
        "FindBy OnlyCard: this computer has $($cards.Count) ${what}s " +
        "($list); use Description or Name instead"
    )
}

function Find-CardHC {
    # The card of a configuration entry, by FindBy.Description,
    # FindBy.Name or FindBy.OnlyCard
    param($FindBy)
    $hasDescription = -not [string]::IsNullOrWhiteSpace($FindBy.Description)
    $hasName = -not [string]::IsNullOrWhiteSpace($FindBy.Name)
    $onlyCardValue = $FindBy.OnlyCard
    if ($onlyCardValue -is [string]) {
        # 'true' means the same as true; an empty string means no OnlyCard
        $onlyCardValue = $onlyCardValue.Trim()
        if ($onlyCardValue -eq 'true') { $onlyCardValue = $true }
        elseif ($onlyCardValue -in '', 'false') { $onlyCardValue = $false }
    }
    $onlyCard = $null -ne $onlyCardValue -and $onlyCardValue -ne $false
    $ways = @($hasDescription, $hasName, $onlyCard) -eq $true
    if ($ways.Count -gt 1) {
        throw 'FindBy has more than one of Description, Name and OnlyCard'
    }
    if ($onlyCard) {
        $kind = if ($onlyCardValue -is [bool]) {
            'Any'
        }
        else {
            [string]$onlyCardValue
        }
        if ($kind -notin @('Any', 'WiFi', 'Wired', 'Mobile')) {
            throw (
                "FindBy OnlyCard '$kind' is unknown; use true, " +
                "'WiFi', 'Wired' or 'Mobile'"
            )
        }
        return Find-OnlyNetAdapterHC -Kind $kind
    }
    if ($hasDescription) {
        return Find-NetAdapterHC -Description $FindBy.Description
    }
    if (-not $hasName) {
        throw (
            'FindBy needs Description, Name or OnlyCard to find the ' +
            'network card'
        )
    }
    $named = @($netAdapters | Where-Object { $_.Name -eq $FindBy.Name })
    if (-not $named.Count) {
        $names = ($netAdapters | ForEach-Object { $_.Name }) -join ', '
        throw (
            "no network card found with Name '$($FindBy.Name)'; " +
            "names: $names"
        )
    }
    $named[0]
}

function Get-IPv4StateHC {
    # Current IPv4 settings of a card
    param([Parameter(Mandatory)]$Adapter)
    $interfaceParams = @{
        InterfaceIndex = $Adapter.InterfaceIndex
        AddressFamily  = 'IPv4'
        ErrorAction    = 'SilentlyContinue'
    }
    $interface = Get-NetIPInterface @interfaceParams
    if (-not $interface) { return $null }
    $addressParams = @{
        InterfaceIndex = $Adapter.InterfaceIndex
        AddressFamily  = 'IPv4'
        ErrorAction    = 'SilentlyContinue'
    }
    $addresses = @(
        Get-NetIPAddress @addressParams |
        Where-Object { $_.PrefixOrigin -ne 'WellKnown' }
    )
    $routeParams = @{
        InterfaceIndex    = $Adapter.InterfaceIndex
        DestinationPrefix = '0.0.0.0/0'
        ErrorAction       = 'SilentlyContinue'
    }
    $routes = @(
        Get-NetRoute @routeParams
    )
    # NameServer holds only DNS servers set by hand, not those from DHCP
    $dnsServers = @()
    if ($Adapter.InterfaceGuid) {
        $key = (
            'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\' +
            "Interfaces\$($Adapter.InterfaceGuid)"
        )
        $nameServerParams = @{
            LiteralPath = $key
            Name        = 'NameServer'
            ErrorAction = 'SilentlyContinue'
        }
        $nameServer = (Get-ItemProperty @nameServerParams).NameServer
        $dnsServers = @(
            [string]$nameServer -split '[,\s]+' | Where-Object { $_ }
        )
    }
    [pscustomobject]@{
        Dhcp       = [string]$interface.Dhcp -eq 'Enabled'
        Addresses  = $addresses
        Routes     = $routes
        DnsServers = $dnsServers
    }
}

function Remove-IPv4DefaultRouteHC {
    # Removing the address can already remove the default route, and
    # Remove-NetRoute fails when there is none: read the routes again
    param([Parameter(Mandatory)]$Adapter)

    $state = Get-IPv4StateHC -Adapter $Adapter
    if ($state -and $state.Routes.Count) {
        $params = @{
            InterfaceIndex    = $Adapter.InterfaceIndex
            DestinationPrefix = '0.0.0.0/0'
            Confirm           = $false
        }
        Remove-NetRoute @params
    }
}

function Restore-IPv4StateHC {
    # Best effort: puts back the IPv4 settings read by Get-IPv4StateHC before
    # a change, step by step, and returns the steps that failed
    param(
        [Parameter(Mandatory)]$Adapter,
        [Parameter(Mandatory)]$State,
        [switch]$Dns
    )
    Write-Verbose "Restore the previous IPv4 settings of '$($Adapter.Name)'"
    $index = $Adapter.InterfaceIndex
    $failures = [System.Collections.Generic.List[string]]::new()
    $restoreStep = {
        param([string]$Description, [scriptblock]$Action)
        try {
            $null = & $Action
        }
        catch {
            $failures.Add("${Description}: $($_.Exception.Message)")
        }
    }
    $getCurrent = {
        $current = Get-IPv4StateHC -Adapter $Adapter
        if (-not $current) {
            throw 'the card has no IPv4 settings'
        }
        $current
    }

    $current = $null
    try {
        $current = & $getCurrent
    }
    catch {
        $failures.Add(
            "the current settings could not be read: $($_.Exception.Message)"
        )
    }

    if ($current -and $State.Dhcp) {
        if (-not $current.Dhcp) {
            if ($current.Addresses.Count) {
                & $restoreStep 'the static addresses could not be removed' {
                    $params = @{
                        InterfaceIndex = $index
                        AddressFamily  = 'IPv4'
                        Confirm        = $false
                    }
                    Remove-NetIPAddress @params
                }
            }
            & $restoreStep 'the default gateway could not be removed' {
                Remove-IPv4DefaultRouteHC -Adapter $Adapter
            }
            & $restoreStep 'DHCP could not be enabled again' {
                $params = @{
                    InterfaceIndex = $index
                    AddressFamily  = 'IPv4'
                    Dhcp           = 'Enabled'
                }
                Set-NetIPInterface @params
            }
        }
    }
    elseif ($current) {
        if ($current.Dhcp) {
            & $restoreStep 'DHCP could not be turned off again' {
                $params = @{
                    InterfaceIndex = $index
                    AddressFamily  = 'IPv4'
                    Dhcp           = 'Disabled'
                }
                Set-NetIPInterface @params
            }
            try {
                $current = & $getCurrent
            }
            catch {
                $failures.Add(
                    'the current settings could not be read: ' +
                    "$($_.Exception.Message)"
                )
                $current = [pscustomobject]@{
                    Addresses = @()
                    Routes    = @()
                }
            }
        }

        $oldAddresses = @(
            $State.Addresses |
            ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }
        )
        $oldGateways = @(
            $State.Routes |
            ForEach-Object { [string]$_.NextHop } |
            Where-Object { $_ -and $_ -ne '0.0.0.0' }
        )
        # Removing an address can remove the default route with it: read the
        # card again after each kind of removal. A failed read keeps the
        # previous lists.
        $now = @{}
        $readLists = {
            try { $fresh = & $getCurrent }
            catch {
                $failures.Add(
                    'the current settings could not be read: ' +
                    "$($_.Exception.Message)"
                )
                return
            }
            $now.Addresses = @(
                $fresh.Addresses |
                ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }
            )
            $now.Gateways = @(Get-IPv4GatewayHC -State $fresh)
        }
        $now.Addresses = @(
            $current.Addresses |
            ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }
        )
        $now.Gateways = @(Get-IPv4GatewayHC -State $current)
        foreach ($address in @($current.Addresses)) {
            if ($oldAddresses -notcontains
                "$($address.IPAddress)/$($address.PrefixLength)"
            ) {
                $step = "the address $($address.IPAddress) could not be removed"
                & $restoreStep $step {
                    $params = @{
                        InterfaceIndex = $index
                        IPAddress      = $address.IPAddress
                        Confirm        = $false
                    }
                    Remove-NetIPAddress @params
                }
            }
        }
        & $readLists

        foreach ($gateway in @($now.Gateways)) {
            if ($gateway -and $oldGateways -notcontains $gateway) {
                $step = "the default gateway $gateway could not be removed"
                & $restoreStep $step {
                    $params = @{
                        InterfaceIndex    = $index
                        DestinationPrefix = '0.0.0.0/0'
                        NextHop           = $gateway
                        Confirm           = $false
                    }
                    Remove-NetRoute @params
                }
            }
        }
        & $readLists
        $currentAddresses = @($now.Addresses)
        $currentGateways = @($now.Gateways)

        foreach ($address in @($State.Addresses)) {
            $text = "$($address.IPAddress)/$($address.PrefixLength)"
            if ($currentAddresses -notcontains $text) {
                & $restoreStep "the address $text could not be added back" {
                    $oldAddress = @{
                        InterfaceIndex = $index
                        AddressFamily  = 'IPv4'
                        IPAddress      = [string]$address.IPAddress
                        PrefixLength   = [int]$address.PrefixLength
                    }
                    New-NetIPAddress @oldAddress
                }
            }
        }

        foreach ($gateway in $oldGateways) {
            if ($currentGateways -notcontains $gateway) {
                $step = "the default gateway $gateway could not be added back"
                & $restoreStep $step {
                    $params = @{
                        InterfaceIndex    = $index
                        DestinationPrefix = '0.0.0.0/0'
                        NextHop           = $gateway
                    }
                    New-NetRoute @params
                }
            }
        }
    }

    if ($Dns) {
        if ($State.DnsServers.Count) {
            & $restoreStep 'the DNS servers could not be set back' {
                $params = @{
                    InterfaceIndex  = $index
                    ServerAddresses = @($State.DnsServers)
                }
                Set-DnsClientServerAddress @params
            }
        }
        else {
            & $restoreStep 'automatic DNS could not be set back' {
                $params = @{
                    InterfaceIndex       = $index
                    ResetServerAddresses = $true
                }
                Set-DnsClientServerAddress @params
            }
        }
    }

    $failures
}

function Set-IPv4SettingsHC {
    # Returns the messages of the changes; nothing when already correct.
    # When a change fails, the previous IPv4 settings are restored and one
    # error says what failed and whether restoring worked
    param(
        [Parameter(Mandatory)]$Adapter,
        [Parameter(Mandatory)]$Settings,
        [Parameter(Mandatory)][string]$Label
    )
    $index = $Adapter.InterfaceIndex
    $state = Get-IPv4StateHC -Adapter $Adapter
    if (-not $state) { throw 'the card has no IPv4 settings' }
    $names = @($Settings.PSObject.Properties.Name)
    if ($Settings -is [System.Collections.IDictionary]) {
        $names = @($Settings.Keys)
    }
    $dnsChanged = $false
    $failedStep = $null

    try {
        if ($Settings.Dhcp -eq $true) {
            if (-not $state.Dhcp) {
                Write-Verbose "Network card $($Label): enable DHCP"
                $failedStep = 'DHCP could not be enabled'
                if ($state.Addresses.Count) {
                    $params = @{
                        InterfaceIndex = $index
                        AddressFamily  = 'IPv4'
                        Confirm        = $false
                    }
                    Remove-NetIPAddress @params
                }
                Remove-IPv4DefaultRouteHC -Adapter $Adapter
                $params = @{
                    InterfaceIndex = $index
                    AddressFamily  = 'IPv4'
                    Dhcp           = 'Enabled'
                }
                Set-NetIPInterface @params
                "Network card $Label now gets its IPv4 address from DHCP"
            }
            # Dhcp true means fully automatic: hand-set DNS servers go too,
            # unless DNSServers says what they must be
            if (
                $names -notcontains 'DNSServers' -and
                $state.DnsServers.Count
            ) {
                Write-Verbose "Network card $($Label): set automatic DNS"
                $failedStep = 'automatic DNS could not be set'
                $dnsChanged = $true
                $params = @{
                    InterfaceIndex       = $index
                    ResetServerAddresses = $true
                }
                Set-DnsClientServerAddress @params
                "Network card $Label now gets its DNS servers from DHCP"
            }
        }
        else {
            $address = [string]$Settings.IPAddress
            $prefix = [int]$Settings.PrefixLength
            $gateway = [string]$Settings.DefaultGateway
            # An on-link default route has no gateway to compare
            $currentGateway = @(Get-IPv4GatewayHC -State $state) -join ','
            $isCorrect = (
                -not $state.Dhcp -and
                $state.Addresses.Count -eq 1 -and
                $state.Addresses[0].IPAddress -eq $address -and
                [int]$state.Addresses[0].PrefixLength -eq $prefix -and
                $currentGateway -eq $gateway
            )
            if (-not $isCorrect) {
                Write-Verbose (
                    "Network card $($Label): set static address " +
                    "$address/$prefix"
                )
                $failedStep = (
                    "the static address $address/$prefix could not be set"
                )
                if ($state.Dhcp) {
                    $params = @{
                        InterfaceIndex = $index
                        AddressFamily  = 'IPv4'
                        Dhcp           = 'Disabled'
                    }
                    Set-NetIPInterface @params
                }
                # Read again: turning DHCP off can already remove its address
                $current = Get-IPv4StateHC -Adapter $Adapter
                if ($current.Addresses.Count) {
                    $params = @{
                        InterfaceIndex = $index
                        AddressFamily  = 'IPv4'
                        Confirm        = $false
                    }
                    Remove-NetIPAddress @params
                }
                Remove-IPv4DefaultRouteHC -Adapter $Adapter
                $newAddress = @{
                    InterfaceIndex = $index
                    AddressFamily  = 'IPv4'
                    IPAddress      = $address
                    PrefixLength   = $prefix
                }
                if ($gateway) { $newAddress.DefaultGateway = $gateway }
                $null = New-NetIPAddress @newAddress
                $text = (
                    "Network card $Label now has the static IPv4 address " +
                    "$address/$prefix"
                )
                if ($gateway) { $text += " with default gateway $gateway" }
                $text
            }
        }

        if (-not $dnsChanged -and $names -contains 'DNSServers') {
            $servers = @($Settings.DNSServers | Where-Object { $_ })
            if (($servers -join ',') -ne ($state.DnsServers -join ',')) {
                $dnsChanged = $true
                if ($servers.Count) {
                    Write-Verbose (
                        "Network card $($Label): set DNS servers " +
                        "$($servers -join ', ')"
                    )
                    $failedStep = (
                        "the DNS servers $($servers -join ', ') " +
                        'could not be set'
                    )
                    $params = @{
                        InterfaceIndex  = $index
                        ServerAddresses = $servers
                    }
                    Set-DnsClientServerAddress @params
                    (
                        "Network card $Label now uses the DNS servers " +
                        "$($servers -join ', ')"
                    )
                }
                else {
                    Write-Verbose "Network card $($Label): set automatic DNS"
                    $failedStep = 'automatic DNS could not be set'
                    $params = @{
                        InterfaceIndex       = $index
                        ResetServerAddresses = $true
                    }
                    Set-DnsClientServerAddress @params
                    (
                        "Network card $Label now gets its DNS servers " +
                        'automatically'
                    )
                }
            }
        }
    }
    catch {
        if (-not $failedStep) {
            throw
        }
        $reason = $_.Exception.Message
        Write-Verbose "Network card $($Label): $failedStep"
        $restoreParams = @{
            Adapter = $Adapter
            State   = $state
            Dns     = $dnsChanged
        }
        $restoreFailures = @(
            Restore-IPv4StateHC @restoreParams
        )
        if ($restoreFailures.Count) {
            throw (
                "${failedStep}: $reason; restoring the previous settings " +
                "failed too: $($restoreFailures -join '; ')"
            )
        }
        throw (
            "${failedStep}: $reason; " +
            'the previous IPv4 settings were restored'
        )
    }
}

function ConvertTo-IPv4AddressNumberHC {
    param([Parameter(Mandatory)][string]$Address)

    $bytes = ([Net.IPAddress]::Parse($Address)).GetAddressBytes()
    [int64]$bytes[0] * 16777216 + [int64]$bytes[1] * 65536 +
    [int64]$bytes[2] * 256 + [int64]$bytes[3]
}

function Get-IPv4GatewayHC {
    # The next hop of the default route, without an on-link route
    param([Parameter(Mandatory)]$State)

    @(
        $State.Routes |
        ForEach-Object { [string]$_.NextHop } |
        Where-Object { $_ -and $_ -ne '0.0.0.0' }
    )
}

function Select-PrimaryIPv4AddressHC {
    # Get-NetIPAddress has no fixed order: the address that the default
    # gateway can be reached from is the one worth exporting
    param([Parameter(Mandatory)]$State)

    $addresses = @($State.Addresses)
    $gateway = @(Get-IPv4GatewayHC -State $State)

    if ($gateway.Count) {
        $gatewayNumber = ConvertTo-IPv4AddressNumberHC $gateway[0]
        foreach ($address in $addresses) {
            $prefix = [int]$address.PrefixLength
            $mask = ([int64]4294967295 -shl (32 - $prefix)) -band 4294967295
            if (
                (($gatewayNumber -band $mask) -eq
                ((ConvertTo-IPv4AddressNumberHC $address.IPAddress) -band $mask))
            ) {
                return $address
            }
        }
    }

    $addresses[0]
}

function Get-IPv4SettingsHC {
    # IPSettings to export for a card, or $null without IPv4 or without
    # anything to restore
    param(
        [Parameter(Mandatory)]$Adapter,
        # Read by Get-IPv4StateHC
        [Parameter(Mandatory)][AllowNull()]$State
    )
    if (-not $State) {
        return $null
    }
    # Neither DHCP nor an address, such as a card that was never set up:
    # restoring that is not possible, so the restore leaves the card alone
    if (-not $State.Dhcp -and -not $State.Addresses.Count) {
        return $null
    }
    $settings = [ordered]@{}
    if ($state.Dhcp) {
        $settings.Dhcp = $true
    }
    else {
        $primary = Select-PrimaryIPv4AddressHC -State $State
        # A placeholder, so restoring on several PCs never gives them all the
        # same address; the exported address is shown when asking for it
        $cardName = [string]$Adapter.Name -replace '[{}\r\n]', ''
        $settings.IPAddress = (
            "{{ipv4:IP address of network card '$cardName' " +
            "(was $($primary.IPAddress))}}"
        )
        $settings.PrefixLength = [int]$primary.PrefixLength
        $gateway = @(Get-IPv4GatewayHC -State $State)
        if ($gateway.Count) { $settings.DefaultGateway = $gateway[0] }
    }
    if ($state.DnsServers.Count) {
        $settings.DNSServers = @($state.DnsServers)
    }
    $settings
}
#endregion

$exportData = $null
$messages = New-Object 'System.Collections.Generic.List[string]'
$errors = New-Object 'System.Collections.Generic.List[string]'
if ($Action -eq 'Import' -and (Test-EmptySectionHC $Data)) {
    Write-Verbose 'Import Network cards: empty section, nothing to do'
    return New-SectionResultHC -Messages 'Nothing to do'
}

$netAdapters = @(Get-NetAdapter)
# A computer without a connected network has no connection profiles
$netConnectionProfiles = @(
    Get-NetConnectionProfile -ErrorAction SilentlyContinue
)
$dnsClients = @(Get-DnsClient)
Write-Verbose "Found $($netAdapters.Count) network card(s)"

# Look up the DNS client and connection profiles of a card by its index
$dnsClientByIndex = @{}
foreach ($dnsClient in $dnsClients) {
    $dnsClientByIndex[[int]$dnsClient.InterfaceIndex] = $dnsClient
}
$profilesByIndex = @{}
foreach ($connectionProfile in $netConnectionProfiles) {
    $index = [int]$connectionProfile.InterfaceIndex
    if (-not $profilesByIndex.ContainsKey($index)) {
        $profilesByIndex[$index] = (
            [System.Collections.Generic.List[object]]::new()
        )
    }
    $profilesByIndex[$index].Add($connectionProfile)
}

if ($Action -eq 'Export') {
    #region Capture section
    Write-Verbose 'Export Network cards'
    $cardsToExport = foreach ($adapter in $netAdapters) {
        Write-Verbose "Network card '$($adapter.Name)': export"
        $index = [int]$adapter.InterfaceIndex
        # The category is an enum; a card without a connection profile,
        # such as a disconnected one, has none and exports '' (unchanged)
        $networkCategory = ''
        # DomainAuthenticated is set by Windows and cannot be set back
        foreach ($connectionProfile in @($profilesByIndex[$index])) {
            if (
                $null -ne $connectionProfile.NetworkCategory -and
                [string]$connectionProfile.NetworkCategory -ne
                'DomainAuthenticated'
            ) {
                $networkCategory = [String]$connectionProfile.NetworkCategory
                break
            }
        }
        $dnsSuffix = $dnsClientByIndex[$index].ConnectionSpecificSuffix
        $change = [ordered]@{
            NewName         = $adapter.Name
            NetworkCategory = $networkCategory
            DnsSuffix       = $dnsSuffix
        }
        if ($dnsClientByIndex.ContainsKey($index)) {
            $dnsClient = $dnsClientByIndex[$index]
            $change.RegisterInDns = [bool](
                $dnsClient.RegisterThisConnectionsAddress
            )
            $change.UseDnsSuffixWhenRegistering = [bool](
                $dnsClient.UseSuffixWhenRegistering
            )
        }
        $state = Get-IPv4StateHC -Adapter $adapter
        $ipSettings = Get-IPv4SettingsHC -Adapter $adapter -State $state
        if ($ipSettings) {
            $change.IPSettings = $ipSettings
            if ($ipSettings.IPAddress) {
                $addresses = @($state.Addresses)
                $primaryAddress = (
                    Select-PrimaryIPv4AddressHC -State $state
                ).IPAddress
                $messages.Add(
                    "Network card '$($adapter.Name)' has the static IPv4 " +
                    "address $primaryAddress; it was exported as " +
                    'a placeholder, so the restore asks for the address'
                )
                if ($addresses.Count -gt 1) {
                    $messages.Add(
                        "Network card '$($adapter.Name)' has " +
                        "$($addresses.Count) IPv4 addresses; only " +
                        "$primaryAddress was exported"
                    )
                }
            }
        }
        $change.NetBios = Get-NetBiosSettingHC -Adapter $adapter
        # The parameter is a wildcard pattern: [ ] * ? must match literally
        $bindingParams = @{
            InterfaceDescription = (
                [WildcardPattern]::Escape($adapter.InterfaceDescription)
            )
            ComponentID          = 'ms_tcpip6'
            ErrorAction          = 'SilentlyContinue'
        }
        $ipv6 = Get-NetAdapterBinding @bindingParams
        if ($ipv6) { $change.IPv6Enabled = [bool]$ipv6.Enabled }
        [ordered]@{
            FindBy = [ordered]@{
                Description = $adapter.InterfaceDescription
            }
            Change = $change
        }
    }
    $exportData = @($cardsToExport)
    if (-not $exportData.Count) {
        Write-Verbose 'No network cards found'
        $messages.Add(
            'No network cards found; see Shared\Examples\NetworkCards.json ' +
            'to add one'
        )
    }
    #endregion

    $messages.Insert(0, 'Exported Network cards')
}
else {
    #region Apply section
    Write-Verbose 'Import Network cards'
    foreach ($card in @($Data)) {
        $change = $card.Change
        $label = if ($change.NewName) {
            "'$($change.NewName)'"
        }
        elseif ($card.FindBy.Name) {
            "'$($card.FindBy.Name)'"
        }
        elseif ($card.FindBy.OnlyCard -eq $true) {
            '(the only physical card)'
        }
        elseif ($card.FindBy.OnlyCard) {
            "(the only $($card.FindBy.OnlyCard) card)"
        }
        else {
            "with description '$($card.FindBy.Description)'"
        }
        try {
            Write-Verbose "Network card $($label): find and configure"
            $adapter = Find-CardHC -FindBy $card.FindBy
            $changes = 0

            #region Rename network card
            if ($change.NewName -and $adapter.Name -ne $change.NewName) {
                Write-Verbose "Network card $($label): rename"
                Rename-NetAdapter -InputObject $adapter -NewName $change.NewName
                $messages.Add(
                    'Renamed network card ' +
                    "'$($adapter.InterfaceDescription)' from " +
                    "'$($adapter.Name)' to '$($change.NewName)'"
                )
                $changes++
                # Later entries find cards by the names they have now
                try { $netAdapters = @(Get-NetAdapter) }
                catch {
                    Write-Verbose "The network cards could not be read again: $_"
                }
            }
            #endregion

            #region Set DNS suffix
            # An empty string clears it and null leaves it unchanged
            $dnsClient = $dnsClientByIndex[[int]$adapter.InterfaceIndex]
            if (
                $null -ne $change.DnsSuffix -and
                [string]$dnsClient.ConnectionSpecificSuffix -ne
                $change.DnsSuffix
            ) {
                Write-Verbose "Network card $($label): set DNS suffix"
                $dnsClientParams = @{
                    InterfaceIndex           = $adapter.InterfaceIndex
                    ConnectionSpecificSuffix = $change.DnsSuffix
                }
                Set-DnsClient @dnsClientParams
                $messages.Add(
                    "Changed DNS suffix of network card $label from " +
                    "'$($dnsClient.ConnectionSpecificSuffix)' to " +
                    "'$($change.DnsSuffix)'"
                )
                $changes++
            }
            #endregion

            #region Set DNS registration
            $registration = @(
                @{
                    Name      = 'RegisterInDns'
                    Parameter = 'RegisterThisConnectionsAddress'
                    Text      = "Register this connection's addresses in DNS"
                }
                @{
                    Name      = 'UseDnsSuffixWhenRegistering'
                    Parameter = 'UseSuffixWhenRegistering'
                    Text      = (
                        "Use this connection's DNS suffix in DNS registration"
                    )
                }
            )
            foreach ($setting in $registration) {
                $wanted = $change.($setting.Name)
                if (
                    $null -ne $wanted -and
                    [bool]$dnsClient.($setting.Parameter) -ne $wanted
                ) {
                    Write-Verbose "Network card $($label): $($setting.Name)"
                    $dnsClientParams = @{
                        InterfaceIndex = $adapter.InterfaceIndex
                    }
                    $dnsClientParams[$setting.Parameter] = [bool]$wanted
                    Set-DnsClient @dnsClientParams
                    $messages.Add(
                        $(if ($wanted) { 'Turned on' } else { 'Turned off' }) +
                        " '$($setting.Text)' for network card $label"
                    )
                    $changes++
                }
            }
            #endregion

            #region Set network category
            if ($change.NetworkCategory -eq 'DomainAuthenticated') {
                # Only Windows sets this category, Set-NetConnectionProfile
                # refuses it
                Write-Verbose (
                    "Network card $($label): skip network category " +
                    'DomainAuthenticated'
                )
                $messages.Add(
                    "Network card ${label}: the network category " +
                    "'DomainAuthenticated' cannot be set and was skipped"
                )
                $changes++
            }
            elseif ($change.NetworkCategory) {
                $adapterProfiles = @(
                    $profilesByIndex[[int]$adapter.InterfaceIndex] |
                    Where-Object { $_ }
                )
                if (-not $adapterProfiles.Count) {
                    # Windows only has a network category for a connected
                    # network
                    Write-Verbose (
                        "Network card $($label): no connection, " +
                        'skip network category'
                    )
                    $messages.Add(
                        "Network card $label has no network connection, " +
                        "its network category '$($change.NetworkCategory)' " +
                        'was not set'
                    )
                    $changes++
                }
                $profilesToChange = @(
                    $adapterProfiles | Where-Object {
                        $_.NetworkCategory -ne $change.NetworkCategory
                    }
                )
                foreach ($categoryProfile in $profilesToChange) {
                    Write-Verbose (
                        "Network card $($label): set network category"
                    )
                    $profileParams = @{
                        InterfaceIndex  = $categoryProfile.InterfaceIndex
                        NetworkCategory = $change.NetworkCategory
                    }
                    Set-NetConnectionProfile @profileParams
                    $messages.Add(
                        'Changed network category of network card ' +
                        "$label from '$($categoryProfile.NetworkCategory)' " +
                        "to '$($change.NetworkCategory)'"
                    )
                    $changes++
                }
            }
            #endregion

            #region Set IPv4 settings
            if ($null -ne $change.IPSettings) {
                $ipParams = @{
                    Adapter  = $adapter
                    Settings = $change.IPSettings
                    Label    = $label
                }
                foreach ($message in @(Set-IPv4SettingsHC @ipParams)) {
                    $messages.Add($message)
                    $changes++
                }
            }
            #endregion

            #region Set NetBIOS over TCP/IP
            if ($change.NetBios) {
                $old = Get-NetBiosSettingHC -Adapter $adapter
                if ($old -ne $change.NetBios) {
                    Write-Verbose "Network card $($label): set NetBIOS"
                    $netBiosParams = @{
                        Adapter = $adapter
                        Setting = $change.NetBios
                    }
                    Set-NetBiosSettingHC @netBiosParams
                    $messages.Add(
                        "Changed NetBIOS over TCP/IP of network card $label " +
                        "from '$old' to '$($change.NetBios)'"
                    )
                    $changes++
                }
            }
            #endregion

            #region Enable or disable IPv6
            if ($null -ne $change.IPv6Enabled) {
                $bindingParams = @{
                    InterfaceDescription = (
                        [WildcardPattern]::Escape($adapter.InterfaceDescription)
                    )
                    ComponentID          = 'ms_tcpip6'
                }
                $binding = Get-NetAdapterBinding @bindingParams
                if ([bool]$binding.Enabled -ne $change.IPv6Enabled) {
                    Write-Verbose "Network card $($label): set IPv6"
                    if ($change.IPv6Enabled) {
                        Enable-NetAdapterBinding @bindingParams
                        $messages.Add("Enabled IPv6 on network card $label")
                    }
                    else {
                        Disable-NetAdapterBinding @bindingParams
                        $messages.Add("Disabled IPv6 on network card $label")
                    }
                    $changes++
                }
            }
            #endregion

            if (-not $changes) {
                Write-Verbose "Network card $($label): already correct"
                $messages.Add("Network card $label is already correct")
            }
        }
        catch {
            Write-Verbose "Network card $($label): failed"
            $errors.Add(
                "Failed to configure network card ${label}: " +
                "$($_.Exception.Message)"
            )
        }
    }
    #endregion
}

Write-Verbose (
    "Network cards: $(@($messages).Count) message(s), " +
    "$(@($errors).Count) error(s)"
)
$resultParams = @{
    Data     = $exportData
    Messages = $messages
    Errors   = $errors
}
New-SectionResultHC @resultParams