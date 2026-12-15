# Use Cryptographic Trusted Devices as the File Transfer Authorization Boundary

Paxclip's existing Sync Rules (`sync-rules-spec.md`) partition text history by self-declared device names and explicitly document that channels are not a permission boundary. We decided that all Cross-device File Clipboard authorization—default recipient, per-device receive permission, broadcast limits, and device revocation—must be governed exclusively by the cryptographic Trusted Device store (`paired-devices.json` backed by pinned device certificates), not by Sync Rules channels.

## Considered Options

- **Extend `sync-rules-spec.md` channels to control file routing and permissions**: Rejected because device names in sync rules are self-declared and all clients sharing a token and history password can access every channel, making per-device access control and revocation unenforceable.

## Consequences

- Per-device file permissions and revocation remain cryptographically enforceable across both LAN direct connections and Relay envelopes.
- Clients may display familiar device names in the UI, but every routing and authorization check resolves to a pinned device identity.
