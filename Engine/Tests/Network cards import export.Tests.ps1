#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.0.0' }

. "$PSScriptRoot\Common\Child contract.ps1" -ScriptPath (
    "$PSScriptRoot\..\Scripts\Network cards import export.ps1"
) -Name 'Network cards'

Describe 'Network profile restoration' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\Network cards import export.ps1"
        # The real cmdlet only accepts CIM instances, not the fake cards
        function Rename-NetAdapter { param($InputObject, $Name, $NewName) }
    }
    BeforeEach {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Old'
                InterfaceDescription = 'Example'
                InterfaceIndex       = 1
            }
        }
        Mock Get-DnsClient {
            [pscustomobject]@{
                InterfaceIndex           = 1
                ConnectionSpecificSuffix = ''
            }
        }
        Mock Get-NetConnectionProfile {
            [pscustomobject]@{
                InterfaceAlias  = 'Old'
                InterfaceIndex  = 1
                NetworkCategory = 'Public'
            }
            [pscustomobject]@{
                InterfaceAlias  = 'New'
                InterfaceIndex  = 2
                NetworkCategory = 'Public'
            }
        }
        Mock Rename-NetAdapter
        Mock Set-NetConnectionProfile
        Mock Set-DnsClient
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Description = 'Example' }
                Change = [pscustomobject]@{
                    NewName         = 'New'
                    NetworkCategory = 'Private'
                }
            }
        )
    }
    It ('changes the matched adapter profile after a rename without ' +
        'touching a different interface') {
        $importParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @importParams

        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Old' -and $NewName -eq 'New'
        }
        Should -Invoke Set-NetConnectionProfile -ParameterFilter {
            $InterfaceIndex -eq 1 -and $NetworkCategory -eq 'Private'
        } -Times 1 -Exactly
        Should -Invoke Set-NetConnectionProfile -ParameterFilter {
            $InterfaceIndex -eq 2
        } -Times 0 -Exactly
        $result.Messages -join ';' | Should -Match 'Changed network category'
    }
    It 'changes category when retaining the existing adapter name' {
        $data[0].Change.NewName = ''

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $null = . $scriptPath @importParams

        Should -Invoke Rename-NetAdapter -Times 0 -Exactly
        Should -Invoke Set-NetConnectionProfile -ParameterFilter {
            $InterfaceIndex -eq 1
        } -Times 1 -Exactly
    }
    It 'skips the DomainAuthenticated category with a message' {
        $data[0].Change.NetworkCategory = 'DomainAuthenticated'

        $importParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @importParams

        $result.Errors.Count | Should -Be 0
        Should -Invoke Set-NetConnectionProfile -Times 0 -Exactly
        $result.Messages -join ';' | Should -Match 'DomainAuthenticated'
    }
    It 'does not overwrite the automatic $PROFILE variable' {
        $importParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }
        $null = . $scriptPath @importParams

        $PROFILE | Should -BeOfType [string]
    }
    It 'does not reapply an already correct category' {
        $data[0].Change.NetworkCategory = 'Public'

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $null = . $scriptPath @importParams

        Should -Invoke Set-NetConnectionProfile -Times 0 -Exactly
    }
    It 'stops applying settings for the card when renaming fails' {
        $fakeDnsSuffix = @{
            NotePropertyName  = 'DnsSuffix'
            NotePropertyValue = 'new.example'
        }
        $data[0].Change | Add-Member @fakeDnsSuffix
        Mock Rename-NetAdapter { Write-Error 'Rename failed' }

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure network card 'New': Rename failed"
        )
        Should -Invoke Set-NetConnectionProfile -Times 0 -Exactly
        Should -Invoke Set-DnsClient -Times 0 -Exactly
    }
    It 'surfaces a failed profile update' {
        Mock Set-NetConnectionProfile { Write-Error 'Profile update failed' }

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure network card 'New': Profile update failed"
        )
    }
    It 'clears an existing suffix when an empty string is explicitly supplied' {
        Mock Get-DnsClient {
            [pscustomobject]@{
                InterfaceIndex           = 1
                ConnectionSpecificSuffix = 'old.example'
            }
        }
        $fakeDnsSuffix = @{
            NotePropertyName  = 'DnsSuffix'
            NotePropertyValue = ''
        }
        $data[0].Change | Add-Member @fakeDnsSuffix

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $null = . $scriptPath @importParams

        Should -Invoke Set-DnsClient -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 1 -and $ConnectionSpecificSuffix -ceq ''
        }
    }
    It 'leaves an omitted suffix unchanged' {
        Mock Get-DnsClient {
            [pscustomobject]@{
                InterfaceIndex           = 1
                ConnectionSpecificSuffix = 'old.example'
            }
        }

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $null = . $scriptPath @importParams

        Should -Invoke Set-DnsClient -Times 0 -Exactly
    }
    It 'leaves a null suffix unchanged' {
        Mock Get-DnsClient {
            [pscustomobject]@{
                InterfaceIndex           = 1
                ConnectionSpecificSuffix = 'old.example'
            }
        }
        $fakeDnsSuffix = @{
            NotePropertyName  = 'DnsSuffix'
            NotePropertyValue = $null
        }
        $data[0].Change | Add-Member @fakeDnsSuffix

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $null = . $scriptPath @importParams

        Should -Invoke Set-DnsClient -Times 0 -Exactly
    }
    It 'does not reapply an already empty suffix' {
        $fakeDnsSuffix = @{
            NotePropertyName  = 'DnsSuffix'
            NotePropertyValue = ''
        }
        $data[0].Change | Add-Member @fakeDnsSuffix

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $null = . $scriptPath @importParams

        Should -Invoke Set-DnsClient -Times 0 -Exactly
    }
    It 'applies a nonempty suffix to the matched interface' {
        $fakeDnsSuffix = @{
            NotePropertyName  = 'DnsSuffix'
            NotePropertyValue = 'new.example'
        }
        $data[0].Change | Add-Member @fakeDnsSuffix

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $null = . $scriptPath @importParams

        Should -Invoke Set-DnsClient -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 1 -and
            $ConnectionSpecificSuffix -eq 'new.example'
        }
    }
    It 'surfaces a failed suffix update' {
        $fakeDnsSuffix = @{
            NotePropertyName  = 'DnsSuffix'
            NotePropertyValue = 'new.example'
        }
        $data[0].Change | Add-Member @fakeDnsSuffix
        Mock Set-DnsClient { Write-Error 'DNS suffix update failed' }

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure network card 'New': DNS suffix update failed"
        )
    }
    It 'reports a card that is not found and still configures the next card' {
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Description = 'Broadcom' }
                Change = [pscustomobject]@{ NewName = 'Factory' }
            }
            $data[0]
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            ("Failed to configure network card 'Factory': no network card " +
                "found with a description containing 'Broadcom'")
        )
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $NewName -eq 'New'
        }
    }
    It 'prefers an exact description over cards that only contain it' {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet'
                InterfaceIndex       = 1
            }
            [pscustomobject]@{
                Name                 = 'Ethernet 2'
                InterfaceDescription = 'Intel(R) Ethernet #2'
                InterfaceIndex       = 2
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{
                    Description = 'Intel(R) Ethernet'
                }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors.Count | Should -Be 0
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Ethernet' -and $NewName -eq 'LAN'
        }
    }
    It 'refuses a partial description that matches several cards' {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet'
                InterfaceIndex       = 1
            }
            [pscustomobject]@{
                Name                 = 'Ethernet 2'
                InterfaceDescription = 'Intel(R) Ethernet #2'
                InterfaceIndex       = 2
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Description = 'Intel' }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors[0] | Should -BeLike (
            "*2 network cards match the description 'Intel'*" +
            'use the full description'
        )
        Should -Invoke Rename-NetAdapter -Times 0 -Exactly
    }
    It 'reports an already correct card' {
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Description = 'Example' }
                Change = [pscustomobject]@{
                    NewName         = 'Old'
                    NetworkCategory = 'Public'
                }
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Messages | Should -Be @(
            "Network card 'Old' is already correct"
        )
    }
    It ('reports a configured category for a card without a network ' +
        'connection') {
        Mock Get-NetConnectionProfile { }

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors.Count | Should -Be 0
        $result.Messages | Should -Contain (
            "Network card 'New' has no network connection, its network " +
            "category 'Private' was not set"
        )
        Should -Invoke Set-NetConnectionProfile -Times 0 -Exactly
    }
}

