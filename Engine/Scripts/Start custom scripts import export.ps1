#Requires -Version 5.1

<#
.SYNOPSIS
    Export or import Start custom scripts as a configuration section.
.DESCRIPTION
    Export returns an empty list: custom scripts cannot be read from a
    computer.

    Import runs each PowerShell script in the list, relative to the USB root
    unless it is a full path, with Arguments as named parameters. A script
    runs in its own runspace, which shares the console, so a prompt still
    works. It starts in the USB root folder, so its relative paths start
    there, and nothing it changes (location, variables) reaches the restore.
    A script that runs longer than TimeoutMinutes (default 60) is stopped
    and fails, so a script waiting for input cannot block the restore; one
    that cannot be stopped is reported and left running. Scripts run
    with the normal PowerShell error behavior, so an error inside a script
    does not stop that script unless the script decides so.

    Everything a script writes (output, Write-Host, warnings) is added to the
    report, prefixed with the script path. A script fails when it writes an
    error, throws, or ends with an exit code that is not in SuccessExitCodes
    (default 0). The exit code is that of 'exit <code>' or of the program the
    script ran last; a script ending with robocopy needs SuccessExitCodes
    [0, 1, 2, 3, 4, 5, 6, 7]. Each failed script is reported in Errors and
    the remaining scripts still run.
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
    [Parameter(Mandatory)][ValidateSet('Export', 'Import')]
    [string]$Action,
    $Data,
    [Parameter(Mandatory)][string]$RootFolder
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Common\Section.ps1"

#region Windows helpers
function Invoke-CustomScriptHC {
    <#
    .SYNOPSIS
        Run a script in its own runspace, which shares the host so prompts
        still work, and stop it when it takes longer than TimeoutSeconds.
    .DESCRIPTION
        Everything the script writes, in order, is in Output. The runspace
        starts in WorkingFolder, and nothing the script changes (location,
        variables) reaches the caller.
    #>
    param(
        [string]$Path,
        [hashtable]$Arguments,
        [string]$WorkingFolder,
        [double]$TimeoutSeconds
    )

    $result = [pscustomobject]@{
        Output   = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
        ExitCode = 0
        TimedOut = $false
        Stopped  = $true
        Failure  = $null
    }
    $runspace = [runspacefactory]::CreateRunspace($Host)
    $runspace.Open()
    $powerShell = [powershell]::Create()
    $powerShell.Runspace = $runspace

    try {
        $null = $powerShell.AddScript({
                param($Path, $Arguments, $WorkingFolder)
                # The custom script gets the normal PowerShell error behavior
                $ErrorActionPreference = 'Continue'
                Set-Location -LiteralPath $WorkingFolder
                $global:LASTEXITCODE = 0
                & $Path @Arguments *>&1
            }.ToString())
        $null = $powerShell.AddArgument($Path).AddArgument($Arguments)
        $null = $powerShell.AddArgument($WorkingFolder)

        $inputData = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
        $inputData.Complete()
        $async = $powerShell.BeginInvoke($inputData, $result.Output)

        # WaitOne takes at most Int32.MaxValue milliseconds (about 24.8 days)
        $waitMilliseconds = [Math]::Min(
            $TimeoutSeconds * 1000, [double][int]::MaxValue
        )
        $wait = [TimeSpan]::FromMilliseconds([Math]::Floor($waitMilliseconds))
        if ($async.AsyncWaitHandle.WaitOne($wait)) {
            try { $powerShell.EndInvoke($async) }
            catch {
                $reason = $powerShell.InvocationStateInfo.Reason
                $result.Failure = if ($reason) {
                    $reason.Message
                }
                else {
                    $_.Exception.Message
                }
            }
            $result.ExitCode = [int](
                $runspace.SessionStateProxy.PSVariable.GetValue('LASTEXITCODE')
            )
        }
        else {
            $result.TimedOut = $true
            # A script that waits for the host cannot always be stopped
            try {
                $stop = $powerShell.BeginStop($null, $null)
                $result.Stopped = $stop.AsyncWaitHandle.WaitOne(10000)
            }
            catch { $result.Stopped = $false }
        }
    }
    finally {
        # A script that is still running keeps its runspace
        if ($result.Stopped) {
            $powerShell.Dispose()
            $runspace.Dispose()
        }
    }

    $result
}

function ConvertTo-ArgumentsHC {
    # Arguments come from JSON as an object; tests may pass a hashtable
    param($Arguments)

    $result = @{}

    if ($null -eq $Arguments) {
        return $result
    }

    $names = if ($Arguments -is [System.Collections.IDictionary]) {
        @($Arguments.Keys)
    }
    else {
        @($Arguments.PSObject.Properties | ForEach-Object { $_.Name })
    }

    foreach ($name in $names) {
        if ($name -cne 'Comment') {
            $result[$name] = $Arguments.$name
        }
    }

    $result
}

