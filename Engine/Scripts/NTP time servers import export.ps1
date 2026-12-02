#Requires -Version 5.1
<#
.SYNOPSIS
    Export or import NTP time servers as a configuration section.
.DESCRIPTION
    Import configures the time service, restarts it and synchronizes the
    time, in that order. Each step depends on the previous one, so the first
    failure stops the import and is reported in Errors. Exit codes of w32tm
    are checked; a failing command is never reported as a success. Reliable
    true announces the computer as a time source for others (domain
    controllers and dedicated time servers); anything else keeps it off.
    Time server names must be host names or IP addresses, optionally
    followed by ',flags' such as ',0x9'; an invalid name is reported before
    anything is changed.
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
function Invoke-TimeServiceHC {
    param([Parameter(Mandatory)][string[]]$Arguments)
    # Windows PowerShell 5.1 turns output on the error stream of a program
    # into a stopping error when the preference is Stop; the exit code decides
    $ErrorActionPreference = 'Continue'
    Write-Verbose "Run 'w32tm $($Arguments -join ' ')'"
    $output = & w32tm @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw (
            "w32tm $($Arguments -join ' ') failed with exit code " +
            "${exitCode}: $($output -join [Environment]::NewLine)"
        )
    }
    $output
}

Function Get-TimeServerHC {
    # Reads the configured servers from the registry for every type: the
    # source reported by 'w32tm /query /source' is a domain controller or a
    # localized text such as 'Local CMOS Clock', not a configured server
    [CmdletBinding()]
    param()

    $key = 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters'
    $parameters = Get-ItemProperty -LiteralPath $key -ErrorAction Stop
    $servers = if ($parameters.Type -ne 'NT5DS') {
        "$($parameters.NtpServer)" -split '\s+' |
        Where-Object { $_ } |
        ForEach-Object { ($_ -split ',', 2)[0] }
    }
    $configKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Config'
    # Always reliable (4) is what w32tm /reliable:YES sets; 8 is automatic
    $announceFlags = try {
        (Get-ItemProperty -LiteralPath $configKey -Name AnnounceFlags `
            -ErrorAction Stop).AnnounceFlags
    }
    catch { $null }
    [pscustomobject]@{
        Type       = $parameters.Type
        TimeServer = @($servers)
        Reliable   = $null -ne $announceFlags -and
            (([int]$announceFlags -band 4) -ne 0)
    }
}

Function Test-TimeServerNameHC {
    # A host name or IP address, with optional ',flags' such as 'pool,0x9'.
    # Spaces and quotes would split or break the /manualpeerlist argument.
    param($Value)

    if ($Value -isnot [string]) { return $false }
    $parts = $Value -split ',', 2
    $address = $null
    $flags = '\A(?:0x[0-9A-Fa-f]{1,2}|\d{1,3})\z'
    (
        (Test-HostNameHC $parts[0]) -or
        ([Net.IPAddress]::TryParse($parts[0], [ref]$address) -and
        $parts[0] -notmatch '%')
    ) -and
    ($parts.Count -eq 1 -or $parts[1] -match $flags)
}

Function Set-SynchronizeTimeWithServerHC {
    Param (
        [Parameter(Mandatory)]
        [String[]]$ComputerName,
        [bool]$Reliable
    )

    $manualpeerlist = $ComputerName -join ' '

    # /reliable:NO: this computer only uses the time servers. YES would
    # announce it as a reliable time source for other computers, which
    # is meant for domain controllers and dedicated time servers
    $reliableFlag = if ($Reliable) { '/reliable:YES' } else { '/reliable:NO' }
    $arguments = @(
        '/config', "/manualpeerlist:$manualpeerlist",
        '/syncfromflags:manual', $reliableFlag, '/update'
    )
    $null = Invoke-TimeServiceHC -Arguments $arguments
}

Function Set-SynchronizeTimeWithDomainHC {
    Param (
        [bool]$Reliable
    )

    $reliableFlag = if ($Reliable) { '/reliable:YES' } else { '/reliable:NO' }
    $arguments = @(
        '/config', '/syncfromflags:domhier', $reliableFlag, '/update'
    )
    $null = Invoke-TimeServiceHC -Arguments $arguments
}
#endregion

$exportData = $null
$messages = New-Object 'System.Collections.Generic.List[string]'
$errors = New-Object 'System.Collections.Generic.List[string]'
if ($Action -eq 'Import' -and (Test-EmptySectionHC $Data)) {
    Write-Verbose 'Import NTP time servers: empty section, nothing to do'
    return New-SectionResultHC -Messages 'Nothing to do'
}

if ($Action -eq 'Export') {
    #region Capture section
    Write-Verbose 'Export NTP time servers'
    try {
        $timeServers = Get-TimeServerHC
        $exportData = [ordered]@{
            SyncTimeWithDomain = $timeServers.Type -eq 'NT5DS'
            TimeServerNames    = @(
                $timeServers.TimeServer |
                Where-Object { $_ } |
                ForEach-Object { $_.Trim() }
            )
            Reliable           = [bool]$timeServers.Reliable
        }
        $messages.Insert(0, 'Exported NTP time servers')
        if ($timeServers.Type -notin @('NT5DS', 'NTP')) {
            $messages.Add(
                "The time service type is '$($timeServers.Type)'; " +
                'a restore synchronizes with the exported time servers only'
            )
        }
    }
    catch {
        $errors.Add(
            'Failed to read the time service settings: ' +
            "$($_.Exception.Message)"
        )
    }
    #endregion
}
else {
    #region Apply section
    Write-Verbose 'Import NTP time servers'
    $step = 'configure the time service'
    # Only an explicit true announces this computer as a time source
    $reliable = $Data.Reliable -eq $true
    try {
        # Check the names before anything is changed
        $timeServerNames = @()
        if (-not $Data.SyncTimeWithDomain) {
            $timeServerNames = @(
                $Data.TimeServerNames |
                ForEach-Object { "$_".Trim() } |
                Where-Object { $_ }
            )
            if (-not $timeServerNames.Count) {
                throw (
                    'no time server names are configured and ' +
                    'SyncTimeWithDomain is not set'
                )
            }
            foreach ($timeServerName in $timeServerNames) {
                if (-not (Test-TimeServerNameHC $timeServerName)) {
                    throw (
                        "'$timeServerName' is not a valid time server name; " +
                        "use a host name or IP address, optionally followed " +
                        "by ',flags' such as ',0x9'"
                    )
                }
            }
        }

        # w32tm /config /update needs a running service, and on a PC outside
        # a domain it is often stopped until something triggers it
        $step = 'start the time service'
        if ((Get-Service -Name w32time -ErrorAction Stop).Status -ne 'Running') {
            Write-Verbose 'Start the time service'
            Start-Service -Name w32time -ErrorAction Stop
        }
        $step = 'configure the time service'

        if ($Data.SyncTimeWithDomain) {
            Write-Verbose 'Sync time with the domain'
            Set-SynchronizeTimeWithDomainHC -Reliable $reliable
            $messages.Add(
                'Configured the time service to synchronize with the domain'
            )
            if (@($Data.TimeServerNames | Where-Object { $_ }).Count) {
                $messages.Add('Custom time server names are disregarded')
            }
        }
        else {
            Write-Verbose "Sync time with servers '$timeServerNames'"
            Set-SynchronizeTimeWithServerHC -ComputerName $timeServerNames `
                -Reliable $reliable
            $messages.Add(
                'Configured the time service to synchronize with ' +
                "'$($timeServerNames -join ' ')'"
            )
        }

        $step = 'restart the time service'
        Write-Verbose 'Restart the time service'
        Restart-Service w32time -ErrorAction Stop

        $step = 'synchronize the time now (the settings were applied)'
        Write-Verbose 'Synchronize the time now'
        $null = Invoke-TimeServiceHC -Arguments '/resync'
        if ($Data.SyncTimeWithDomain) {
            $messages.Add('Time synchronized with the domain')
        }
        else {
            $messages.Add(
                'Time synchronized with custom time servers ' +
                "'$($timeServerNames -join ' ')'"
            )
        }
    }
    catch {
        $errors.Add("Failed to ${step}: $($_.Exception.Message)")
    }
    #endregion
}

$resultParams = @{
    Data     = $exportData
    Messages = $messages
    Errors   = $errors
}
New-SectionResultHC @resultParams