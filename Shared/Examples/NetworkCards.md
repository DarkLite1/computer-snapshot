# NetworkCards

Part of the [Computer Snapshot README](../../README.MD); the format of every setting is in [NetworkCards.json](NetworkCards.json).

## Network cards, IPv4 and IPv6

Each entry in `NetworkCards` has two parts: `FindBy` says how to find the card, `Change` says what to change on it. Nothing in `FindBy` is ever changed.

```json
"NetworkCards": [
  {
    "FindBy": { "Name": "Ethernet" },
    "Change": {
      "NewName": "LAN",
      "IPv4Settings": {
        "IPAddress": "{{ipv4address:IP address of this PC}}",
        "PrefixLength": "{{ipv4prefix:Prefix length, such as 24}}",
        "DefaultGateway": "{{ipv4address:Default gateway}}",
        "DNSServers": ["10.75.38.23", "10.75.38.22"]
      },
      "IPv6Settings": {
        "IPAddress": "{{ipv6address:IPv6 address of this PC}}",
        "PrefixLength": 64,
        "DefaultGateway": "fe80::1",
        "DNSServers": ["2001:db8::53"]
      }
    }
  },
  {
    "FindBy": { "Description": "Broadcom" },
    "Change": { "IPv4Settings": { "Dhcp": true }, "IPv6Settings": { "Dhcp": true } }
  },
  {
    "FindBy": { "Description": "Realtek" },
    "Change": {
      "IPv4Settings": { "Dhcp": true, "DNSServers": ["10.75.38.23", "10.75.38.22"] }
    }
  }
]
```

The first entry has a static IPv4 and a static IPv6 address, the second a fully automatic card (addresses and DNS from DHCP, router advertisements and DHCPv6), the third an automatic IPv4 address with fixed DNS servers.

`FindBy` has exactly one of:

| `FindBy`      | Finds the card                                                                                                                   |
| ------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `Description` | by its description, the name in Device Manager: an exact match first, otherwise the one card containing the text. The driver sets the description; it can't be changed. |
| `Name`        | by its current name, such as `Ethernet`, before any rename; names can differ per computer                                         |
| `OnlyCard`    | `true`: the one physical card of the computer, for PCs with a single network card. `"Wired"`, `"WiFi"` or `"Mobile"`: the one card of that kind, such as the Ethernet card of a laptop that also has Wi-Fi, or its mobile broadband (SIM) card. VPN, virtual (such as a Hyper-V switch) and Bluetooth adapters don't count; a mobile broadband card counts for `true` but is neither `"Wired"` nor `"WiFi"`. With no or several such cards the entry fails and lists the cards. |

`Change` can hold, applied in this order; anything left out stays as it is:

| `Change`                      | Does                                                                     |
| ----------------------------- | ------------------------------------------------------------------------ |
| `NewName`                     | renames the card                                                         |
| `DnsSuffix`                   | sets the connection-specific DNS suffix; an empty string clears it        |
| `RegisterInDns`               | `true` or `false`: register the addresses of the card in DNS             |
| `UseDnsSuffixWhenRegistering` | `true` or `false`: use the DNS suffix of the card when registering       |
| `NetworkCategory`             | sets the network profile, such as `Private` or `Public`                  |
| `IPv4Enabled`, `IPv6Enabled`  | `true` or `false`: turns the protocol on or off for the card, before its settings are applied |
| `IPv4Settings`                | sets the IPv4 address, gateway and DNS servers, see below                |
| `IPv6Settings`                | sets the IPv6 address, gateway and DNS servers, see below                |
| `NetBios`                     | NetBIOS over TCP/IP (IPv4): `Default` (from DHCP), `Enabled` or `Disabled` |

`IPv4Settings` and `IPv6Settings` work the same way:

- A static address needs `IPAddress` and `PrefixLength` (1 to 32 for IPv4, 1 to 128 for IPv6). It turns automatic addressing off and replaces all static addresses and the default gateway of that IP family. `DefaultGateway` is optional; for IPv4 it must be in the same subnet, an IPv6 gateway is often the link-local address of the router, such as `fe80::1`. The link-local IPv6 address of the card stays.
- `{ "Dhcp": true }` makes the card fully automatic: for IPv4 the address comes from DHCP, for IPv6 from router advertisements and DHCPv6. Static addresses and the gateway are removed, and so are hand-set DNS servers of that IP family, also on a card that is already automatic. To keep the addresses automatic but use fixed DNS servers, add `DNSServers`, for example `{ "Dhcp": true, "DNSServers": ["10.75.38.23", "10.75.38.22"] }`.
- `DNSServers` replaces the DNS servers of that IP family, in order of use, with a static address or an automatic one. An empty list makes them automatic. Leaving it out keeps the current DNS servers with a static address, but with `{ "Dhcp": true }` they become automatic too. The DNS servers of the other IP family are never changed: `IPv4Settings` takes IPv4 servers, `IPv6Settings` IPv6 servers.
- Placeholders ask for the values during the restore (see [Restore-Time Input](../../README.MD#-restore-time-input-placeholders)). Their names start with the IP family: `{{ipv4address:...}}` and `{{ipv4prefix:...}}` for IPv4, `{{ipv6address:...}}` and `{{ipv6prefix:...}}` for IPv6. An IPv4 placeholder does not accept an IPv6 answer, and the other way around.
- `IPv4Settings` or `IPv6Settings` together with `IPv4Enabled` or `IPv6Enabled` set to `false` is refused when the configuration is checked. Turning a protocol on and configuring it in the same entry works: the protocol is turned on first.
- When a change to the settings of an IP family fails, for example because the address is already in use, the previous settings of that family are put back: automatic or static, the addresses, the default gateway and the DNS servers. The settings of the other family are not touched, and the remaining steps of that card are skipped. The report names the failure and says whether restoring them worked.
- An export finds each card by its description and writes its current name in `NewName`, with its settings: `IPv4Enabled` and `IPv6Enabled`, and for each protocol that is on `Dhcp: true`, or its static address, prefix and gateway, plus DNS servers that were set by hand. A card with several static addresses of one IP family exports the one on the subnet of the default gateway (otherwise the first one); the report says so. Link-local and automatic IPv6 addresses are not exported. A protocol with neither automatic addressing nor an address, such as one that was never set up, gets no settings, so a restore leaves it alone.
- A static address is exported as a placeholder that shows the exported address, for example `"IPAddress": "{{ipv4address:IP address of network card 'Ethernet' (was 192.168.1.20)}}"` or `"{{ipv6address:IPv6 address of network card 'Ethernet' (was 2001:db8:10::10)}}"`, so restoring on several PCs never gives them all the same address. Restoring on the same PC means retyping the address shown; for an unattended restore, put it in the answer file (`New answer file.ps1` lists it). `PrefixLength`, `DefaultGateway` and `DNSServers` are exported as they are, because they are normally the same for every PC on that network. The export report names each card that got a placeholder.

> Changing the IP address of the card you are connected through, for example over remote desktop, ends that connection. Restore network settings at the computer itself.
