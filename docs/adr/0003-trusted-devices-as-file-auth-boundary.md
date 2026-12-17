# Use Cryptographic Trusted Devices as the File Transfer Authorization Boundary

Self-declared device names and unauthenticated LAN hostnames or IP addresses cannot reliably identify peers across DHCP renewals or shared local networks. We decided that all Cross-device File Clipboard authorization—default recipient, per-device receive permission, broadcast limits, and device revocation—must be governed exclusively by the cryptographic Trusted Device store (`paired-devices.json` backed by pinned device certificates).

## Considered Options

- **Authorize peers by self-declared device name, hostname, or LAN IP**: Rejected because device names are self-declared and LAN IP addresses can be reassigned over DHCP, making per-device access control and revocation unenforceable.

## Consequences

- Per-device file permissions and revocation remain cryptographically enforceable across all LAN direct connections.
- Clients may display familiar device names in the UI, but every routing and authorization check resolves to a pinned device identity.
