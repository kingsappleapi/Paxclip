# Prioritize LAN Direct Transport With Optional E2EE Server Relay; Defer NAT-Traversal P2P

Cross-device File Clipboard needs to work both inside a local network and across networks or when the recipient is temporarily offline, while respecting Paxclip's strict minimal-dependency policy (C# 5 without NuGet on Windows, zero third-party dependencies on macOS/iOS, Python stdlib on Paxclip Server). We decided to abstract the transport layer and ship LAN TLS direct transfer first with an optional end-to-end encrypted chunked relay on Paxclip Server, explicitly deferring cross-network NAT-traversal P2P (ICE/STUN/TURN).

## Considered Options

- **LAN-only direct transfer (no server changes)**: Rejected because it cannot support cross-network delivery (e.g. desktop to mobile over cellular) or offline pending transfers.
- **Cross-network NAT-traversal P2P in Phase 1**: Rejected because implementing reliable ICE/STUN/TURN/hole-punching across five languages without large third-party dependencies carries prohibitive complexity and maintenance risk, and still does not solve offline delivery.

## Consequences

- `ClipmanServerLinux/clipman_server.py` gains new optional, opt-in relay endpoints isolated from `/api/v1/database/*`, preserving full backward compatibility with deployed text-sync clients.
- Relay data must remain end-to-end encrypted (zero plaintext on server) and bounded by strict TTL and storage quotas so Paxclip Server never turns into permanent cloud storage.