Describe 'Finding the card and IPv4 settings' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\Network cards import export.ps1"
        # The real cmdlet only accepts CIM instances, not the fake cards
        function Rename-NetAdapter { param($InputObject, $Name, $NewName) }
    }
    BeforeEach {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet'
                InterfaceIndex       = 7
                InterfaceGuid        = '{GUID-7}'
            }
            [pscustomobject]@{
                Name                 = 'Wi-Fi'
                InterfaceDescription = 'Wireless'
                InterfaceIndex       = 8
                InterfaceGuid        = '{GUID-8}'
            }
        }
        Mock Get-DnsClient
        Mock Get-NetConnectionProfile
        $fakeIPv4 = @{
            Dhcp       = 'Enabled'
            Addresses  = @(
                [pscustomobject]@{
                    IPAddress    = '192.168.1.50'
                    PrefixLength = 24
                    PrefixOrigin = 'Dhcp'
                }
            )
            Routes     = @([pscustomobject]@{ NextHop = '192.168.1.1' })
            NameServer = ''
        }
        Mock Get-NetIPInterface { [pscustomobject]@{ Dhcp = $fakeIPv4.Dhcp } }
        Mock Get-NetIPAddress { $fakeIPv4.Addresses }
        Mock Get-NetRoute { $fakeIPv4.Routes }
        # These cards have no IPv6 settings, unless a test mocks them
        Mock Get-NetIPInterface {} -ParameterFilter {
            $AddressFamily -eq 'IPv6'
        }
        Mock Get-NetIPAddress {} -ParameterFilter {
            $AddressFamily -eq 'IPv6'
        }
        Mock Get-NetRoute {} -ParameterFilter {
            $DestinationPrefix -eq '::/0'
        }
        Mock Get-ItemProperty
        Mock Get-ItemProperty {
            [pscustomobject]@{ NameServer = $fakeIPv4.NameServer }
        } -ParameterFilter {
            $LiteralPath -like '*\Tcpip\Parameters\Interfaces\{GUID-7}'
        }
        Mock Set-NetIPInterface
        Mock Remove-NetIPAddress
        Mock Remove-NetRoute
        Mock New-NetIPAddress
        Mock Set-DnsClientServerAddress
        Mock Rename-NetAdapter
        Mock Get-NetAdapterBinding
        $staticSettings = [pscustomobject]@{
            IPAddress      = '10.20.67.2'
            PrefixLength   = 24
            DefaultGateway = '10.20.67.254'
            DNSServers     = @('10.75.38.23', '10.75.38.22')
        }
    }
    It ('gives a DHCP card found by FindBy.Name a static address, gateway ' +
        'and DNS servers') {
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                Change = [pscustomobject]@{ IPv4Settings = $staticSettings }
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Set-NetIPInterface -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and $Dhcp -eq 'Disabled'
        }
        Should -Invoke Remove-NetIPAddress -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7
        }
        Should -Invoke Remove-NetRoute -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and $DestinationPrefix -eq '0.0.0.0/0'
        }
        Should -Invoke New-NetIPAddress -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and
            $IPAddress -eq '10.20.67.2' -and
            $PrefixLength -eq 24 -and
            $DefaultGateway -eq '10.20.67.254'
        }
        Should -Invoke Set-DnsClientServerAddress -ParameterFilter {
            $InterfaceIndex -eq 7 -and
            ($ServerAddresses -join ',') -eq '10.75.38.23,10.75.38.22'
        } -Times 1 -Exactly
        $result.Messages | Should -Be @(
            ("Network card 'Ethernet' now has the static IPv4 address " +
                '10.20.67.2/24 with default gateway 10.20.67.254')
            ("Network card 'Ethernet' now uses the DNS servers " +
                '10.75.38.23, 10.75.38.22')
        )
    }
    It 'changes nothing when the static settings are already correct' {
        $fakeIPv4.Dhcp = 'Disabled'
        $fakeIPv4.Addresses = @(
            [pscustomobject]@{
                IPAddress    = '10.20.67.2'
                PrefixLength = 24
                PrefixOrigin = 'Manual'
            }
        )
        $fakeIPv4.Routes = @([pscustomobject]@{ NextHop = '10.20.67.254' })
        $fakeIPv4.NameServer = '10.75.38.23,10.75.38.22'
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{
                    Description = 'Intel(R) Ethernet'
                }
                Change = [pscustomobject]@{ IPv4Settings = $staticSettings }
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Messages | Should -Be @(
            ("Network card with description 'Intel(R) Ethernet' is " +
                'already correct')
        )
        Should -Invoke New-NetIPAddress -Times 0 -Exactly
        Should -Invoke Set-DnsClientServerAddress -Times 0 -Exactly
    }
    It 'does not reconfigure a card whose default route is on-link' {
        $fakeIPv4.Dhcp = 'Disabled'
        $fakeIPv4.Addresses = @(
            [pscustomobject]@{
                IPAddress    = '10.20.67.2'
                PrefixLength = 24
                PrefixOrigin = 'Manual'
            }
        )
        $fakeIPv4.Routes = @([pscustomobject]@{ NextHop = '0.0.0.0' })
        $fakeIPv4.NameServer = ''
        $settings = [pscustomobject]@{
            IPAddress    = '10.20.67.2'
            PrefixLength = 24
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Description = 'Intel(R) Ethernet' }
                Change = [pscustomobject]@{ IPv4Settings = $settings }
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0
        $result.Messages | Should -Be @(
            ("Network card with description 'Intel(R) Ethernet' is " +
                'already correct')
        )
        Should -Invoke Remove-NetIPAddress -Times 0 -Exactly
        Should -Invoke New-NetIPAddress -Times 0 -Exactly
    }
    It 'switches a static card back to DHCP and makes hand-set DNS automatic' {
        $fakeIPv4.Dhcp = 'Disabled'
        $fakeIPv4.NameServer = '10.75.38.23'
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                Change = [pscustomobject]@{
                    IPv4Settings = [pscustomobject]@{ Dhcp = $true }
                }
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Remove-NetIPAddress -Times 1 -Exactly
        Should -Invoke Set-NetIPInterface -Times 1 -Exactly -ParameterFilter {
            $Dhcp -eq 'Enabled'
        }
        Should -Invoke Set-DnsClientServerAddress -ParameterFilter {
            $ResetServerAddresses
        } -Times 1 -Exactly
        Should -Invoke New-NetIPAddress -Times 0 -Exactly
    }
    It 'makes hand-set DNS automatic on a card that already uses DHCP' {
        $fakeIPv4.NameServer = '10.75.38.23'
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                Change = [pscustomobject]@{
                    IPv4Settings = [pscustomobject]@{ Dhcp = $true }
                }
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        $result.Messages | Should -Be @(
            "Network card 'Ethernet' now gets its DNS servers from DHCP"
        )
        Should -Invoke Set-NetIPInterface -Times 0 -Exactly
        Should -Invoke Set-DnsClientServerAddress -ParameterFilter {
            $ResetServerAddresses
        } -Times 1 -Exactly
    }
    It 'sets the DNS servers that DNSServers lists, with or without DHCP' {
        $fakeIPv4.NameServer = '10.99.99.99'
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                Change = [pscustomobject]@{
                    IPv4Settings = [pscustomobject]@{
                        Dhcp       = $true
                        DNSServers = @('10.75.38.23', '10.75.38.22')
                    }
                }
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Set-NetIPInterface -Times 0 -Exactly
        Should -Invoke Set-DnsClientServerAddress -Times 1 -Exactly `
            -ParameterFilter {
            -not $ResetServerAddresses -and
            ($ServerAddresses -join ',') -eq '10.75.38.23,10.75.38.22'
        }

        # The same when the card is switched from a static address
        $fakeIPv4.Dhcp = 'Disabled'
        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Set-NetIPInterface -Times 1 -Exactly -ParameterFilter {
            $Dhcp -eq 'Enabled'
        }
        Should -Invoke Set-DnsClientServerAddress -Times 0 -Exactly `
            -ParameterFilter { $ResetServerAddresses }
    }
    It 'leaves a DHCP card alone when it should use DHCP' {
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                Change = [pscustomobject]@{
                    IPv4Settings = [pscustomobject]@{ Dhcp = $true }
                }
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Messages | Should -Be @(
            "Network card 'Ethernet' is already correct"
        )
        Should -Invoke Set-NetIPInterface -Times 0 -Exactly
    }
    It 'names how a missing card was searched for' {
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'LAN' }
                Change = [pscustomobject]@{}
            }
            [pscustomobject]@{
                FindBy = [pscustomobject]@{
                    Name        = 'Ethernet'
                    Description = 'Intel'
                }
                Change = [pscustomobject]@{}
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            ("Failed to configure network card 'LAN': no network card " +
                "found with Name 'LAN'; names: Ethernet, Wi-Fi")
            ("Failed to configure network card 'Ethernet': FindBy has " +
                'more than one of Description, Name and OnlyCard')
        )
    }
    It ('renames the only physical card, ignoring VPN and virtual ' +
        'adapters, and refuses when there are no or several') {
        $cards = @(
            [pscustomobject]@{
                Name                 = 'Ethernet 3'
                InterfaceDescription = 'Realtek PCIe GbE'
                InterfaceIndex       = 7
                HardwareInterface    = $true
            }
            [pscustomobject]@{
                Name                 = 'VPN'
                InterfaceDescription = 'Fortinet Virtual Ethernet Adapter'
                InterfaceIndex       = 9
                HardwareInterface    = $false
            }
        )
        Mock Get-NetAdapter { $cards }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = $true }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
        )
        $importParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }

        $result = . $scriptPath @importParams

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Ethernet 3' -and $NewName -eq 'LAN'
        }

        $cards[1].HardwareInterface = $true
        $result = . $scriptPath @importParams
        $result.Errors | Should -Be @(
            "Failed to configure network card 'LAN': FindBy OnlyCard: " +
            'this computer has 2 physical network cards (''Ethernet 3'' ' +
            '(Realtek PCIe GbE), ''VPN'' (Fortinet Virtual Ethernet ' +
            'Adapter)); use Description or Name instead'
        )

        $cards[0].HardwareInterface = $false
        $cards[1].HardwareInterface = $false
        $data[0].Change = [pscustomobject]@{}
        $result = . $scriptPath @importParams
        $result.Errors | Should -Be @(
            'Failed to configure network card (the only physical card): ' +
            'FindBy OnlyCard: this computer has no physical network card'
        )
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly
    }
    It 'accepts the text true for OnlyCard and ignores an empty OnlyCard' {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet 3'
                InterfaceDescription = 'Realtek PCIe GbE'
                InterfaceIndex       = 7
                HardwareInterface    = $true
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = 'true' }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
            [pscustomobject]@{
                FindBy = [pscustomobject]@{
                    OnlyCard = ''
                    Name     = 'Ethernet 3'
                }
                Change = [pscustomobject]@{}
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count |
            Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Ethernet 3' -and $NewName -eq 'LAN'
        }
    }
    It ('finds the only Wi-Fi or wired card of a laptop, never counting ' +
        'Bluetooth or VPN adapters') {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet Connection'
                InterfaceIndex       = 7
                HardwareInterface    = $true
                NdisPhysicalMedium   = 14
            }
            [pscustomobject]@{
                Name                 = 'Wi-Fi'
                InterfaceDescription = 'Intel(R) Wi-Fi 6 AX201'
                InterfaceIndex       = 8
                HardwareInterface    = $true
                NdisPhysicalMedium   = 9
            }
            [pscustomobject]@{
                Name                 = 'Bluetooth Network Connection'
                InterfaceDescription = 'Bluetooth Device (PAN)'
                InterfaceIndex       = 10
                HardwareInterface    = $true
                NdisPhysicalMedium   = 10
            }
            [pscustomobject]@{
                Name                 = 'VPN'
                InterfaceDescription = 'Fortinet Virtual Ethernet Adapter'
                InterfaceIndex       = 11
                HardwareInterface    = $false
                NdisPhysicalMedium   = 14
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = 'Wired' }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = 'WiFi' }
                Change = [pscustomobject]@{ NewName = 'WLAN' }
            }
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = $true }
                Change = [pscustomobject]@{}
            }
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = 'Cable' }
                Change = [pscustomobject]@{}
            }
        )
        $importParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }

        $result = . $scriptPath @importParams

        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Ethernet' -and $NewName -eq 'LAN'
        }
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Wi-Fi' -and $NewName -eq 'WLAN'
        }
        $result.Errors | Should -Be @(
            ('Failed to configure network card (the only physical card): ' +
                'FindBy OnlyCard: this computer has 2 physical network ' +
                "cards ('Ethernet' (Intel(R) Ethernet Connection), 'Wi-Fi' " +
                '(Intel(R) Wi-Fi 6 AX201)); use Description or Name instead')
            ('Failed to configure network card (the only Cable card): ' +
                "FindBy OnlyCard 'Cable' is unknown; use true, 'WiFi', " +
                "'Wired' or 'Mobile'")
        )
    }
    It 'finds the only mobile broadband card, not the Wi-Fi or wired card' {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet Connection'
                InterfaceIndex       = 7
                HardwareInterface    = $true
                NdisPhysicalMedium   = 14
            }
            [pscustomobject]@{
                Name                 = 'Wi-Fi'
                InterfaceDescription = 'Intel(R) Wi-Fi 6 AX201'
                InterfaceIndex       = 8
                HardwareInterface    = $true
                NdisPhysicalMedium   = 9
            }
            [pscustomobject]@{
                Name                 = 'Cellular'
                InterfaceDescription = 'Mobile Broadband Adapter'
                InterfaceIndex       = 9
                HardwareInterface    = $true
                NdisPhysicalMedium   = 8
            }
            [pscustomobject]@{
                Name                 = 'WiMax'
                InterfaceDescription = 'Virtual WiMax'
                InterfaceIndex       = 12
                HardwareInterface    = $false
                NdisPhysicalMedium   = 12
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = 'Mobile' }
                Change = [pscustomobject]@{ NewName = 'MOBILE' }
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Cellular' -and $NewName -eq 'MOBILE'
        }
    }
    It 'reports a missing and an ambiguous mobile broadband card' {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet Connection'
                InterfaceIndex       = 7
                HardwareInterface    = $true
                NdisPhysicalMedium   = 14
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = 'Mobile' }
                Change = [pscustomobject]@{ NewName = 'MOBILE' }
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors | Should -Be @(
            "Failed to configure network card 'MOBILE': FindBy OnlyCard: " +
            'this computer has no mobile broadband network card'
        )

        Mock Get-NetAdapter {
            foreach ($index in 1, 2) {
                [pscustomobject]@{
                    Name                 = "Cellular $index"
                    InterfaceDescription = "Modem $index"
                    InterfaceIndex       = 20 + $index
                    HardwareInterface    = $true
                    NdisPhysicalMedium   = 8
                }
            }
        }

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors[0] | Should -BeLike (
            "*this computer has 2 mobile broadband network cards ('Cellular " +
            "1' (Modem 1), 'Cellular 2' (Modem 2)); use Description or Name " +
            'instead'
        )
    }
    It ('does not count a mobile broadband card as the wired card, only as ' +
        'a physical card') {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet Connection'
                InterfaceIndex       = 7
                HardwareInterface    = $true
                NdisPhysicalMedium   = 14
            }
            [pscustomobject]@{
                Name                 = 'Cellular'
                InterfaceDescription = 'Mobile Broadband Adapter'
                InterfaceIndex       = 9
                HardwareInterface    = $true
                NdisPhysicalMedium   = 8
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = 'Wired' }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = $true }
                Change = [pscustomobject]@{}
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Ethernet' -and $NewName -eq 'LAN'
        }
        $result.Errors.Count | Should -Be 1
        $result.Errors[0] | Should -BeLike '*this computer has 2 physical*'
    }
    It 'reports a missing Wi-Fi card' {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet Connection'
                InterfaceIndex       = 7
                HardwareInterface    = $true
                NdisPhysicalMedium   = 14
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ OnlyCard = 'WiFi' }
                Change = [pscustomobject]@{ NewName = 'WLAN' }
            }
        )
        $importParams = @{
            Action     = 'Import'
            Data       = $data
            RootFolder = $TestDrive
        }

        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure network card 'WLAN': FindBy OnlyCard: " +
            'this computer has no Wi-Fi network card'
        )
        Should -Invoke Rename-NetAdapter -Times 0 -Exactly
    }
    It 'finds a renamed card by its new name in a later entry' {
        $cards = @(
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet'
                InterfaceIndex       = 7
                InterfaceGuid        = '{GUID-7}'
            }
        )
        # Like the real cmdlet, every call returns a snapshot
        Mock Get-NetAdapter { $cards | ForEach-Object { $_.PSObject.Copy() } }
        Mock Rename-NetAdapter { $cards[0].Name = $NewName }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'LAN' }
                Change = [pscustomobject]@{ NewName = 'Office LAN' }
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $NewName -eq 'Office LAN'
        }
        $cards[0].Name | Should -Be 'Office LAN'
    }
    It 'renames a card found by FindBy.Name' {
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
        )

        $importParams = @{

            Action     = 'Import'

            Data       = $data

            RootFolder = $TestDrive

        }

        $null = . $scriptPath @importParams

        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Ethernet' -and $NewName -eq 'LAN'
        }
    }
    It 'renames a card whose name contains wildcard characters as that card' {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'LAN [1]'
                InterfaceDescription = 'Intel(R) Ethernet'
                InterfaceIndex       = 7
                InterfaceGuid        = '{GUID-7}'
            }
        }
        $data = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'LAN [1]' }
                Change = [pscustomobject]@{ NewName = 'LAN' }
            }
        )

        $result = . $scriptPath -Action Import -Data $data -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.InterfaceIndex -eq 7 -and -not $Name
        }
    }
    It ('exports a static card with its gateway and hand-set DNS, and a ' +
        'DHCP card as Dhcp true') {
        Mock Get-NetIPInterface {
            [pscustomobject]@{ Dhcp = 'Disabled' }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }
        Mock Get-NetIPAddress {
            [pscustomobject]@{
                IPAddress    = '10.20.67.2'
                PrefixLength = 24
                PrefixOrigin = 'Manual'
            }
            [pscustomobject]@{
                IPAddress    = '10.20.67.3'
                PrefixLength = 24
                PrefixOrigin = 'Manual'
            }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }
        Mock Get-NetRoute {
            [pscustomobject]@{ NextHop = '10.20.67.254' }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $DestinationPrefix -eq '0.0.0.0/0' }
        $fakeIPv4.NameServer = '10.75.38.23,10.75.38.22'

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0

        $static = $result.Data |
        Where-Object { $_.Change.NewName -eq 'Ethernet' }
        $static.FindBy.Description | Should -Be 'Intel(R) Ethernet'
        @($static.FindBy.Keys) | Should -Be @('Description')
        $static.Change.IPv4Settings.IPAddress | Should -Be (
            "{{ipv4address:IP address of network card 'Ethernet' (was 10.20.67.2)}}"
        )
        $static.Change.IPv4Settings.PrefixLength | Should -Be 24
        $static.Change.IPv4Settings.DefaultGateway |
        Should -Be '10.20.67.254'
        $static.Change.IPv4Settings.DNSServers |
        Should -Be @('10.75.38.23', '10.75.38.22')

        $dhcp = (
            $result.Data | Where-Object { $_.Change.NewName -eq 'Wi-Fi' }
        ).Change.IPv4Settings
        $dhcp.Dhcp | Should -BeTrue
        @($dhcp.Keys) | Should -Not -Contain 'IPAddress'

        $result.Messages | Should -Be @(
            'Exported Network cards'
            ("Network card 'Ethernet' has the static IPv4 address " +
                '10.20.67.2; it was exported as a placeholder, so the ' +
                'restore asks for the address')
            ("Network card 'Ethernet' has 2 IPv4 addresses; only " +
                '10.20.67.2 was exported')
        )
    }
    It ('exports the address on the subnet of the default gateway, not just ' +
        'the first one listed') {
        Mock Get-NetIPInterface {
            [pscustomobject]@{ Dhcp = 'Disabled' }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }
        Mock Get-NetIPAddress {
            [pscustomobject]@{
                IPAddress    = '172.16.0.5'
                PrefixLength = 24
                PrefixOrigin = 'Manual'
            }
            [pscustomobject]@{
                IPAddress    = '10.20.67.3'
                PrefixLength = 24
                PrefixOrigin = 'Manual'
            }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }
        Mock Get-NetRoute {
            [pscustomobject]@{ NextHop = '10.20.67.254' }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $DestinationPrefix -eq '0.0.0.0/0' }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $static = (
            $result.Data | Where-Object { $_.Change.NewName -eq 'Ethernet' }
        ).Change.IPv4Settings
        $static.IPAddress | Should -Be (
            "{{ipv4address:IP address of network card 'Ethernet' (was 10.20.67.3)}}"
        )
        $static.DefaultGateway | Should -Be '10.20.67.254'
        $result.Messages | Should -Contain (
            "Network card 'Ethernet' has 2 IPv4 addresses; only " +
            '10.20.67.3 was exported'
        )
    }
    It 'exports no IP settings for a card with neither DHCP nor an address' {
        Mock Get-NetIPInterface {
            [pscustomobject]@{ Dhcp = 'Disabled' }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }
        Mock Get-NetIPAddress {} -ParameterFilter {
            $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4'
        }
        Mock Get-NetRoute {} -ParameterFilter {
            $InterfaceIndex -eq 7 -and $DestinationPrefix -eq '0.0.0.0/0'
        }
        $fakeIPv4.NameServer = '10.75.38.23'

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $unconfigured = (
            $result.Data | Where-Object { $_.Change.NewName -eq 'Ethernet' }
        ).Change
        @($unconfigured.Keys) | Should -Not -Contain 'IPv4Settings'
        $result.Errors.Count | Should -Be 0
    }
    It 'exports a static address placeholder that New answer file.ps1 lists' {
        Mock Get-NetIPInterface {
            [pscustomobject]@{ Dhcp = 'Disabled' }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }
        Mock Get-NetIPAddress {
            [pscustomobject]@{
                IPAddress    = '192.168.1.20'
                PrefixLength = 24
                PrefixOrigin = 'Manual'
            }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        Import-Module (
            "$PSScriptRoot\..\Common\Configuration.psm1"
        ) -Force
        $fakeConfigurationPath = Join-Path $TestDrive 'exported network.json'
        $fakeAnswerPath = Join-Path $TestDrive 'exported network.answers.json'
        Write-ConfigurationHC @{
            SchemaVersion = 3
            Items         = @{ NetworkCards = $result.Data }
        } $fakeConfigurationPath

        $answerFileParams = @{
            ConfigurationFile = $fakeConfigurationPath
            AnswerFile        = $fakeAnswerPath
        }
        $answerFileScript = "$PSScriptRoot\..\Scripts\New answer file.ps1"
        $null = & $answerFileScript @answerFileParams

        $answers = (
            Get-Content -LiteralPath $fakeAnswerPath -Raw | ConvertFrom-Json
        ).Answers
        @($answers.PSObject.Properties.Name) | Should -Be @(
            "{{ipv4address:IP address of network card 'Ethernet' (was 192.168.1.20)}}"
        )
    }
    It ('exports the category and DNS suffix of each card by interface ' +
        'index and reads its IPv4 settings once') {
        Mock Get-DnsClient {
            [pscustomobject]@{
                InterfaceIndex           = 7
                ConnectionSpecificSuffix = 'lan.example'
            }
            [pscustomobject]@{
                InterfaceIndex           = 8
                ConnectionSpecificSuffix = 'wifi.example'
            }
        }
        Mock Get-NetConnectionProfile {
            [pscustomobject]@{
                InterfaceAlias  = 'Wi-Fi'
                InterfaceIndex  = 8
                NetworkCategory = 'Public'
            }
            [pscustomobject]@{
                InterfaceAlias  = 'Ethernet'
                InterfaceIndex  = 7
                NetworkCategory = 'Private'
            }
            [pscustomobject]@{
                InterfaceAlias  = 'Ethernet'
                InterfaceIndex  = 7
                NetworkCategory = 'DomainAuthenticated'
            }
        }
        Mock Get-NetIPInterface {
            [pscustomobject]@{ Dhcp = 'Disabled' }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }
        Mock Get-NetIPAddress {
            [pscustomobject]@{
                IPAddress    = '192.168.1.20'
                PrefixLength = 24
                PrefixOrigin = 'Manual'
            }
        } -ParameterFilter { $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv4' }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0
        $ethernet, $wifi = @($result.Data.Change)
        $ethernet.NetworkCategory | Should -Be 'Private'
        $ethernet.DnsSuffix | Should -Be 'lan.example'
        $wifi.NetworkCategory | Should -Be 'Public'
        $wifi.DnsSuffix | Should -Be 'wifi.example'
        Should -Invoke Get-NetIPInterface -Times 2 -Exactly -ParameterFilter {
            $AddressFamily -eq 'IPv4'
        }
        Should -Invoke Get-NetIPAddress -Times 2 -Exactly -ParameterFilter {
            $AddressFamily -eq 'IPv4'
        }
    }
    It ('exports the category as text, and as empty text for a card ' +
        'without a connection profile') {
        Mock Get-NetConnectionProfile {
            [pscustomobject]@{
                InterfaceAlias  = 'Ethernet'
                InterfaceIndex  = 7
                NetworkCategory = [DayOfWeek]::Monday
            }
        }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $ethernet, $wifi = @($result.Data.Change)
        $ethernet.NetworkCategory | Should -BeOfType [string]
        $ethernet.NetworkCategory | Should -Be 'Monday'
        $wifi.NetworkCategory | Should -BeOfType [string]
        $wifi.NetworkCategory | Should -Be ''
    }
    It 'does not export the DomainAuthenticated category' {
        Mock Get-NetConnectionProfile {
            [pscustomobject]@{
                InterfaceAlias  = 'Ethernet'
                InterfaceIndex  = 7
                NetworkCategory = 'DomainAuthenticated'
            }
        }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        @($result.Data.Change)[0].NetworkCategory | Should -Be ''
    }
}

Describe 'DNS registration, NetBIOS and IPv6' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\Network cards import export.ps1"
        function Get-NetBiosSettingHC { param($Adapter) }
        function Set-NetBiosSettingHC { param($Adapter, $Setting) }
    }
    BeforeEach {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'LAN'
                InterfaceDescription = 'Intel(R) Ethernet'
                InterfaceIndex       = 7
            }
        }
        Mock Get-DnsClient {
            [pscustomobject]@{
                InterfaceIndex                 = 7
                ConnectionSpecificSuffix       = ''
                RegisterThisConnectionsAddress = $true
                UseSuffixWhenRegistering       = $false
            }
        }
        Mock Get-NetConnectionProfile
        Mock Get-NetIPInterface
        Mock Set-DnsClient
        Mock Get-NetBiosSettingHC { 'Default' }
        Mock Set-NetBiosSettingHC
        Mock Get-NetAdapterBinding { [pscustomobject]@{ Enabled = $true } }
        Mock Enable-NetAdapterBinding
        Mock Disable-NetAdapterBinding
        $importParams = @{
            Action     = 'Import'
            RootFolder = $TestDrive
            Data       = @(
                [pscustomobject]@{
                    FindBy = [pscustomobject]@{ Name = 'LAN' }
                    Change = [pscustomobject]@{
                        RegisterInDns               = $false
                        UseDnsSuffixWhenRegistering = $true
                        NetBios                     = 'Disabled'
                        IPv6Enabled                 = $false
                    }
                }
            )
        }
    }
    It 'changes each setting that differs' {
        $result = . $scriptPath @importParams

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Set-DnsClient -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and
            $RegisterThisConnectionsAddress -eq $false -and
            $null -eq $UseSuffixWhenRegistering
        }
        Should -Invoke Set-DnsClient -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and $UseSuffixWhenRegistering -eq $true
        }
        Should -Invoke Set-NetBiosSettingHC -ParameterFilter {
            $Setting -eq 'Disabled' -and $Adapter.InterfaceIndex -eq 7
        } -Times 1 -Exactly
        Should -Invoke Disable-NetAdapterBinding -ParameterFilter {
            $InterfaceDescription -eq 'Intel(R) Ethernet' -and
            $ComponentID -eq 'ms_tcpip6'
        } -Times 1 -Exactly
        $result.Messages | Should -Be @(
            ("Turned off 'Register this connection's addresses in DNS' " +
                "for network card 'LAN'")
            ("Turned on 'Use this connection's DNS suffix in DNS " +
                "registration' for network card 'LAN'")
            "Disabled IPv6 on network card 'LAN'"
            ("Changed NetBIOS over TCP/IP of network card 'LAN' from " +
                "'Default' to 'Disabled'")
        )
    }
    It 'changes nothing when the settings are already correct' {
        $change = $importParams.Data[0].Change
        $change.RegisterInDns = $true
        $change.UseDnsSuffixWhenRegistering = $false
        $change.NetBios = 'Default'
        $change.IPv6Enabled = $true

        $result = . $scriptPath @importParams

        Should -Invoke Set-DnsClient -Times 0 -Exactly
        Should -Invoke Set-NetBiosSettingHC -Times 0 -Exactly
        Should -Invoke Enable-NetAdapterBinding -Times 0 -Exactly
        Should -Invoke Disable-NetAdapterBinding -Times 0 -Exactly
        $result.Messages | Should -Be @(
            "Network card 'LAN' is already correct"
        )
    }
    It 'matches the description literally when reading and changing IPv6' {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'LAN'
                InterfaceDescription = '[v]mxnet3 Ethernet *?'
                InterfaceIndex       = 7
            }
        }
        $expected = '`[v`]mxnet3 Ethernet `*`?'

        $null = . $scriptPath -Action Export -RootFolder $TestDrive
        $result = . $scriptPath @importParams

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        Should -Invoke Get-NetAdapterBinding -Times 3 -Exactly -ParameterFilter {
            $InterfaceDescription -eq $expected
        }
        Should -Invoke Disable-NetAdapterBinding -Times 1 -Exactly -ParameterFilter {
            $InterfaceDescription -eq $expected
        }
    }
    It 'exports DNS registration, NetBIOS and IPv6' {
        Mock Get-NetBiosSettingHC { 'Disabled' }
        Mock Get-NetAdapterBinding { [pscustomobject]@{ Enabled = $false } }

        $result = . $scriptPath -Action Export -RootFolder $TestDrive

        $change = @($result.Data)[0].Change
        $change.RegisterInDns | Should -BeTrue
        $change.UseDnsSuffixWhenRegistering | Should -BeFalse
        $change.NetBios | Should -Be 'Disabled'
        $change.IPv6Enabled | Should -BeFalse
    }
}

