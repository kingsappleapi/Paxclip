# Security Policy

## Supported Versions

Security fixes are made against the latest published release of each maintained Paxclip component:

- Paxclip graphical clients for Windows, macOS, Linux, Android, iPhone, and iPad

If a report concerns an older release, please confirm whether the problem is still present in the latest release where practical.

## Reporting a Vulnerability

Please use [GitHub private vulnerability reporting](https://github.com/kingscodesforyou/Paxclip/security/advisories/new) for a suspected vulnerability. Do not open a public issue until the report has been assessed and a coordinated disclosure is agreed.

Include the affected component, version, platform, security impact, and the smallest reliable reproduction you can provide. Remove clipboard contents, history passwords, private pairing keys, and other personal data from screenshots and logs before attaching them.

Reports will be acknowledged and assessed as availability permits. Validated issues will be discussed privately until a fix or suitable mitigation is available.

## Protecting Paxclip Data

- Paxclip restricts direct device-to-device synchronization and pairing to **Local Network** addresses (Loopback, Link-Local, RFC 1918, CGNAT `100.64.0.0/10`, and IPv6 ULA `fc00::/7`) and does not connect to public-internet relay or history servers.
- Always protect a **Shared Folder** (`clipvault-history.clipdb`) with a strong, unique history password so other devices on your LAN cannot read encrypted entries without the passphrase.
- Before sharing diagnostics, inspect them for clipboard contents, local paths, device names, IP addresses, and credentials.
