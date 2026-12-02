#Requires -Version 5.1
<#
.SYNOPSIS
    Select and restore a version-3 configuration.
.DESCRIPTION
    The configuration is checked first; when it has problems, nothing is
    changed. When Settings.RunElevated is true and the session is not
    elevated, the restore restarts in a window that asks for administrator
    rights (UAC).
.PARAMETER ConfigurationFile
    Optional configuration file. Without it, show the configuration picker.
.PARAMETER ConfigurationsFolder
    Folder to list, defaulting to Configurations under the USB root.
.PARAMETER StartScript
    Main execution script. Defaults to the bundled Invoke scripts script.
.PARAMETER SkipConfirmation
    Restore without asking for confirmation first. The old name -Confirm
    still works, for existing shortcuts.
.PARAMETER Items
    Restore only these sections. Omit to restore all sections in the
    configuration.
.PARAMETER RebootComputer
    Override the saved restart setting for this run only.
.PARAMETER RestartDelaySeconds
    Override the saved restart countdown (0 to 600 seconds) for this run
    only.
.PARAMETER OpenReportInBrowser
    Override the saved report-opening setting for this run only.
.PARAMETER AnswerFile
    JSON answers keyed by complete placeholders. Missing answers are prompted
    for unless Unattended is set. Relative paths use the USB root.
.PARAMETER AnswerPipe
    The named pipe on which the wizard serves the answers of its questions
    page. When they cannot be received, the restore asks for them.
.PARAMETER SkipSoftwareInstall
    The Software.Install entries not to run, by their position from 0, such
    as the ones unchecked in the wizard.
.PARAMETER Unattended
    Skip confirmation, fail on missing answers, do not open the report
    browser, and fail without administrator rights instead of requesting
    UAC. Requires an explicit ConfigurationFile.
.NOTES
    The exit code is 0 when every section succeeded and 1 when a section
    failed or the restore could not start. Dot-sourced, the script sets
    $LASTEXITCODE instead of closing the session.
#>
[CmdletBinding()]
param(
    [string]$ConfigurationFile,
    [string]$ConfigurationsFolder,
    [string]$StartScript = "$PSScriptRoot\Invoke scripts.ps1",
    [Alias('Confirm')]
    [switch]$SkipConfirmation,
    [string[]]$Items,
    [bool]$RebootComputer,
    [ValidateRange(0, 600)]
    [int]$RestartDelaySeconds,
    [bool]$OpenReportInBrowser,
    [string]$AnswerFile,
    [string]$AnswerPipe,
    [int[]]$SkipSoftwareInstall,
    [switch]$Unattended
)
$isDotSourced = $MyInvocation.InvocationName -eq '.'
Import-Module "$PSScriptRoot\..\Common\Configuration.psm1" -Force
. "$PSScriptRoot\..\Common\Section.ps1"
. "$PSScriptRoot\..\Common\RestoreInput.ps1"

function Invoke-ScriptHC {
    param([string]$Path, [hashtable]$Arguments)
    & $Path @Arguments
}

function Set-ExitCodeHC {
    param([int]$Code)
    $global:LASTEXITCODE = $Code
    # Dot-sourcing must not close the session of the caller
    if (-not $isDotSourced) { exit $Code }
}

$rootFolder = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not (Test-Path -LiteralPath $StartScript -PathType Leaf)) {
    throw "Start script '$StartScript' not found"
}

#region Select a configuration
if (-not $ConfigurationFile) {
    if ($Unattended) {
        throw (
            'Unattended restore requires ConfigurationFile; the ' +
            'configuration picker will not be shown.'
        )
    }
    if (-not $ConfigurationsFolder) {
        $ConfigurationsFolder = Join-Path $rootFolder 'Configurations'
    }
    Write-Verbose "List configurations in '$ConfigurationsFolder'"
    $entries = @(Get-ConfigurationEntriesHC -Folder $ConfigurationsFolder)
    if (-not $entries.Count) {
        throw "No configurations found in '$ConfigurationsFolder'"
    }
    $selected = $entries |
    Out-GridView -Title 'Select a configuration to restore' -OutputMode Single
    if (-not $selected) {
        Write-Verbose 'No configuration selected, stop'
        return
    }
    $ConfigurationFile = $selected.Path
}
#endregion