Describe 'Keeping the old IPv4 settings when a change fails' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\Network cards import export.ps1"
        # The real cmdlet only accepts CIM instances, not the fake cards
        function Rename-NetAdapter { param($InputObject, $Name, $NewName) }
    }
    BeforeEach {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet'
                InterfaceIndex       = 7
                InterfaceGuid        = '{GUID-7}'
            }
            [pscustomobject]@{
                Name                 = 'Wi-Fi'
                InterfaceDescription = 'Wireless'
                InterfaceIndex       = 8
                InterfaceGuid        = '{GUID-8}'
            }
        }
        Mock Get-DnsClient
        Mock Get-NetConnectionProfile
        Mock Rename-NetAdapter

        # One card whose settings change as the mocked cmdlets are called
        $fakeCard = @{
            Dhcp          = 'Disabled'
            Addresses     = @(
                [pscustomobject]@{
                    IPAddress    = '10.20.67.2'
                    PrefixLength = 24
                    PrefixOrigin = 'Manual'
                }
            )
            Gateways      = @('10.20.67.254')
            NameServer    = '10.75.38.23'
            FailAddresses = @('10.20.67.9')
            FailDhcp      = $false
            FailDns       = $false
            # Windows can remove the default route together with the address
            DropRoutes    = $false
        }
        Mock Get-NetIPInterface {
            [pscustomobject]@{ Dhcp = $fakeCard.Dhcp }
        }
        Mock Get-NetIPAddress { $fakeCard.Addresses }
        Mock Get-NetRoute {
            $fakeCard.Gateways |
            ForEach-Object { [pscustomobject]@{ NextHop = $_ } }
        }
        Mock Get-ItemProperty
        Mock Get-ItemProperty {
            [pscustomobject]@{ NameServer = $fakeCard.NameServer }
        } -ParameterFilter {
            $LiteralPath -like '*\Tcpip\Parameters\Interfaces\{GUID-7}'
        }
        Mock Set-NetIPInterface {
            if ($fakeCard.FailDhcp -and $Dhcp -eq 'Enabled') {
                throw 'DHCP is blocked by policy'
            }
            $fakeCard.Dhcp = [string]$Dhcp
        }
        Mock Remove-NetIPAddress {
            $fakeCard.Addresses = @(
                $fakeCard.Addresses |
                Where-Object { $IPAddress -and $_.IPAddress -ne $IPAddress }
            )
            if ($fakeCard.DropRoutes) { $fakeCard.Gateways = @() }
        }
        Mock Remove-NetRoute {
            if (-not @($fakeCard.Gateways).Count) {
                throw 'No matching MSFT_NetRoute objects found'
            }
            $fakeCard.Gateways = @(
                $fakeCard.Gateways |
                Where-Object { $NextHop -and $_ -ne $NextHop }
            )
        }
        Mock New-NetIPAddress {
            if ($fakeCard.FailAddresses -contains $IPAddress) {
                throw "The address $IPAddress is already in use"
            }
            $fakeCard.Addresses += [pscustomobject]@{
                IPAddress    = $IPAddress
                PrefixLength = $PrefixLength
                PrefixOrigin = 'Manual'
            }
            if ($DefaultGateway) {
                $fakeCard.Gateways += $DefaultGateway
            }
        }
        Mock New-NetRoute {
            $fakeCard.Gateways += $NextHop
        }
        Mock Set-DnsClientServerAddress {
            if ($fakeCard.FailDns -and $ServerAddresses) {
                if ($ServerAddresses -notcontains '10.75.38.23') {
                    throw 'DNS server is not reachable'
                }
            }
            $fakeCard.NameServer = if ($ResetServerAddresses) { '' }
            else { $ServerAddresses -join ',' }
        }

        $fakeStaticSettings = [pscustomobject]@{
            IPAddress      = '10.20.67.9'
            PrefixLength   = 24
            DefaultGateway = '10.20.67.254'
        }
        $fakeData = @(
            [pscustomobject]@{
                FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                Change = [pscustomobject]@{
                    IPv4Settings = $fakeStaticSettings
                }
            }
        )
    }
    It ('adds the old static address and gateway back when the new ' +
        'address fails') {
        $importParams = @{
            Action     = 'Import'
            Data       = $fakeData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure network card 'Ethernet': the static " +
            'address 10.20.67.9/24 could not be set: The address ' +
            '10.20.67.9 is already in use; the previous IPv4 settings ' +
            'were restored'
        )

        Should -Invoke New-NetIPAddress -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and
            $IPAddress -eq '10.20.67.2' -and
            $PrefixLength -eq 24
        }

        Should -Invoke New-NetRoute -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and
            $DestinationPrefix -eq '0.0.0.0/0' -and
            $NextHop -eq '10.20.67.254'
        }

        $fakeCard.Dhcp | Should -Be 'Disabled'
        $fakeCard.Addresses.IPAddress | Should -Be @('10.20.67.2')
        $fakeCard.Gateways | Should -Be @('10.20.67.254')
        $result.Messages | Should -BeNullOrEmpty
    }
    It ('does not fail on the default route that Windows removed together ' +
        'with the old address') {
        $fakeCard.DropRoutes = $true
        $fakeCard.FailAddresses = @()
        $fakeData[0].Change.IPv4Settings.IPAddress = '10.20.67.5'

        $result = . $scriptPath -Action Import -Data $fakeData -RootFolder $TestDrive

        $result.Errors.Count | Should -Be 0 -Because ($result.Errors -join '; ')
        $fakeCard.Addresses.IPAddress | Should -Be @('10.20.67.5')
        $fakeCard.Gateways | Should -Be @('10.20.67.254')
    }
    It ('adds the old gateway back when removing the new address removes ' +
        'the shared default route') {
        $fakeCard.DropRoutes = $true
        $fakeCard.FailDns = $true
        $fakeData[0].Change.IPv4Settings.IPAddress = '10.20.67.5'
        $fakeDnsServers = @{
            NotePropertyName  = 'DNSServers'
            NotePropertyValue = @('10.99.99.99')
        }
        $fakeStaticSettings | Add-Member @fakeDnsServers

        $result = . $scriptPath -Action Import -Data $fakeData -RootFolder $TestDrive

        $result.Errors[0] |
            Should -BeLike '*the previous IPv4 settings were restored'
        $fakeCard.Addresses.IPAddress | Should -Be @('10.20.67.2')
        $fakeCard.Gateways | Should -Be @('10.20.67.254')
    }
    It 'keeps the on-link default route of the card when restoring' {
        $fakeCard.Gateways = @('0.0.0.0')
        # The route outlives the failed change, as it can on Windows
        Mock Remove-NetRoute {}

        $result = . $scriptPath -Action Import -Data $fakeData -RootFolder $TestDrive

        $result.Errors[0] |
            Should -BeLike '*the previous IPv4 settings were restored'
        Should -Invoke Remove-NetRoute -Times 0 -Exactly -ParameterFilter {
            $NextHop -eq '0.0.0.0'
        }
        $fakeCard.Gateways | Should -Be @('0.0.0.0')
    }
    It 'turns DHCP on again when the new static address of a DHCP card fails' {
        $fakeCard.Dhcp = 'Enabled'
        $fakeCard.Addresses = @(
            [pscustomobject]@{
                IPAddress    = '192.168.1.50'
                PrefixLength = 24
                PrefixOrigin = 'Dhcp'
            }
        )
        $fakeCard.Gateways = @('192.168.1.1')

        $importParams = @{
            Action     = 'Import'
            Data       = $fakeData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @importParams

        $result.Errors[0] | Should -BeLike (
            '*the static address 10.20.67.9/24 could not be set: *; ' +
            'the previous IPv4 settings were restored'
        )

        Should -Invoke Set-NetIPInterface -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and $Dhcp -eq 'Disabled'
        }
        Should -Invoke Set-NetIPInterface -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and $Dhcp -eq 'Enabled'
        }
        $fakeCard.Dhcp | Should -Be 'Enabled'
    }
    It 'removes the new address and restores the old settings when DNS fails' {
        $fakeCard.FailDns = $true
        $fakeDnsServers = @{
            NotePropertyName  = 'DNSServers'
            NotePropertyValue = @('10.99.99.99')
        }
        $fakeStaticSettings | Add-Member @fakeDnsServers

        $fakeData[0].Change.IPv4Settings.IPAddress = '10.20.67.5'

        $importParams = @{
            Action     = 'Import'
            Data       = $fakeData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure network card 'Ethernet': the DNS " +
            'servers 10.99.99.99 could not be set: DNS server is not ' +
            'reachable; the previous IPv4 settings were restored'
        )

        Should -Invoke Remove-NetIPAddress -Times 1 -Exactly -ParameterFilter {
            $InterfaceIndex -eq 7 -and $IPAddress -eq '10.20.67.5'
        }
        Should -Invoke Set-DnsClientServerAddress -ParameterFilter {
            ($ServerAddresses -join ',') -eq '10.75.38.23'
        } -Times 1 -Exactly
        $fakeCard.Addresses.IPAddress | Should -Be @('10.20.67.2')
        $fakeCard.Gateways | Should -Be @('10.20.67.254')
        $fakeCard.NameServer | Should -Be '10.75.38.23'
    }
    It 'says so when restoring fails too and still configures the next card' {
        $fakeCard.FailAddresses = @('10.20.67.9', '10.20.67.2')
        $fakeData += [pscustomobject]@{
            FindBy = [pscustomobject]@{ Name = 'Wi-Fi' }
            Change = [pscustomobject]@{ NewName = 'Wireless LAN' }
        }

        $importParams = @{
            Action     = 'Import'
            Data       = $fakeData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure network card 'Ethernet': the static " +
            'address 10.20.67.9/24 could not be set: The address ' +
            '10.20.67.9 is already in use; restoring the previous ' +
            'settings failed too: the address 10.20.67.2/24 could not ' +
            'be added back: The address 10.20.67.2 is already in use'
        )

        Should -Invoke New-NetRoute -Times 1 -Exactly -ParameterFilter {
            $NextHop -eq '10.20.67.254'
        }
        Should -Invoke Rename-NetAdapter -Times 1 -Exactly -ParameterFilter {
            $InputObject.Name -eq 'Wi-Fi' -and $NewName -eq 'Wireless LAN'
        }
        $result.Messages | Should -Contain (
            "Renamed network card 'Wireless' from 'Wi-Fi' to 'Wireless LAN'"
        )
    }
    It 'restores the static settings when switching to DHCP fails' {
        $fakeCard.FailDhcp = $true
        $fakeData[0].Change.IPv4Settings = [pscustomobject]@{ Dhcp = $true }

        $importParams = @{
            Action     = 'Import'
            Data       = $fakeData
            RootFolder = $TestDrive
        }
        $result = . $scriptPath @importParams

        $result.Errors | Should -Be @(
            "Failed to configure network card 'Ethernet': DHCP could not " +
            'be enabled: DHCP is blocked by policy; the previous IPv4 ' +
            'settings were restored'
        )

        Should -Invoke New-NetIPAddress -Times 1 -Exactly -ParameterFilter {
            $IPAddress -eq '10.20.67.2' -and $PrefixLength -eq 24
        }
        Should -Invoke New-NetRoute -Times 1 -Exactly -ParameterFilter {
            $NextHop -eq '10.20.67.254'
        }
        Should -Invoke Set-DnsClientServerAddress -Times 0 -Exactly
        $fakeCard.Dhcp | Should -Be 'Disabled'
        $fakeCard.Addresses.IPAddress | Should -Be @('10.20.67.2')
        $fakeCard.Gateways | Should -Be @('10.20.67.254')
        $fakeCard.NameServer | Should -Be '10.75.38.23'
    }
}

