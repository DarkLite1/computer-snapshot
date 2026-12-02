#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

$childContract = @{
    ScriptPath = "$PSScriptRoot\..\Scripts\Power settings import export.ps1"
    Name       = 'Power settings'
}
. "$PSScriptRoot\Common\Child contract.ps1" @childContract

Describe 'Power settings' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\" +
            'Power settings import export.ps1'
        function Invoke-PowerCfgHC { param([string[]]$Arguments) }
        function Get-HibernateEnabledHC {}
    }
    BeforeEach {
        Mock Invoke-PowerCfgHC
        Mock Invoke-PowerCfgHC {
            'Existing Power Schemes (* Active)'
            '-----------------------------------'
            ('Power Scheme GUID: 381b4222-f694-41f0-9685-ff5bb260df2e  ' +
                '(Balanced) *')
            ('Power Scheme GUID: 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c  ' +
                '(Hohe Leistung)')
            ('Power Scheme GUID: b2c6063b-bae9-4d4e-ab40-28d1ec22320c  ' +
                '(Kiosk (no sleep))')
        } -ParameterFilter { $Arguments[0] -eq '/list' }
        # Display: 10 minutes plugged in, 5 on battery; others never
        Mock Invoke-PowerCfgHC {
            '      Minimum Possible Setting: 0x00000000'
            '      Maximum Possible Setting: 0xffffffff'
            '    Current AC Power Setting Index: 0x00000258'
            '    Current DC Power Setting Index: 0x0000012c'
        } -ParameterFilter {
            $Arguments[0] -eq '/query' -and $Arguments[3] -eq 'VIDEOIDLE'
        }
        Mock Invoke-PowerCfgHC {
            '    Current AC Power Setting Index: 0x00000000'
            '    Current DC Power Setting Index: 0x00000000'
        } -ParameterFilter {
            $Arguments[0] -eq '/query' -and $Arguments[3] -ne 'VIDEOIDLE'
        }
        Mock Get-HibernateEnabledHC { $true }
        $importParams = @{ Action = 'Import'; RootFolder = $TestDrive }
    }
    It 'exports the plan, the timeouts in minutes and hibernation' {
        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors | Should -BeNullOrEmpty
        $result.Data.ActivePlan | Should -Be 'Balanced'
        $result.Data.MonitorTimeoutMinutes.AC | Should -Be 10
        $result.Data.MonitorTimeoutMinutes.DC | Should -Be 5
        $result.Data.SleepTimeoutMinutes.AC | Should -Be 0
        $result.Data.HibernateEnabled | Should -BeTrue
    }
    It 'rounds a timeout under a minute up, because 0 means never' {
        Mock Invoke-PowerCfgHC {
            '    Current AC Power Setting Index: 0x0000001e'
            '    Current DC Power Setting Index: 0x0000005a'
        } -ParameterFilter {
            $Arguments[0] -eq '/query' -and $Arguments[3] -eq 'STANDBYIDLE'
        }

        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $result.Data.SleepTimeoutMinutes.AC | Should -Be 1
        $result.Data.SleepTimeoutMinutes.DC | Should -Be 2
    }
    It 'keeps exporting the other settings when one timeout cannot be read' {
        Mock Invoke-PowerCfgHC { throw 'powercfg failed with exit code 1' } `
            -ParameterFilter {
            $Arguments[0] -eq '/query' -and $Arguments[3] -eq 'STANDBYIDLE'
        }

        $result = & $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors | Should -Be @(
            'Failed to export the sleep timeout: powercfg failed with exit code 1'
        )
        $result.Data.MonitorTimeoutMinutes.AC | Should -Be 10
        @($result.Data.Keys) | Should -Not -Contain 'SleepTimeoutMinutes'
        $result.Data.DiskTimeoutMinutes.AC | Should -Be 0
        $result.Data.HibernateEnabled | Should -BeTrue
    }
    It 'activates a plan by its language-independent name or its own name' {
        foreach ($plan in @('HighPerformance', 'Kiosk (no sleep)')) {
            $importParams.Data = [pscustomobject]@{ ActivePlan = $plan }

            $result = & $scriptPath @importParams

            $result.Errors | Should -BeNullOrEmpty
        }
        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            $Arguments[0] -eq '/setactive' -and
            $Arguments[1] -eq '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
        } -Times 1 -Exactly
        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            $Arguments[0] -eq '/setactive' -and
            $Arguments[1] -eq 'b2c6063b-bae9-4d4e-ab40-28d1ec22320c'
        } -Times 1 -Exactly
    }
    It 'reports a plan the computer does not have' {
        $importParams.Data = [pscustomobject]@{ ActivePlan = 'PowerSaver' }

        $result = & $scriptPath @importParams

        $result.Errors | Should -Be @(
            ("Failed to activate power plan 'PowerSaver': this computer " +
                'has no such plan; plans: Balanced, Hohe Leistung, Kiosk ' +
                '(no sleep)')
        )
    }
    It 'sets only the timeouts that differ, in seconds, and applies them' {
        $importParams.Data = [pscustomobject]@{
            MonitorTimeoutMinutes = [pscustomobject]@{ AC = 10; DC = 15 }
            SleepTimeoutMinutes   = [pscustomobject]@{ AC = 0 }
        }

        $result = & $scriptPath @importParams

        $result.Errors | Should -BeNullOrEmpty
        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            ($Arguments -join ' ') -eq
            '/setdcvalueindex SCHEME_CURRENT SUB_VIDEO VIDEOIDLE 900'
        } -Times 1 -Exactly
        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            $Arguments[0] -eq '/setacvalueindex'
        } -Times 0 -Exactly
        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            ($Arguments -join ' ') -eq '/setactive SCHEME_CURRENT'
        } -Times 1 -Exactly
        $result.Messages | Should -Be @(
            'Changed turn off display on DC power from 5 to 15 minutes'
            'The sleep timeout is already correct'
        )
    }
    It 'sets a timeout that is not a whole number of minutes' {
        Mock Invoke-PowerCfgHC {
            '    Current AC Power Setting Index: 0x0000001e'
            '    Current DC Power Setting Index: 0x0000005a'
        } -ParameterFilter {
            $Arguments[0] -eq '/query' -and $Arguments[3] -eq 'VIDEOIDLE'
        }
        $importParams.Data = [pscustomobject]@{
            MonitorTimeoutMinutes = [pscustomobject]@{ AC = 1; DC = 2 }
        }

        $result = & $scriptPath @importParams

        $result.Errors | Should -BeNullOrEmpty
        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            ($Arguments -join ' ') -eq
            '/setacvalueindex SCHEME_CURRENT SUB_VIDEO VIDEOIDLE 60'
        } -Times 1 -Exactly
        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            ($Arguments -join ' ') -eq
            '/setdcvalueindex SCHEME_CURRENT SUB_VIDEO VIDEOIDLE 120'
        } -Times 1 -Exactly
        $result.Messages | Should -Be @(
            'Changed turn off display on AC power from 30 seconds to 1 minutes'
            'Changed turn off display on DC power from 1.5 to 2 minutes'
        )
    }
    It 'does not change the active plan when the requested plan cannot be activated' {
        $importParams.Data = [pscustomobject]@{
            ActivePlan            = 'PowerSaver'
            MonitorTimeoutMinutes = [pscustomobject]@{ AC = 30 }
            HibernateEnabled      = $false
        }

        $result = & $scriptPath @importParams

        $result.Errors.Count | Should -Be 2
        $result.Errors[1] | Should -BeLike 'The timeouts were not set*'
        Should -Invoke Invoke-PowerCfgHC -Times 0 -Exactly -ParameterFilter {
            $Arguments[0] -like '/set*valueindex' -or
            ($Arguments -join ' ') -eq '/setactive SCHEME_CURRENT'
        }
        # Hibernation does not depend on the plan
        Should -Invoke Invoke-PowerCfgHC -Times 1 -Exactly -ParameterFilter {
            ($Arguments -join ' ') -eq '/hibernate off'
        }
    }
    It 'reports a timeout that is not an object with AC or DC' {
        $importParams.Data = [pscustomobject]@{ MonitorTimeoutMinutes = 10 }

        $result = & $scriptPath @importParams

        $result.Errors | Should -Be @(
            'Failed to set the turn off display timeout: expected an ' +
            "object with the minutes for AC and/or DC, not '10'"
        )
        $result.Messages | Should -BeNullOrEmpty
    }
    It 'reads the string false as hibernation off and rejects other text' {
        $importParams.Data = [pscustomobject]@{ HibernateEnabled = 'false' }

        $result = & $scriptPath @importParams

        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            ($Arguments -join ' ') -eq '/hibernate off'
        } -Times 1 -Exactly
        $result.Messages | Should -Be @('Turned hibernation off')

        $importParams.Data = [pscustomobject]@{ HibernateEnabled = 'maybe' }

        $result = & $scriptPath @importParams

        $result.Errors | Should -Be @(
            'Failed to turn hibernation on or off: HibernateEnabled ' +
            "'maybe' is not true or false"
        )
    }
    It 'turns hibernation off' {
        $importParams.Data = [pscustomobject]@{ HibernateEnabled = $false }

        $result = & $scriptPath @importParams

        Should -Invoke Invoke-PowerCfgHC -ParameterFilter {
            ($Arguments -join ' ') -eq '/hibernate off'
        } -Times 1 -Exactly
        $result.Messages | Should -Be @('Turned hibernation off')
    }
}
