#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

BeforeAll {
    Import-Module "$PSScriptRoot\..\Common\Configuration.psm1" -Force
    $testScript = "$PSScriptRoot\..\Scripts\Convert configuration.ps1"
    $repositoryRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
}

Describe 'One-time configuration conversion' {
    It ('converts the original example without deleting its data and ' +
        'matches expected JSON') {
        $testParams = @{
            Path     = "$TestDrive\Configurations", "$TestDrive\Software"
            ItemType = 'Directory'
            Force    = $true
        }
        $null = New-Item @testParams
        $testParams = @{
            LiteralPath = "$PSScriptRoot\Fixtures\Snapshots"
            Destination = "$TestDrive\Snapshots"
            Recurse     = $true
        }
        Copy-Item @testParams
        $testParams = @{
            LiteralPath = "$repositoryRoot\Software\App hello world 1.exe"
            Destination = "$TestDrive\Software"
        }
        Copy-Item @testParams
        $oldPath = Join-Path $TestDrive (
            'Configurations\RestoreSnapshot PC1 Example.json'
        )
        $testParams = @{
            LiteralPath = (
                "$PSScriptRoot\Fixtures\RestoreSnapshot PC1 Example.v1.json"
            )
            Destination = $oldPath
        }
        Copy-Item @testParams
        $originalHash = (Get-FileHash -LiteralPath $oldPath).Hash

        $testParams = @{
            OldConfigurationFile = $oldPath
            RootFolder           = $TestDrive
        }
        $result = & $testScript @testParams

        $result.Problems.Count | Should -Be 0
        (Get-FileHash -LiteralPath $result.Original).Hash |
            Should -Be $originalHash
        ("$TestDrive\Snapshots\RestoreSnapshot PC1 Example\Software\" +
            'Packages\App hello world 2.exe') | Should -Exist
        "$TestDrive\Software\App hello world 2.exe" | Should -Exist
        $actual = Get-Content -LiteralPath $result.Path -Raw |
            ConvertFrom-Json | ConvertTo-Json -Depth 20 -Compress
        $expected = Get-Content -Raw -LiteralPath (
            "$PSScriptRoot\Fixtures\Converted configuration.json"
        ) | ConvertFrom-Json | ConvertTo-Json -Depth 20 -Compress
        $actual | Should -Be $expected
    }
    It 'does not overwrite an existing migration backup' {
        $oldPath = Join-Path $TestDrive (
            'Configurations\RestoreSnapshot PC1 Example.json'
        )
        $legacy = @{
            StartScript = @{
                SnapshotFolder = '..\..\Snapshots\RestoreSnapshot PC1 Example'
                Snapshot       = @{ Software = $true }
            }
        }
        $legacy | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        {
            & $testScript -OldConfigurationFile $oldPath -RootFolder $TestDrive
        } | Should -Throw '*already exists*'
    }
    It ('flattens share arrays and embeds task XML without deleting ' +
        'original files') {
        $legacyRoot = Join-Path $TestDrive 'Legacy'
        $testParams = @{
            Path     = "$legacyRoot\SmbShares", "$legacyRoot\ScheduledTasks"
            ItemType = 'Directory'
            Force    = $true
        }
        $null = New-Item @testParams
        '[{"Name":"Example","Path":"C:\\Example"}]' |
            Set-Content "$legacyRoot\SmbShares\SmbShares.json"
        '[]' | Set-Content "$legacyRoot\SmbShares\SmbSharesAccess.json"
        [pscustomobject]@{
            TaskName = 'Example'
            TaskPath = '\HC\'
            Settings = @{ Enabled = $false }
        } | Export-Clixml "$legacyRoot\ScheduledTasks\1 - Example.xml"
        '<Task/>' | Set-Content (
            "$legacyRoot\ScheduledTasks\1 - Example - Definition.xml"
        )
        $oldPath = Join-Path $TestDrive 'Configurations\Tasks and shares.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{ ScheduledTasks = $true; SmbShares = $true }
            }
        } |
            ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        $testParams = @{
            OldConfigurationFile = $oldPath
            RootFolder           = $TestDrive
        }
        $result = & $testScript @testParams

        $result.Problems.Count | Should -Be 0
        $loaded = Read-ConfigurationHC $result.Path $TestDrive
        @($loaded.Items.SmbShares).Count | Should -Be 1
        $loaded.Items.SmbShares[0].Name | Should -Be 'Example'
        $loaded.Items.ScheduledTasks[0].Enabled | Should -BeFalse
        $loaded.Items.ScheduledTasks[0].Xml.Trim() | Should -Be '<Task/>'
        "$legacyRoot\ScheduledTasks\1 - Example.xml" | Should -Exist
    }
    It 'keeps version 1 comments on share permissions and NTFS permissions' {
        $legacyRoot = Join-Path $TestDrive 'LegacyShareComments'
        $null = New-Item -Path "$legacyRoot\SmbShares\NTFS" -ItemType Directory -Force
        '[{"Name":"Example","Path":"C:\\Example","?":"Share note"}]' |
            Set-Content "$legacyRoot\SmbShares\SmbShares.json"
        ('[{"Name":"Example","AccountName":"Everyone",' +
            '"AccessControlType":"Allow","AccessRight":"Read",' +
            '"?":"Access note"}]') |
            Set-Content "$legacyRoot\SmbShares\SmbSharesAccess.json"
        '{"Owner":"BUILTIN\\Administrators","?":"NTFS note"}' |
            Set-Content "$legacyRoot\SmbShares\NTFS\Example.json"
        $oldPath = Join-Path $TestDrive 'Configurations\Share comments.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{ SmbShares = $true }
            }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        $testParams = @{
            OldConfigurationFile = $oldPath
            RootFolder           = $TestDrive
        }
        $result = & $testScript @testParams 3>$null 6>$null

        $share = (Get-Content -LiteralPath $result.Path -Raw | ConvertFrom-Json).
        Items.SmbShares[0]
        $share.Comment | Should -Be 'Share note'
        $share.Access[0].Comment | Should -Be 'Access note'
        $share.NTFS.Comment | Should -Be 'NTFS note'
        $share.Access[0].PSObject.Properties.Name | Should -Not -Contain '?'
        $share.NTFS.PSObject.Properties.Name | Should -Not -Contain '?'
        $result.Problems -join '; ' | Should -Not -Match 'unknown'
    }
    It 'splits version 1 network cards into FindBy and Change' {
        $legacyRoot = Join-Path $TestDrive 'LegacyNetwork'
        $null = New-Item -ItemType Directory -Force -Path (
            "$legacyRoot\NetworkCards"
        )
        ('[{"?":"Office","NetworkCardName":"LAN",' +
            '"NetworkCardDescription":"Intel","NetworkCategory":"Private",' +
            '"NetworkCardDnsSuffix":"contoso.com"}]') |
            Set-Content -LiteralPath (
                "$legacyRoot\NetworkCards\NetworkCards.json"
            )
        $oldPath = Join-Path $TestDrive 'Configurations\Network.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{ NetworkCards = $true }
            }
        } |
            ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        $testParams = @{
            OldConfigurationFile = $oldPath
            RootFolder           = $TestDrive
        }
        $result = & $testScript @testParams 6>$null

        $result.Problems.Count |
            Should -Be 0 -Because ($result.Problems -join '; ')
        $card = (
            Read-ConfigurationHC $result.Path $TestDrive
        ).Items.NetworkCards[0]
        $card.Comment | Should -Be 'Office'
        $card.FindBy.Description | Should -Be 'Intel'
        $card.Change.NewName | Should -Be 'LAN'
        $card.Change.NetworkCategory | Should -Be 'Private'
        $card.Change.DnsSuffix | Should -Be 'contoso.com'
    }
    It 'turns version 1 Software.Remove names into objects' {
        $legacyRoot = Join-Path $TestDrive 'LegacySoftware'
        $null = New-Item -Path "$legacyRoot\Software" -ItemType Directory -Force
        ('{ "SoftwarePackages": { "Remove": ["Old App", "Other App"], ' +
            '"Install": [] } }') |
            Set-Content -LiteralPath "$legacyRoot\Software\Software.json"
        $oldPath = Join-Path $TestDrive 'Configurations\Software only.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{ Software = $true }
            }
        } |
            ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        $testParams = @{
            OldConfigurationFile = $oldPath
            RootFolder           = $TestDrive
        }
        $result = & $testScript @testParams 6>$null

        $result.Problems.Count |
            Should -Be 0 -Because ($result.Problems -join '; ')
        $loaded = Read-ConfigurationHC $result.Path $TestDrive
        @($loaded.Items.Software.Remove.DisplayName) |
            Should -Be @('Old App', 'Other App')
    }
    It 'puts the original back when the converted file cannot be written' {
        $legacyRoot = Join-Path $TestDrive 'LegacyRestore'
        $null = New-Item -Path "$legacyRoot\Software" -ItemType Directory -Force
        '{ "SoftwarePackages": { "Remove": ["Old App"], "Install": [] } }' |
            Set-Content -LiteralPath "$legacyRoot\Software\Software.json"
        $oldFolder = Join-Path $TestDrive 'OldConfigurations'
        $rootB = Join-Path $TestDrive 'RootB'
        $lockedFolder = Join-Path $rootB 'Configurations'
        $null = New-Item -Path $oldFolder, $lockedFolder -ItemType Directory -Force
        $oldPath = Join-Path $oldFolder 'Restore me.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{ Software = $true }
            }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath
        $originalHash = (Get-FileHash -LiteralPath $oldPath).Hash

        # Nothing can be created in the output folder
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $rule = New-Object Security.AccessControl.FileSystemAccessRule (
            $user, 'CreateFiles', 'ContainerInherit,ObjectInherit', 'None',
            'Deny'
        )
        $acl = Get-Acl -LiteralPath $lockedFolder
        $acl.AddAccessRule($rule)
        Set-Acl -LiteralPath $lockedFolder -AclObject $acl
        try {
            { & $testScript -OldConfigurationFile $oldPath -RootFolder $rootB 6>$null } |
                Should -Throw
        }
        finally {
            $acl = Get-Acl -LiteralPath $lockedFolder
            $null = $acl.RemoveAccessRule($rule)
            Set-Acl -LiteralPath $lockedFolder -AclObject $acl
        }

        $oldPath | Should -Exist
        (Get-FileHash -LiteralPath $oldPath).Hash | Should -Be $originalHash
        "$oldFolder\Restore me.v1.json" | Should -Not -Exist
        "$lockedFolder\Restore me.json" | Should -Not -Exist
    }
    It 'removes the copied assets when a later asset fails' {
        $legacyRoot = Join-Path $TestDrive 'LegacyCopyFail'
        $rootC = Join-Path $TestDrive 'RootC'
        $null = New-Item -ItemType Directory -Force -Path (
            "$legacyRoot\CopyFilesFolders", "$rootC\Configurations"
        )
        'content' | Set-Content "$legacyRoot\CopyFilesFolders\a.txt"
        ('[{"From":"a.txt","To":"C:\\x"},' +
            '{"From":"missing.txt","To":"C:\\y"}]') |
            Set-Content "$legacyRoot\CopyFilesFolders\CopyFilesFolders.json"
        $oldPath = Join-Path $rootC 'Configurations\Copy fail.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{ CopyFilesFolders = $true }
            }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        {
            & $testScript -OldConfigurationFile $oldPath -RootFolder $rootC
        } | Should -Throw '*Legacy asset*not found*'

        "$rootC\Files\Copy fail\a.txt" | Should -Not -Exist
        "$rootC\Files\Copy fail" | Should -Not -Exist
        "$rootC\Files" | Should -Not -Exist
        $oldPath | Should -Exist
        "$legacyRoot\CopyFilesFolders\a.txt" | Should -Exist
    }
    It 'keeps a folder that existed before a conversion that fails' {
        $legacyRoot = Join-Path $TestDrive 'LegacyKeepFolder'
        $rootE = Join-Path $TestDrive 'RootE'
        $null = New-Item -ItemType Directory -Force -Path (
            "$legacyRoot\CopyFilesFolders", "$rootE\Configurations",
            "$rootE\Files\Keep folder"
        )
        'content' | Set-Content "$legacyRoot\CopyFilesFolders\a.txt"
        ('[{"From":"a.txt","To":"C:\\x"},' +
            '{"From":"missing.txt","To":"C:\\y"}]') |
            Set-Content "$legacyRoot\CopyFilesFolders\CopyFilesFolders.json"
        $oldPath = Join-Path $rootE 'Configurations\Keep folder.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{ CopyFilesFolders = $true }
            }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        {
            & $testScript -OldConfigurationFile $oldPath -RootFolder $rootE
        } | Should -Throw '*Legacy asset*not found*'

        "$rootE\Files\Keep folder\a.txt" | Should -Not -Exist
        "$rootE\Files\Keep folder" | Should -Exist
    }
    It 'keeps same-named before and after scripts apart' {
        $legacyRoot = Join-Path $TestDrive 'LegacyScripts'
        $rootD = Join-Path $TestDrive 'RootD'
        $null = New-Item -ItemType Directory -Force -Path (
            "$legacyRoot\StartCustomScriptsBefore",
            "$legacyRoot\StartCustomScriptsAfter",
            "$rootD\Configurations"
        )
        'before' | Set-Content "$legacyRoot\StartCustomScriptsBefore\a.ps1"
        'after' | Set-Content "$legacyRoot\StartCustomScriptsAfter\a.ps1"
        $oldPath = Join-Path $rootD 'Configurations\Scripts.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{
                    StartCustomScriptsBefore = $true
                    StartCustomScriptsAfter  = $true
                }
            }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        $result = & $testScript -OldConfigurationFile $oldPath `
            -RootFolder $rootD 6>$null 3>$null

        $loaded = Read-ConfigurationHC $result.Path $rootD
        $before = $loaded.Items.StartCustomScriptsBefore[0].Path
        $after = $loaded.Items.StartCustomScriptsAfter[0].Path
        $before | Should -Not -Be $after
        (Get-Content -LiteralPath (Join-Path $rootD $before)).Trim() |
            Should -Be 'before'
        (Get-Content -LiteralPath (Join-Path $rootD $after)).Trim() |
            Should -Be 'after'
    }
    It 'fails when the folder of an enabled item is missing' {
        $legacyRoot = Join-Path $TestDrive 'LegacyMissingFolder'
        $rootE = Join-Path $TestDrive 'RootE'
        $null = New-Item -ItemType Directory -Force -Path (
            $legacyRoot, "$rootE\Configurations"
        )
        $oldPath = Join-Path $rootE 'Configurations\Missing.json'
        @{
            StartScript = @{
                SnapshotFolder = $legacyRoot
                Snapshot       = @{ StartCustomScriptsBefore = $true }
            }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        {
            & $testScript -OldConfigurationFile $oldPath -RootFolder $rootE
        } | Should -Throw '*StartCustomScriptsBefore*'
        $oldPath | Should -Exist
    }
    It 'refuses an enabled item that version 1 has no data for' {
        $rootF = Join-Path $TestDrive 'RootF'
        $null = New-Item -ItemType Directory -Force -Path (
            "$rootF\Configurations"
        )
        $oldPath = Join-Path $rootF 'Configurations\Unsupported.json'
        @{
            StartScript = @{
                SnapshotFolder = $rootF
                Snapshot       = @{ Services = $true; PowerSettings = $false }
            }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $oldPath

        {
            & $testScript -OldConfigurationFile $oldPath -RootFolder $rootF
        } | Should -Throw "*'Services' cannot be converted*"
        $oldPath | Should -Exist
        "$rootF\Configurations\Unsupported.v1.json" | Should -Not -Exist
    }
    It 'only converts version 1 files' {
        $path = Join-Path $TestDrive 'Configurations\Other.json'
        '{ "SchemaVersion": 2, "Items": { "UserAccounts": [] } }' |
            Set-Content -LiteralPath $path
        {
            & $testScript -OldConfigurationFile $path -RootFolder $TestDrive
        } | Should -Throw '*version 1*'

        '{ "SchemaVersion": 3, "Items": { "UserAccounts": [] } }' |
            Set-Content -LiteralPath $path
        {
            & $testScript -OldConfigurationFile $path -RootFolder $TestDrive
        } | Should -Throw '*already a version-3 configuration*'
    }
}