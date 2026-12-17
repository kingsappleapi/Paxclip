# Restrict Paxclip to a Serverless, Local-Network-Only Architecture

Paxclip previously maintained a multi-platform `Paxclip Server` ecosystem (Python server, Windows/macOS/Linux wrappers, Docker, WASM web client, `/setup` onboarding), an HTTP/1.1 E2EE file `Relay` with `Remote Pairing`, a Server-only `ClipmanCli`, multi-bucket `Sync Channel` routing, and outbound Website Title Fetching—creating heavy maintenance overhead and public-internet exposure. We decided to hard-delete all server, relay, CLI, sync-channel, and public-content-fetching components and restrict all cross-device features strictly to the `Local Network` (LAN TLS P2P + `Shared Folder` over SMB/NAS), hard-rejecting public IPs and public domains at the transport/pairing boundary while keeping optional manual-only client update checks pointing to `kingscodesforyou/Paxclip`.

## Considered Options

- **Keep Paxclip Server with optional E2EE HTTP/1.1 Relay and per-device Envelope Encryption** (formerly ADRs 0002, 0005, 0007): We did this, and dropped it, because maintaining four server wrappers, Docker, WASM web assets, relay endpoints, and five-platform client integrations outweighed the value of off-LAN delivery for a LAN-focused clipboard tool.
- **Keep Paxclip Server as a LAN-only hub**: Rejected because continuing to build, package, and secure a standalone server stack solely for LAN `.clipdb` sync still carries disproportionate maintenance cost when LAN P2P and SMB/NAS Shared Folders already cover local-network workflows.
- **Build a new decentralized LAN P2P full-history merge engine**: Rejected to keep this effort focused on scope reduction rather than introducing a new multi-platform database sync protocol; full `.clipdb` history sync remains available via Shared Folders alongside LAN P2P file transfer and existing plain-text LAN push.

## Consequences

- `Local Network` enforcement allows Loopback, Link-Local, RFC 1918, IPv6 ULA (`fc00::/7`), and `100.64.0.0/10` (private VPN tunnels) and verifies all DNS-resolved IPs before connecting; public IPs and public domains are rejected.
- Legacy user configs with `StorageMode = Server` gracefully fall back to `Local` without data loss; `.clpconf` import/associations are removed; legacy `clipman-channel-*.clipdb` files and `relay_pub` fields in `paired-devices.json` are ignored non-destructively.
- `ClipmanLinux` transitions from Server-only to local/Shared Folder `.clipdb` storage with optional password; `ClipmanIOS` remains local + Shared Folder until LAN P2P is added later.
- Client-side Relay keys (`FileTransferRelayIdentity`/`relay_pub`) and envelope crypto kernels are removed so device trust relies solely on pinned TLS certificates.
