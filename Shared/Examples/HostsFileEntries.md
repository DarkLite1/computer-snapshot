# HostsFileEntries

Part of the [Computer Snapshot README](../../README.MD); the format of every setting is in [HostsFileEntries.json](HostsFileEntries.json).

## Hosts file

`HostsFileEntries` lists host names per IP address, for the Windows hosts file (`C:\Windows\System32\drivers\etc\hosts`):

```json
"HostsFileEntries": [
  { "IPAddress": "10.20.60.47", "Hostnames": ["belsdaise0001", "belsdaise0001.contoso.com"] },
  { "IPAddress": "fd00::47", "Hostnames": ["belsdaise0001-v6.contoso.com"] },
  { "IPAddress": "{{ipv4address:IP address of the print server}}", "Hostnames": ["printserver"] },
  { "IPAddress": "{{ipv6address:IPv6 address of the print server}}", "Hostnames": ["printserver-v6.contoso.com"] },
  { "Action": "Remove", "Hostnames": ["oldserver", "oldserver.contoso.com"] }
]
```

- Each host name is made to point to its `IPAddress` (IPv4 or IPv6). The address can be asked for during the restore with `{{ipv4address:...}}` or `{{ipv6address:...}}`. A name that already does is left alone; a name that points to another address is moved, and the report says from which address; a missing name is added on a new line.
- `"Action": "Remove"` removes the host names, whatever address they point to. It has no `IPAddress`.
- Comments, empty lines and all other entries in the hosts file are kept as they are. A line whose names were all moved or removed is dropped.
- The file is only written when something changed, in its own encoding, and a read-only file stays read-only. The previous version is kept as `hosts.bak`, and the DNS cache is cleared so the change works straight away; when that fails, the report says so and the change is still made.
- A host name may point to one address only, across the whole section, also when it is combined from several files in `Shared\`.
- An export writes every active line of the hosts file, one entry per address. A host name that appears under two addresses, such as `localhost` for `127.0.0.1` and `::1`, is exported once, for the first address, and lines the import would reject (a scoped address such as `fe80::1%12`, or an invalid host name) are left out; the export report names each one.