function Get-SuccessExitCodesHC {
    # SuccessExitCodes from the configuration, or 0 when none are configured
    param($Item)

    $codes = @(
        $Item.SuccessExitCodes |
        Where-Object { $null -ne $_ } |
        ForEach-Object { [int]$_ }
    )

    if (-not $codes.Count) {
        $codes = @(0)
    }

    $codes
}
#endregion

$exportData = $null
# Lists, so the script block that runs a custom script can add to them
$messages = New-Object 'System.Collections.Generic.List[string]'
$errors = New-Object 'System.Collections.Generic.List[string]'

if ($Action -eq 'Import' -and (Test-EmptySectionHC $Data)) {
    Write-Verbose 'Start custom scripts: empty section, nothing to do'
    return New-SectionResultHC -Messages 'Nothing to do'
}

if ($Action -eq 'Export') {
    #region Capture section
    Write-Verbose 'Export start custom scripts: nothing to export'
    # Custom scripts cannot be read from a computer. An example would run
    # on restore when nobody edits the export, and this script serves both
    # the Before and After sections, so the example would even run twice.
    $exportData = @()
    #endregion
    $messages.Add(
        'Custom scripts cannot be exported; add your own scripts to the ' +
        'configuration, see Shared\Examples\StartCustomScriptsBefore.json'
    )
}
else {
    #region Apply section
    Write-Verbose 'Import start custom scripts'
    foreach ($item in @($Data | Where-Object { $null -ne $_ })) {
        $name = $item.Path
        $scriptErrors = New-Object 'System.Collections.Generic.List[string]'
        $exitCode = 0

        try {
            if (-not $item.Path) {
                throw "the field 'Path' is required"
            }

            $path = Resolve-RootPathHC -Path $item.Path -RootFolder $RootFolder

            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                throw "the file '$path' does not exist"
            }

            $arguments = ConvertTo-ArgumentsHC $item.Arguments
            $successExitCodes = Get-SuccessExitCodesHC -Item $item

            Write-Verbose "Script '$path': run"

            # Like the installers, a time limit; scripts can take long
            $timeoutMinutes = if ($null -ne $item.TimeoutMinutes) {
                [double]$item.TimeoutMinutes
            }
            else {
                60
            }
            $runParams = @{
                Path           = $path
                Arguments      = $arguments
                WorkingFolder  = $RootFolder
                TimeoutSeconds = $timeoutMinutes * 60
            }
            $run = Invoke-CustomScriptHC @runParams

            foreach ($record in $run.Output) {
                if ($record -is [System.Management.Automation.ErrorRecord]) {
                    $scriptErrors.Add([string]$record)
                }
                elseif (
                    $record -is [System.Management.Automation.WarningRecord]
                ) {
                    $messages.Add("${name}: WARNING: $record")
                }
                elseif (
                    $record -is [System.Management.Automation.VerboseRecord] -or
                    $record -is [System.Management.Automation.DebugRecord]
                ) {
                    # Not added to the report
                }
                elseif ($null -ne $record -and "$record" -ne '') {
                    $messages.Add("${name}: $record")
                }
            }

            if ($run.TimedOut) {
                $limit = "$timeoutMinutes minute(s)"
                throw (
                    "the script did not finish within $limit and " +
                    $(if ($run.Stopped) { 'was stopped' }
                        else { 'could not be stopped, it is still running' })
                )
            }

            if ($run.Failure) {
                throw $run.Failure
            }

            $exitCode = $run.ExitCode
            Write-Verbose "Script '$path': exit code $exitCode"

            if ($successExitCodes -notcontains $exitCode) {
                $scriptErrors.Add(
                    "the script ended with exit code $exitCode, " +
                    "success exit codes are $($successExitCodes -join ', ')"
                )
            }
        }
        catch {
            $scriptErrors.Add($_.Exception.Message)
        }

        if ($scriptErrors.Count) {
            foreach ($scriptError in $scriptErrors) {
                $errors.Add("Script '$name' failed: $scriptError")
            }
        }
        elseif ($exitCode) {
            $messages.Add("Ran script '$name' (exit code $exitCode)")
        }
        else {
            $messages.Add("Ran script '$name'")
        }
    }
    #endregion
}

$resultParams = @{
    Data     = $exportData
    Messages = $messages
    Errors   = $errors
}
New-SectionResultHC @resultParams