if ($Unattended -and -not (Test-ElevatedHC)) {
    throw (
        'Unattended restore requires administrator rights. Start ' +
        'PowerShell as administrator first; UAC will not be requested.'
    )
}
$configurationPath = Resolve-RootPathHC $ConfigurationFile $rootFolder
Write-Verbose "Configuration '$configurationPath'"
if ($PSBoundParameters.ContainsKey('AnswerFile')) {
    if ([string]::IsNullOrWhiteSpace($AnswerFile)) {
        throw 'AnswerFile must not be empty.'
    }
    $AnswerFile = Resolve-RootPathHC $AnswerFile $rootFolder
    Write-Verbose "Answer file '$AnswerFile'"
}

#region Read and test the configuration
Write-Verbose 'Read and test the configuration'
$params = @{
    Path       = $configurationPath
    RootFolder = $rootFolder
    Items      = $Items
}
$configuration = Read-ConfigurationHC @params

# Placeholders are checked after the answers, in the restore itself
$problems = @(Test-ConfigurationBeforeInputHC $configuration $rootFolder)
if ($problems.Count) { throw ($problems -join [Environment]::NewLine) }
#endregion

if (
    -not $SkipConfirmation -and -not $Unattended -and
    (Read-Host "Restore '$configurationPath'? (y/n)") -ne 'y'
) {
    Write-Verbose 'Restore not confirmed, stop'
    return
}

#region Restart elevated when required
if (
    $configuration.Settings.RunElevated -and
    -not (Test-ElevatedHC)
) {
    Write-Verbose 'Administrator rights required, restart elevated'
    $command = "& {0} -ConfigurationFile {1} -StartScript {2} -SkipConfirmation" -f
        (ConvertTo-QuotedLiteralHC $PSCommandPath),
        (ConvertTo-QuotedLiteralHC $configurationPath),
        (ConvertTo-QuotedLiteralHC $StartScript)
    if ($null -ne $Items) {
        $itemArguments = (
            $Items | ForEach-Object { ConvertTo-QuotedLiteralHC $_ }
        ) -join ','
        $command += " -Items @($itemArguments)"
    }
    foreach ($setting in @('RebootComputer', 'OpenReportInBrowser')) {
        if ($PSBoundParameters.ContainsKey($setting)) {
            $value = $PSBoundParameters[$setting].ToString()
            $command += " -{0} `${1}" -f $setting, $value.ToLowerInvariant()
        }
    }
    if ($PSBoundParameters.ContainsKey('RestartDelaySeconds')) {
        $command += " -RestartDelaySeconds $RestartDelaySeconds"
    }
    if ($PSBoundParameters.ContainsKey('AnswerFile')) {
        $command += ' -AnswerFile ' + (ConvertTo-QuotedLiteralHC $AnswerFile)
    }
    if ($PSBoundParameters.ContainsKey('AnswerPipe')) {
        $command += ' -AnswerPipe ' + (ConvertTo-QuotedLiteralHC $AnswerPipe)
    }
    if ($SkipSoftwareInstall.Count) {
        $command += " -SkipSoftwareInstall @($($SkipSoftwareInstall -join ','))"
    }
    # An error in the elevated window would vanish with the window
    $command = (
        'try {{ {0} }} catch {{ ' +
        'Write-Host $_.Exception.Message -ForegroundColor Red; ' +
        "Read-Host 'The restore could not start. Press Enter to close'; " +
        'exit 1 }}; exit $LASTEXITCODE'
    ) -f $command
    $encodedCommand = [Convert]::ToBase64String(
        [Text.Encoding]::Unicode.GetBytes($command)
    )
    $params = @{
        FilePath     = 'powershell.exe'
        Verb         = 'RunAs'
        PassThru     = $true
        Wait         = $true
        ArgumentList = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-EncodedCommand', $encodedCommand
        )
    }
    $process = Start-Process @params
    if ($process -and $process.ExitCode) {
        Set-ExitCodeHC $process.ExitCode
    }
    return
}
#endregion

$arguments = @{
    Action            = 'RestoreSnapshot'
    ConfigurationFile = $configurationPath
}
if ($null -ne $Items) { $arguments.Items = $Items }
if ($PSBoundParameters.ContainsKey('AnswerFile')) {
    $arguments.AnswerFile = $AnswerFile
}
$settings = @(
    'RebootComputer', 'RestartDelaySeconds', 'OpenReportInBrowser',
    'AnswerPipe', 'SkipSoftwareInstall', 'Unattended'
)
foreach ($setting in $settings) {
    if ($PSBoundParameters.ContainsKey($setting)) {
        $arguments[$setting] = $PSBoundParameters[$setting]
    }
}
Write-Verbose "Start script '$StartScript'"
$result = Invoke-ScriptHC -Path $StartScript -Arguments $arguments
$result
if (@($result | Where-Object { $_ -and $_.Success -eq $false }).Count) {
    Set-ExitCodeHC 1
}