Describe 'IPv6 settings and the IPv4 and IPv6 protocols' {
    BeforeAll {
        $scriptPath = "$PSScriptRoot\..\Scripts\Network cards import export.ps1"
        function Get-NetBiosSettingHC { param($Adapter) }
        function Set-NetBiosSettingHC { param($Adapter, $Setting) }
    }
    BeforeEach {
        Mock Get-NetAdapter {
            [pscustomobject]@{
                Name                 = 'Ethernet'
                InterfaceDescription = 'Intel(R) Ethernet'
                InterfaceIndex       = 7
                InterfaceGuid        = '{GUID-7}'
            }
        }
        Mock Get-DnsClient
        Mock Get-NetConnectionProfile
        Mock Get-NetBiosSettingHC { 'Default' }
        Mock Set-NetBiosSettingHC

        # One card with an IPv4 and an IPv6 side that change as the mocked
        # cmdlets are called. The IPv6 side starts automatic: a link-local
        # address and an address from a router advertisement, which are not
        # settings of the card.
        $card = @{
            IPv4          = @{
                Present         = $true
                Dhcp            = 'Enabled'
                RouterDiscovery = 'Disabled'
                Addresses       = @(
                    [pscustomobject]@{
                        IPAddress    = '192.168.1.50'
                        PrefixLength = 24
                        PrefixOrigin = 'Dhcp'
                    }
                )
                Routes          = @(
                    [pscustomobject]@{
                        NextHop  = '192.168.1.1'
                        Protocol = 'NetMgmt'
                    }
                )
                NameServer      = ''
            }
            IPv6          = @{
                Present         = $true
                Dhcp            = 'Enabled'
                RouterDiscovery = 'Enabled'
                Addresses       = @(
                    [pscustomobject]@{
                        IPAddress    = 'fe80::1234'
                        PrefixLength = 64
                        PrefixOrigin = 'WellKnown'
                    }
                    [pscustomobject]@{
                        IPAddress    = '2001:db8:1::5'
                        PrefixLength = 64
                        PrefixOrigin = 'RouterAdvertisement'
                    }
                )
                Routes          = @(
                    [pscustomobject]@{
                        NextHop  = 'fe80::1'
                        Protocol = 'RouterAdvertisement'
                    }
                )
                NameServer      = ''
            }
            Bindings      = @{ ms_tcpip = $true; ms_tcpip6 = $true }
            Calls         = [System.Collections.Generic.List[string]]::new()
            FailAddresses = @()
            FailMode      = ''
        }
        $staticIPv6 = @{
            Present         = $true
            Dhcp            = 'Disabled'
            RouterDiscovery = 'Disabled'
            Addresses       = @(
                [pscustomobject]@{
                    IPAddress    = 'fe80::1234'
                    PrefixLength = 64
                    PrefixOrigin = 'WellKnown'
                }
                [pscustomobject]@{
                    IPAddress    = '2001:db8:10::10'
                    PrefixLength = 64
                    PrefixOrigin = 'Manual'
                }
            )
            Routes          = @(
                [pscustomobject]@{ NextHop = 'fe80::1'; Protocol = 'NetMgmt' }
            )
            NameServer      = '2001:db8::53'
        }

        Mock Get-NetIPInterface {
            # The parameter is an enum, not text
            $side = $card[[string]$AddressFamily]
            if ($side.Present) {
                [pscustomobject]@{
                    Dhcp            = $side.Dhcp
                    RouterDiscovery = $side.RouterDiscovery
                }
            }
        }
        Mock Get-NetIPAddress { $card[[string]$AddressFamily].Addresses }
        Mock Get-NetRoute {
            $family = if ($DestinationPrefix -eq '::/0') { 'IPv6' }
            else { 'IPv4' }
            $card.$family.Routes
        }
        Mock Get-ItemProperty
        Mock Get-ItemProperty {
            [pscustomobject]@{ NameServer = $card.IPv4.NameServer }
        } -ParameterFilter {
            $LiteralPath -like '*\Tcpip\Parameters\Interfaces\{GUID-7}'
        }
        Mock Get-ItemProperty {
            [pscustomobject]@{ NameServer = $card.IPv6.NameServer }
        } -ParameterFilter {
            $LiteralPath -like '*\Tcpip6\Parameters\Interfaces\{GUID-7}'
        }
        Mock Set-NetIPInterface {
            $side = $card[[string]$AddressFamily]
            $card.Calls.Add("mode $AddressFamily $Dhcp $RouterDiscovery")
            if ($card.FailMode -and $Dhcp -eq $card.FailMode) {
                throw "$AddressFamily DHCP is blocked"
            }
            $side.Dhcp = [string]$Dhcp
            if ($RouterDiscovery) {
                $side.RouterDiscovery = [string]$RouterDiscovery
            }
        }
        Mock Remove-NetIPAddress {
            if ($IPAddress) {
                $family = if ($IPAddress -like '*:*') { 'IPv6' } else { 'IPv4' }
                $card.$family.Addresses = @(
                    $card.$family.Addresses |
                    Where-Object { $_.IPAddress -ne $IPAddress }
                )
            }
            else {
                $card[[string]$AddressFamily].Addresses = @()
            }
        }
        Mock Remove-NetRoute {
            $family = if ($DestinationPrefix -eq '::/0') { 'IPv6' }
            else { 'IPv4' }
            if (-not @($card.$family.Routes).Count) {
                throw 'No matching MSFT_NetRoute objects found'
            }
            $card.$family.Routes = @(
                $card.$family.Routes |
                Where-Object { $NextHop -and $_.NextHop -ne $NextHop }
            )
        }
        Mock New-NetIPAddress {
            $side = $card[[string]$AddressFamily]
            if ($card.FailAddresses -contains $IPAddress) {
                throw "The address $IPAddress is already in use"
            }
            $side.Addresses += [pscustomobject]@{
                IPAddress    = $IPAddress
                PrefixLength = $PrefixLength
                PrefixOrigin = 'Manual'
            }
            if ($DefaultGateway) {
                $side.Routes += [pscustomobject]@{
                    NextHop  = $DefaultGateway
                    Protocol = 'NetMgmt'
                }
            }
        }
        Mock New-NetRoute {
            $family = if ($DestinationPrefix -eq '::/0') { 'IPv6' }
            else { 'IPv4' }
            $card.$family.Routes += [pscustomobject]@{
                NextHop  = $NextHop
                Protocol = 'NetMgmt'
            }
        }
        Mock Set-DnsClientServerAddress {
            if ($ResetServerAddresses) {
                $card.IPv4.NameServer = ''
                $card.IPv6.NameServer = ''
                return
            }
            $card.IPv4.NameServer = @(
                $ServerAddresses | Where-Object { $_ -notlike '*:*' }
            ) -join ','
            $card.IPv6.NameServer = @(
                $ServerAddresses | Where-Object { $_ -like '*:*' }
            ) -join ','
        }
        Mock Get-NetAdapterBinding {
            [pscustomobject]@{ Enabled = $card.Bindings[$ComponentID] }
        }
        Mock Enable-NetAdapterBinding {
            $card.Calls.Add("binding $ComponentID on")
            $card.Bindings[$ComponentID] = $true
            if ($ComponentID -eq 'ms_tcpip6') { $card.IPv6.Present = $true }
        }
        Mock Disable-NetAdapterBinding {
            $card.Calls.Add("binding $ComponentID off")
            $card.Bindings[$ComponentID] = $false
        }

        $importCard = {
            param($change)
            . $scriptPath -Action Import -RootFolder $TestDrive -Data @(
                [pscustomobject]@{
                    FindBy = [pscustomobject]@{ Name = 'Ethernet' }
                    Change = [pscustomobject]$change
                }
            )
        }
    }
    Context 'Applying IPv6Settings' {
        It ('gives an automatic card a static IPv6 address, gateway and ' +
            'DNS servers, and leaves IPv4 and the link-local address alone') {
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    IPAddress      = '2001:db8:10::10'
                    PrefixLength   = 64
                    DefaultGateway = 'fe80::1'
                    DNSServers     = @('2001:db8::53', '2001:db8::54')
                }
            }

            $result.Errors.Count | Should -Be 0 -Because (
                $result.Errors -join '; '
            )
            $result.Messages | Should -Be @(
                ("Network card 'Ethernet' now has the static IPv6 address " +
                    '2001:db8:10::10/64 with default gateway fe80::1')
                ("Network card 'Ethernet' now uses the IPv6 DNS servers " +
                    '2001:db8::53, 2001:db8::54')
            )
            Should -Invoke Set-NetIPInterface -Times 1 -Exactly `
                -ParameterFilter {
                $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv6' -and
                $Dhcp -eq 'Disabled' -and $RouterDiscovery -eq 'Disabled'
            }
            Should -Invoke New-NetIPAddress -Times 1 -Exactly -ParameterFilter {
                $InterfaceIndex -eq 7 -and $AddressFamily -eq 'IPv6' -and
                $IPAddress -eq '2001:db8:10::10' -and
                $PrefixLength -eq 64 -and $DefaultGateway -eq 'fe80::1'
            }
            Should -Invoke Set-DnsClientServerAddress -Times 1 -Exactly `
                -ParameterFilter {
                ($ServerAddresses -join ',') -eq '2001:db8::53,2001:db8::54'
            }
            Should -Invoke Remove-NetIPAddress -Times 0 -Exactly
            Should -Invoke Get-NetIPInterface -Times 0 -Exactly `
                -ParameterFilter { $AddressFamily -eq 'IPv4' }
            Should -Invoke Set-NetIPInterface -Times 0 -Exactly `
                -ParameterFilter { $AddressFamily -eq 'IPv4' }
            $card.IPv6.Addresses.IPAddress | Should -Contain 'fe80::1234'
        }
        It ('changes nothing when the static IPv6 settings are already ' +
            'correct, however the addresses are spelled') {
            $card.IPv6 = $staticIPv6
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    IPAddress      = '2001:0DB8:10:0::10'
                    PrefixLength   = 64
                    DefaultGateway = 'FE80::1'
                    DNSServers     = @('2001:DB8::53')
                }
            }

            $result.Errors.Count | Should -Be 0
            $result.Messages | Should -Be @(
                "Network card 'Ethernet' is already correct"
            )
            Should -Invoke Set-NetIPInterface -Times 0 -Exactly
            Should -Invoke New-NetIPAddress -Times 0 -Exactly
            Should -Invoke Remove-NetIPAddress -Times 0 -Exactly
            Should -Invoke Set-DnsClientServerAddress -Times 0 -Exactly
        }
        It ('replaces the static IPv6 address and gateway, and removes only ' +
            'the static address') {
            $card.IPv6 = $staticIPv6
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    IPAddress      = '2001:db8:20::20'
                    PrefixLength   = 48
                    DefaultGateway = '2001:db8:20::1'
                }
            }

            $result.Errors.Count | Should -Be 0 -Because (
                $result.Errors -join '; '
            )
            Should -Invoke Remove-NetIPAddress -Times 1 -Exactly `
                -ParameterFilter { $IPAddress -eq '2001:db8:10::10' }
            Should -Invoke Remove-NetRoute -Times 1 -Exactly -ParameterFilter {
                $DestinationPrefix -eq '::/0'
            }
            Should -Invoke Set-NetIPInterface -Times 0 -Exactly
            $card.IPv6.Addresses.IPAddress |
            Should -Be @('fe80::1234', '2001:db8:20::20')
            $card.IPv6.Routes.NextHop | Should -Be @('2001:db8:20::1')
            # DNS stays as it was without DNSServers
            Should -Invoke Set-DnsClientServerAddress -Times 0 -Exactly
        }
        It ('switches a static IPv6 card to automatic addresses and makes ' +
            'only its own DNS servers automatic') {
            $card.IPv6 = $staticIPv6
            $card.IPv4.NameServer = '10.1.1.1'
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{ Dhcp = $true }
            }

            $result.Errors.Count | Should -Be 0 -Because (
                $result.Errors -join '; '
            )
            $result.Messages | Should -Be @(
                "Network card 'Ethernet' now gets its IPv6 addresses " +
                'automatically'
                "Network card 'Ethernet' now gets its IPv6 DNS servers " +
                'from DHCP'
            )
            Should -Invoke Remove-NetIPAddress -Times 1 -Exactly `
                -ParameterFilter { $IPAddress -eq '2001:db8:10::10' }
            Should -Invoke Set-NetIPInterface -Times 1 -Exactly `
                -ParameterFilter {
                $AddressFamily -eq 'IPv6' -and $Dhcp -eq 'Enabled' -and
                $RouterDiscovery -eq 'Enabled'
            }
            # The reset clears both families, so IPv4 is set again
            Should -Invoke Set-DnsClientServerAddress -Times 1 -Exactly `
                -ParameterFilter { $ResetServerAddresses }
            Should -Invoke Set-DnsClientServerAddress -Times 1 -Exactly `
                -ParameterFilter { ($ServerAddresses -join ',') -eq '10.1.1.1' }
            $card.IPv4.NameServer | Should -Be '10.1.1.1'
            $card.IPv6.NameServer | Should -Be ''
            $card.IPv6.Addresses.IPAddress | Should -Contain 'fe80::1234'
        }
        It ('turns router advertisements on for a card that has DHCPv6 but ' +
            'ignores them') {
            $card.IPv6.RouterDiscovery = 'Disabled'
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{ Dhcp = $true }
            }

            $result.Errors.Count | Should -Be 0
            Should -Invoke Set-NetIPInterface -Times 1 -Exactly `
                -ParameterFilter {
                $AddressFamily -eq 'IPv6' -and $RouterDiscovery -eq 'Enabled'
            }
            $card.IPv6.RouterDiscovery | Should -Be 'Enabled'
        }
        It 'leaves an automatic IPv6 card alone when it should be automatic' {
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{ Dhcp = $true }
            }

            $result.Messages | Should -Be @(
                "Network card 'Ethernet' is already correct"
            )
            Should -Invoke Set-NetIPInterface -Times 0 -Exactly
        }
        It 'reports a card whose IPv6 is off, without touching IPv4' {
            $card.IPv6.Present = $false
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{ Dhcp = $true }
            }

            $result.Errors | Should -Be @(
                "Failed to configure network card 'Ethernet': the card has " +
                'no IPv6 settings'
            )
            Should -Invoke Set-NetIPInterface -Times 0 -Exactly
        }
    }
    Context 'DNS servers of one IP family' {
        It 'keeps the IPv4 DNS servers when setting IPv6 DNS servers' {
            $card.IPv4.NameServer = '10.1.1.1'
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    Dhcp       = $true
                    DNSServers = @('2001:db8::53')
                }
            }

            $result.Errors.Count | Should -Be 0
            $result.Messages | Should -Be @(
                "Network card 'Ethernet' now uses the IPv6 DNS servers " +
                '2001:db8::53'
            )
            Should -Invoke Set-DnsClientServerAddress -Times 1 -Exactly `
                -ParameterFilter {
                ($ServerAddresses -join ',') -eq '10.1.1.1,2001:db8::53'
            }
            $card.IPv4.NameServer | Should -Be '10.1.1.1'
            $card.IPv6.NameServer | Should -Be '2001:db8::53'
        }
        It 'keeps the IPv6 DNS servers when setting IPv4 DNS servers' {
            $card.IPv6.NameServer = '2001:db8::53'
            $result = & $importCard @{
                IPv4Settings = [pscustomobject]@{
                    Dhcp       = $true
                    DNSServers = @('10.2.2.2')
                }
            }

            $result.Errors.Count | Should -Be 0
            $result.Messages | Should -Be @(
                "Network card 'Ethernet' now uses the DNS servers 10.2.2.2"
            )
            Should -Invoke Set-DnsClientServerAddress -Times 1 -Exactly `
                -ParameterFilter {
                ($ServerAddresses -join ',') -eq '10.2.2.2,2001:db8::53'
            }
            $card.IPv6.NameServer | Should -Be '2001:db8::53'
        }
        It 'makes only the IPv6 DNS servers automatic with an empty list' {
            $card.IPv4.NameServer = '10.1.1.1'
            $card.IPv6.NameServer = '2001:db8::53'
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    Dhcp       = $true
                    DNSServers = @()
                }
            }

            $result.Errors.Count | Should -Be 0
            $result.Messages | Should -Be @(
                "Network card 'Ethernet' now gets its IPv6 DNS servers " +
                'automatically'
            )
            $card.IPv4.NameServer | Should -Be '10.1.1.1'
            $card.IPv6.NameServer | Should -Be ''
        }
        It 'does not set IPv6 DNS servers that are already in use' {
            $card.IPv6.NameServer = '2001:db8::53'
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    Dhcp       = $true
                    DNSServers = @('2001:DB8:0::53')
                }
            }

            $result.Messages | Should -Be @(
                "Network card 'Ethernet' is already correct"
            )
            Should -Invoke Set-DnsClientServerAddress -Times 0 -Exactly
        }
    }
    Context 'Keeping the old IPv6 settings when a change fails' {
        It 'adds the old static IPv6 address and gateway back' {
            $card.IPv6 = $staticIPv6
            $card.FailAddresses = @('2001:db8:10::99')
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    IPAddress      = '2001:db8:10::99'
                    PrefixLength   = 64
                    DefaultGateway = 'fe80::1'
                }
            }

            $result.Errors | Should -Be @(
                "Failed to configure network card 'Ethernet': the static " +
                'address 2001:db8:10::99/64 could not be set: The address ' +
                '2001:db8:10::99 is already in use; the previous IPv6 ' +
                'settings were restored'
            )
            $card.IPv6.Dhcp | Should -Be 'Disabled'
            $card.IPv6.RouterDiscovery | Should -Be 'Disabled'
            $card.IPv6.Addresses.IPAddress |
            Should -Be @('fe80::1234', '2001:db8:10::10')
            $card.IPv6.Routes.NextHop | Should -Be @('fe80::1')
            Should -Invoke New-NetRoute -Times 1 -Exactly -ParameterFilter {
                $DestinationPrefix -eq '::/0' -and $NextHop -eq 'fe80::1'
            }
        }
        It 'turns automatic IPv6 and router advertisements on again' {
            $card.FailAddresses = @('2001:db8:10::10')
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    IPAddress    = '2001:db8:10::10'
                    PrefixLength = 64
                }
            }

            $result.Errors[0] | Should -BeLike (
                '*the static address 2001:db8:10::10/64 could not be set: *; ' +
                'the previous IPv6 settings were restored'
            )
            $card.IPv6.Dhcp | Should -Be 'Enabled'
            $card.IPv6.RouterDiscovery | Should -Be 'Enabled'
            Should -Invoke Set-NetIPInterface -Times 1 -Exactly `
                -ParameterFilter {
                $Dhcp -eq 'Enabled' -and $RouterDiscovery -eq 'Enabled'
            }
        }
        It 'restores the static IPv6 settings when switching to automatic fails' {
            $card.IPv6 = $staticIPv6
            $card.FailMode = 'Enabled'
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{ Dhcp = $true }
            }

            $result.Errors | Should -Be @(
                "Failed to configure network card 'Ethernet': DHCP could " +
                'not be enabled: IPv6 DHCP is blocked; the previous IPv6 ' +
                'settings were restored'
            )
            $card.IPv6.Dhcp | Should -Be 'Disabled'
            $card.IPv6.Addresses.IPAddress |
            Should -Be @('fe80::1234', '2001:db8:10::10')
            $card.IPv6.Routes.NextHop | Should -Be @('fe80::1')
        }
        It ('puts the IPv6 DNS servers back, and keeps the IPv4 DNS ' +
            'servers') {
            $card.IPv6 = $staticIPv6
            $card.IPv4.NameServer = '10.1.1.1'
            Mock Set-DnsClientServerAddress {
                if ($ServerAddresses -contains '2001:db8::99') {
                    throw 'DNS server is not reachable'
                }
                $card.IPv4.NameServer = @(
                    $ServerAddresses | Where-Object { $_ -notlike '*:*' }
                ) -join ','
                $card.IPv6.NameServer = @(
                    $ServerAddresses | Where-Object { $_ -like '*:*' }
                ) -join ','
            }
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    IPAddress      = '2001:db8:10::10'
                    PrefixLength   = 64
                    DefaultGateway = 'fe80::1'
                    DNSServers     = @('2001:db8::99')
                }
            }

            $result.Errors | Should -Be @(
                "Failed to configure network card 'Ethernet': the IPv6 DNS " +
                'servers 2001:db8::99 could not be set: DNS server is not ' +
                'reachable; the previous IPv6 settings were restored'
            )
            $card.IPv6.NameServer | Should -Be '2001:db8::53'
            $card.IPv4.NameServer | Should -Be '10.1.1.1'
        }
        It 'skips the IPv6 settings when the IPv4 settings of the card fail' {
            $card.FailAddresses = @('10.20.67.2')
            $result = & $importCard @{
                IPv4Settings = [pscustomobject]@{
                    IPAddress    = '10.20.67.2'
                    PrefixLength = 24
                }
                IPv6Settings = [pscustomobject]@{
                    IPAddress    = '2001:db8:10::10'
                    PrefixLength = 64
                }
            }

            $result.Errors[0] | Should -BeLike (
                "*the static address 10.20.67.2/24 could not be set: *; " +
                'the previous IPv4 settings were restored'
            )
            $card.IPv4.Dhcp | Should -Be 'Enabled'
            Should -Invoke Set-NetIPInterface -Times 0 -Exactly `
                -ParameterFilter { $AddressFamily -eq 'IPv6' }
        }
    }
    Context 'Applying IPv4Settings and IPv6Settings together' {
        It 'applies IPv4 first, with IPv4 mode changes without router discovery' {
            $result = & $importCard @{
                IPv4Settings = [pscustomobject]@{
                    IPAddress    = '10.20.67.2'
                    PrefixLength = 24
                }
                IPv6Settings = [pscustomobject]@{
                    IPAddress    = '2001:db8:10::10'
                    PrefixLength = 64
                }
            }

            $result.Errors.Count | Should -Be 0 -Because (
                $result.Errors -join '; '
            )
            $result.Messages | Should -Be @(
                "Network card 'Ethernet' now has the static IPv4 address " +
                '10.20.67.2/24'
                "Network card 'Ethernet' now has the static IPv6 address " +
                '2001:db8:10::10/64'
            )
            $card.Calls | Should -Be @(
                'mode IPv4 Disabled '
                'mode IPv6 Disabled Disabled'
            )
        }
    }
    Context 'Turning IPv4 and IPv6 on or off' {
        It 'turns each protocol off and says so' {
            $result = & $importCard @{
                IPv4Enabled = $false
                IPv6Enabled = $false
            }

            $result.Errors.Count | Should -Be 0
            $result.Messages | Should -Be @(
                "Disabled IPv4 on network card 'Ethernet'"
                "Disabled IPv6 on network card 'Ethernet'"
            )
            Should -Invoke Disable-NetAdapterBinding -Times 1 -Exactly `
                -ParameterFilter {
                $InterfaceDescription -eq 'Intel(R) Ethernet' -and
                $ComponentID -eq 'ms_tcpip'
            }
            Should -Invoke Disable-NetAdapterBinding -Times 1 -Exactly `
                -ParameterFilter { $ComponentID -eq 'ms_tcpip6' }
        }
        It 'turns IPv4 on again' {
            $card.Bindings.ms_tcpip = $false
            $result = & $importCard @{ IPv4Enabled = $true }

            $result.Messages | Should -Be @(
                "Enabled IPv4 on network card 'Ethernet'"
            )
            Should -Invoke Enable-NetAdapterBinding -Times 1 -Exactly `
                -ParameterFilter { $ComponentID -eq 'ms_tcpip' }
        }
        It 'leaves a protocol that is already as wanted alone' {
            $result = & $importCard @{
                IPv4Enabled = $true
                IPv6Enabled = $true
            }

            $result.Messages | Should -Be @(
                "Network card 'Ethernet' is already correct"
            )
            Should -Invoke Enable-NetAdapterBinding -Times 0 -Exactly
            Should -Invoke Disable-NetAdapterBinding -Times 0 -Exactly
        }
        It 'turns a protocol on before configuring it' {
            $card.Bindings.ms_tcpip6 = $false
            $card.IPv6.Present = $false
            $result = & $importCard @{
                IPv6Settings = [pscustomobject]@{
                    IPAddress    = '2001:db8:10::10'
                    PrefixLength = 64
                }
                IPv6Enabled  = $true
            }

            $result.Errors.Count | Should -Be 0 -Because (
                $result.Errors -join '; '
            )
            $card.Calls | Should -Be @(
                'binding ms_tcpip6 on'
                'mode IPv6 Disabled Disabled'
            )
        }
    }
    Context 'Exporting IPv6 and the protocols' {
        It ('exports a static IPv6 card with a placeholder, its gateway ' +
            'and hand-set DNS, and ignores automatic addresses') {
            $card.IPv6 = $staticIPv6
            $card.IPv6.Addresses += [pscustomobject]@{
                IPAddress    = '2001:db8:20::10'
                PrefixLength = 64
                PrefixOrigin = 'Manual'
            }
            $card.IPv6.Addresses += [pscustomobject]@{
                IPAddress    = '2001:db8:99::99'
                PrefixLength = 64
                PrefixOrigin = 'RouterAdvertisement'
            }

            $result = . $scriptPath -Action Export -RootFolder $TestDrive

            $result.Errors.Count | Should -Be 0
            $change = @($result.Data)[0].Change
            $change.IPv4Enabled | Should -BeTrue
            $change.IPv6Enabled | Should -BeTrue
            $change.IPv4Settings.Dhcp | Should -BeTrue
            $change.IPv6Settings.IPAddress | Should -Be (
                "{{ipv6address:IPv6 address of network card 'Ethernet' " +
                '(was 2001:db8:10::10)}}'
            )
            $change.IPv6Settings.PrefixLength | Should -Be 64
            $change.IPv6Settings.DefaultGateway | Should -Be 'fe80::1'
            $change.IPv6Settings.DNSServers | Should -Be @('2001:db8::53')
            @($change.IPv6Settings.Keys) | Should -Not -Contain 'Dhcp'
            $result.Messages | Should -Be @(
                'Exported Network cards'
                ("Network card 'Ethernet' has the static IPv6 address " +
                    '2001:db8:10::10; it was exported as a placeholder, so ' +
                    'the restore asks for the address')
                ("Network card 'Ethernet' has 2 IPv6 addresses; only " +
                    '2001:db8:10::10 was exported')
            )
        }
        It 'exports the IPv6 address on the subnet of the default gateway' {
            $card.IPv6 = $staticIPv6
            $card.IPv6.Addresses += [pscustomobject]@{
                IPAddress    = '2001:db8:20::10'
                PrefixLength = 64
                PrefixOrigin = 'Manual'
            }
            $card.IPv6.Routes = @(
                [pscustomobject]@{
                    NextHop  = '2001:db8:20::1'
                    Protocol = 'NetMgmt'
                }
            )

            $result = . $scriptPath -Action Export -RootFolder $TestDrive

            $settings = @($result.Data)[0].Change.IPv6Settings
            $settings.IPAddress | Should -Be (
                "{{ipv6address:IPv6 address of network card 'Ethernet' " +
                '(was 2001:db8:20::10)}}'
            )
            $settings.DefaultGateway | Should -Be '2001:db8:20::1'
        }
        It 'exports automatic IPv6 as Dhcp true without the automatic addresses' {
            $result = . $scriptPath -Action Export -RootFolder $TestDrive

            $settings = @($result.Data)[0].Change.IPv6Settings
            $settings.Dhcp | Should -BeTrue
            @($settings.Keys) | Should -Be @('Dhcp')
            $result.Messages | Should -Be @('Exported Network cards')
        }
        It 'does not export a router advertisement gateway as the gateway' {
            $card.IPv6.Dhcp = 'Disabled'
            $card.IPv6.RouterDiscovery = 'Disabled'
            $card.IPv6.Addresses += [pscustomobject]@{
                IPAddress    = '2001:db8:10::10'
                PrefixLength = 64
                PrefixOrigin = 'Manual'
            }

            $result = . $scriptPath -Action Export -RootFolder $TestDrive

            $settings = @($result.Data)[0].Change.IPv6Settings
            @($settings.Keys) | Should -Not -Contain 'DefaultGateway'
        }
        It 'exports no IPv6 settings for a card with IPv6 turned off' {
            $card.Bindings.ms_tcpip6 = $false
            $card.IPv6.Present = $false

            $result = . $scriptPath -Action Export -RootFolder $TestDrive

            $change = @($result.Data)[0].Change
            $change.IPv6Enabled | Should -BeFalse
            $change.IPv4Enabled | Should -BeTrue
            @($change.Keys) | Should -Not -Contain 'IPv6Settings'
            @($change.Keys) | Should -Contain 'IPv4Settings'
        }
        It 'exports no settings for an IPv6 side that was never set up' {
            $card.IPv6.Dhcp = 'Disabled'
            $card.IPv6.Addresses = @()
            $card.IPv6.NameServer = '2001:db8::53'

            $result = . $scriptPath -Action Export -RootFolder $TestDrive

            @(@($result.Data)[0].Change.Keys) |
            Should -Not -Contain 'IPv6Settings'
        }
        It ('exports a configuration that is valid and whose IPv6 ' +
            'placeholder New answer file.ps1 lists') {
            $card.IPv6 = $staticIPv6

            $result = . $scriptPath -Action Export -RootFolder $TestDrive

            Import-Module (
                "$PSScriptRoot\..\Common\Configuration.psm1"
            ) -Force
            $configuration = @{
                SchemaVersion = 3
                Items         = @{ NetworkCards = $result.Data }
            }
            $configurationPath = Join-Path $TestDrive 'exported v6.json'
            $answerPath = Join-Path $TestDrive 'exported v6.answers.json'
            Write-ConfigurationHC $configuration $configurationPath
            @(Test-ConfigurationHC $configuration $TestDrive) |
            Should -BeNullOrEmpty

            $answerFileParams = @{
                ConfigurationFile = $configurationPath
                AnswerFile        = $answerPath
            }
            $null = & "$PSScriptRoot\..\Scripts\New answer file.ps1" `
                @answerFileParams

            $answers = (
                Get-Content -LiteralPath $answerPath -Raw | ConvertFrom-Json
            ).Answers
            @($answers.PSObject.Properties.Name) | Should -Be @(
                "{{ipv6address:IPv6 address of network card 'Ethernet' " +
                '(was 2001:db8:10::10)}}'
            )
        }
    }
}