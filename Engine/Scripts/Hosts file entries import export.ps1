#Requires -Version 5.1
<#
.SYNOPSIS
    Export or import Hosts file entries as a configuration section.
.DESCRIPTION
    Each entry lists Hostnames for one IPAddress (IPv4 or IPv6). Import makes
    each host name point to that address in the Windows hosts file:
    - a name that already points to it is left alone;
    - a name that points to another address is moved, which is reported;
    - a missing name is added on a new line with the address.
    An entry with Action Remove removes its Hostnames from the hosts file.

    Comments, empty lines and all other entries are kept. The file is only
    written when something changed: the original is kept as hosts.bak and the
    DNS client cache is cleared. Each failed entry is reported in Errors and
    the remaining entries are still applied.

    Export writes every active line of the hosts file, one entry per address.
    A name under several addresses is exported once, for the first address,
    and lines that an import rejects are left out and reported.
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
function Get-HostsFilePathHC {
    Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
}

function ConvertFrom-HostsLineHC {
    # An active line as address, names and comment; $null for other lines
    param(
        [string]$Line
    )

    $text = $Line
    $comment = ''
    $hash = $Line.IndexOf('#')

    if ($hash -ge 0) {
        $text = $Line.Substring(0, $hash)
        $comment = $Line.Substring($hash)
    }

    $parts = @($text.Trim() -split '\s+' | Where-Object { $_ })

    if ($parts.Count -lt 2) {
        return $null
    }

    [pscustomobject]@{
        IPAddress = $parts[0]
        Hostnames = [System.Collections.Generic.List[string]]@(
            $parts[1..($parts.Count - 1)]
        )
        Comment   = $comment
        Text      = $Line
        Modified  = $false
    }
}

function ConvertTo-HostsLineHC {
    param(
        [Parameter(Mandatory)]$Entry
    )

    $line = "$($Entry.IPAddress)`t$($Entry.Hostnames -join ' ')"

    if ($Entry.Comment) {
        $line += " $($Entry.Comment)"
    }

    $line
}

function Get-HostsAddressKeyHC {
    # Only IPv6 can be written in several ways ('::1', '0:0:0:0:0:0:0:1'):
    # compare the normalised form. An IPv4 address stays as written, because a
    # short form like '10.1' is not accepted elsewhere
    param([string]$Address)

    $parsed = $null
    if (
        [Net.IPAddress]::TryParse($Address, [ref]$parsed) -and
        $parsed.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetworkV6
    ) {
        return $parsed.ToString()
    }

    $Address
}

function Get-HostsFileEncodingHC {
    # The encoding the hosts file has now, so it is written back the same
    # way: a byte order mark decides, then valid UTF-8 without one, otherwise
    # the Windows code page (hosts files are often ANSI)
    param([Parameter(Mandatory)][string]$Path)

    $bytes = [IO.File]::ReadAllBytes($Path)

    if (
        $bytes.Length -ge 3 -and
        $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    ) {
        return New-Object System.Text.UTF8Encoding $true
    }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return [Text.Encoding]::Unicode
    }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        return [Text.Encoding]::BigEndianUnicode
    }

    try {
        $strictUtf8 = New-Object System.Text.UTF8Encoding $false, $true
        $null = $strictUtf8.GetString($bytes)
        New-Object System.Text.UTF8Encoding $false
    }
    catch {
        $textInfo = [Globalization.CultureInfo]::CurrentCulture.TextInfo
        [Text.Encoding]::GetEncoding($textInfo.ANSICodePage)
    }
}

function Write-HostsFileHC {
    # Write next to the hosts file, then swap it in and keep hosts.bak
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines,
        [Text.Encoding]$Encoding = (New-Object System.Text.UTF8Encoding $false)
    )

    $temporary = "$Path.computer-snapshot.tmp"
    $encoding = $Encoding
    $info = New-Object IO.FileInfo $Path
    # File.Replace cannot replace a read-only file: lift the flag for the
    # swap and put it back
    $wasReadOnly = $info.Exists -and $info.IsReadOnly

    try {
        [IO.File]::WriteAllLines($temporary, $Lines, $encoding)

        if ($wasReadOnly) { $info.IsReadOnly = $false }

        if ([IO.File]::Exists($Path)) {
            Write-Verbose "Replace hosts file '$Path' (backup '$Path.bak')"
            [IO.File]::Replace($temporary, $Path, "$Path.bak")
        }
        else {
            Write-Verbose "Create hosts file '$Path'"
            [IO.File]::Move($temporary, $Path)
        }
    }
    finally {
        # Only left behind when the swap failed
        if ([IO.File]::Exists($temporary)) {
            [IO.File]::Delete($temporary)
        }
        if ($wasReadOnly -and [IO.File]::Exists($Path)) {
            [IO.File]::SetAttributes(
                $Path,
                [IO.File]::GetAttributes($Path) -bor [IO.FileAttributes]::ReadOnly
            )
        }
    }
}
#endregion

