#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

Describe 'Set power settings' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\..\Files\Set power settings.ps1"
        # A function takes precedence over the external powercfg.exe
        function powercfg {}
    }
    AfterAll {
        Remove-Variable -Name PowercfgTestExitCode -Scope Global `
            -ErrorAction Ignore
    }
    BeforeEach {
        $global:PowercfgTestExitCode = 0
        Mock powercfg { $global:LASTEXITCODE = $global:PowercfgTestExitCode }
    }
    It 'turns off the display and sleep timeouts on AC power' {
        $result = @(& $scriptPath)

        $result | Should -Be @(
            'Turn off display: Never'
            'Put computer to sleep: Never'
        )
        Should -Invoke powercfg -Times 2 -Exactly
    }
    It 'fails instead of reporting Never when powercfg fails' {
        $global:PowercfgTestExitCode = 1

        { & $scriptPath } | Should -Throw '*powercfg could not*exit code 1*'
    }
}