$exportData = $null
$messages = New-Object 'System.Collections.Generic.List[string]'
$errors = New-Object 'System.Collections.Generic.List[string]'

if ($Action -eq 'Import' -and (Test-EmptySectionHC $Data)) {
    Write-Verbose 'Import hosts file entries: empty section, nothing to do'
    return New-SectionResultHC -Messages 'Nothing to do'
}

$hostsPath = Get-HostsFilePathHC
Write-Verbose "Read hosts file '$hostsPath'"

# One item per line: an active entry object, or the line as text
$lines = [System.Collections.Generic.List[object]]::new()
$hostsEncoding = New-Object System.Text.UTF8Encoding $false

if ([IO.File]::Exists($hostsPath)) {
    $hostsEncoding = Get-HostsFileEncodingHC -Path $hostsPath
    Write-Verbose "Hosts file encoding '$($hostsEncoding.WebName)'"

    foreach ($line in [IO.File]::ReadAllLines($hostsPath, $hostsEncoding)) {
        $entry = ConvertFrom-HostsLineHC -Line $line

        if ($entry) {
            $lines.Add($entry)
        }
        else {
            $lines.Add($line)
        }
    }
}
else {
    Write-Verbose 'Hosts file not found, start with an empty file'
}

if ($Action -eq 'Export') {
    #region Capture section
    Write-Verbose 'Export hosts file entries'
    $byAddress = [ordered]@{}
    # A name can only be in one entry, like the validation of the section
    # requires, and every entry must be one that an import accepts
    $exportedNames = @{}

    foreach ($entry in @($lines | Where-Object { $_ -isnot [string] })) {
        if (-not (Test-HostsIPAddressHC $entry.IPAddress)) {
            $messages.Add(
                "Hosts file line for '$($entry.IPAddress)' was not " +
                'exported: it is not an IPv4 or IPv6 address that the ' +
                'import accepts'
            )
            continue
        }

        foreach ($name in $entry.Hostnames) {
            if (-not (Test-HostNameHC $name)) {
                $messages.Add(
                    "Host name '$name' for $($entry.IPAddress) was not " +
                    'exported: it is not a valid host name'
                )
                continue
            }

            if ($exportedNames.ContainsKey($name.ToLowerInvariant())) {
                $first = $exportedNames[$name.ToLowerInvariant()]
                if (
                    (Get-HostsAddressKeyHC $first) -ne
                    (Get-HostsAddressKeyHC $entry.IPAddress)
                ) {
                    $messages.Add(
                        "Host name '$name' also points to " +
                        "$($entry.IPAddress); only $first was exported"
                    )
                }
                continue
            }

            $exportedNames[$name.ToLowerInvariant()] = $entry.IPAddress

            $addressKey = Get-HostsAddressKeyHC $entry.IPAddress
            if (-not $byAddress.Contains($addressKey)) {
                $byAddress[$addressKey] = @{
                    IPAddress = $entry.IPAddress
                    Hostnames = [System.Collections.Generic.List[string]]::new()
                }
            }

            $byAddress[$addressKey].Hostnames.Add($name)
        }
    }

    $exportData = @(
        foreach ($address in $byAddress.Values) {
            [ordered]@{
                IPAddress = $address.IPAddress
                Hostnames = @($address.Hostnames)
            }
        }
    )
    #endregion

    $messages.Insert(
        0, "Exported $($exportData.Count) hosts file address(es)"
    )
}
else {
    #region Apply section
    Write-Verbose 'Import hosts file entries'
    $changed = $false

    foreach ($item in @($Data | Where-Object { $null -ne $_ })) {
        $seenNames = [System.Collections.Generic.HashSet[string]]::new(
            [StringComparer]::OrdinalIgnoreCase
        )
        $names = @(
            $item.Hostnames | Where-Object { $_ } |
            Where-Object { $seenNames.Add([string]$_) }
        )
        $itemAddress = Get-HostsAddressKeyHC ([string]$item.IPAddress)
        $isRemove = $item.Action -eq 'Remove'
        $label = if ($isRemove) {
            "host name(s) '$($names -join "', '")'"
        }
        else {
            "'$($item.IPAddress)'"
        }

        Write-Verbose "Hosts file entry ${label}"

        try {
            if (-not $names.Count) {
                throw 'Hostnames is empty'
            }

            foreach ($name in $names) {
                if (-not (Test-HostNameHC $name)) {
                    throw "'$name' is not a valid host name"
                }
            }

            if (
                -not $isRemove -and
                -not (Test-HostsIPAddressHC $item.IPAddress)
            ) {
                throw (
                    "'$($item.IPAddress)' is not an IPv4 or IPv6 address"
                )
            }

            $missing = [System.Collections.Generic.List[string]]::new()
            # New entries are only added after this loop
            $entries = @($lines | Where-Object { $_ -isnot [string] })

            foreach ($name in $names) {
                $found = $false

                foreach ($entry in $entries) {
                    $match = @(
                        $entry.Hostnames | Where-Object { $_ -eq $name }
                    )

                    if (-not $match.Count) {
                        continue
                    }

                    if (
                        -not $isRemove -and
                        (Get-HostsAddressKeyHC $entry.IPAddress) -eq
                        $itemAddress
                    ) {
                        $found = $true
                        continue
                    }

                    foreach ($existing in $match) {
                        $null = $entry.Hostnames.Remove($existing)
                    }

                    $entry.Modified = $true
                    $changed = $true

                    if ($isRemove) {
                        $messages.Add(
                            "Removed host name '$name' (pointed to " +
                            "$($entry.IPAddress)) from the hosts file"
                        )
                        $found = $true
                    }
                    else {
                        $messages.Add(
                            "Host name '$name' pointed to " +
                            "$($entry.IPAddress); it now points to " +
                            "$($item.IPAddress)"
                        )
                    }
                }

                if ($isRemove -and -not $found) {
                    $messages.Add(
                        "Host name '$name' is not in the hosts file, " +
                        'nothing to remove'
                    )
                }
                elseif (-not $isRemove -and -not $found) {
                    $missing.Add($name)
                }
                elseif (-not $isRemove) {
                    $messages.Add(
                        "Host name '$name' already points to " +
                        "$($item.IPAddress)"
                    )
                }
            }

            if ($missing.Count) {
                Write-Verbose "Add $($missing.Count) missing host name(s)"

                $newEntry = [pscustomobject]@{
                    IPAddress = [string]$item.IPAddress
                    Hostnames = $missing
                    Comment   = ''
                    Text      = ''
                    Modified  = $true
                }
                $lines.Add($newEntry)
                $changed = $true

                foreach ($name in $missing) {
                    $moved = "Host name '$name' pointed to *"

                    if (-not ($messages -like $moved)) {
                        $messages.Add(
                            "Added host name '$name' for $($item.IPAddress)"
                        )
                    }
                }
            }
        }
        catch {
            $errors.Add(
                "Failed to apply hosts file entry ${label}: " +
                "$($_.Exception.Message)"
            )
        }
    }

    if ($changed) {
        try {
            # Unchanged lines are kept as they were; a line whose names were
            # all moved or removed is dropped
            $text = @(
                foreach ($line in $lines) {
                    if ($line -is [string]) {
                        $line
                    }
                    elseif (-not $line.Modified) {
                        $line.Text
                    }
                    elseif ($line.Hostnames.Count) {
                        ConvertTo-HostsLineHC -Entry $line
                    }
                }
            )

            Write-HostsFileHC -Path $hostsPath -Lines $text -Encoding $hostsEncoding
        }
        catch {
            $errors.Add(
                "Failed to write the hosts file '$hostsPath': " +
                "$($_.Exception.Message)"
            )
            $changed = $false
        }

        if ($changed) {
            try {
                Write-Verbose 'Clear DNS client cache'
                Clear-DnsClientCache
            }
            catch {
                # The file is written; only programs with a cached answer
                # keep the old one for a while
                $messages.Add(
                    'The hosts file was written, but the DNS client cache ' +
                    "could not be cleared: $($_.Exception.Message)"
                )
            }
        }
    }
    else {
        Write-Verbose 'Hosts file unchanged, not written'
    }
    #endregion
}

$resultParams = @{
    Data     = $exportData
    Messages = $messages
    Errors   = $errors
}
New-SectionResultHC @resultParams
