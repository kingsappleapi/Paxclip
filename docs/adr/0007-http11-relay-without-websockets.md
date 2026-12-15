# Implement Paxclip Server Relay Over Plain HTTP/1.1 Without WebSockets

Paxclip Server (`ClipmanServerLinux/clipman_server.py`) runs on Python's standard library `http.server.ThreadingHTTPServer` with zero third-party dependencies, and clients span C# 5 (.NET Framework 4.x), Kotlin, Swift, and Go behind arbitrary user-managed reverse proxies (Nginx, Caddy, Cloudflare Tunnel). We decided to build the optional Relay API under `/api/v2/relay/*` using plain HTTP/1.1—adaptive polling or optional HTTP long-polling (`GET /api/v2/relay/events?wait=25`) for signaling plus streaming binary chunk endpoints (`PUT`/`GET /api/v2/relay/{transferId}/chunks/{index}`)—rather than introducing WebSockets.

## Considered Options

- **Add WebSocket support to Paxclip Server and all five clients**: Rejected because Python's standard library lacks a WebSocket server, .NET Framework 4.x WebSocket support is fragile across Windows versions, and WebSocket upgrades frequently break under default user reverse-proxy configurations.

## Consequences

- Zero new third-party dependencies are required on Paxclip Server or any client.
- Resumable chunked uploads and downloads map naturally to idempotent HTTP `PUT`/`GET` requests with existing Bearer Token authentication and private CA TLS pinning.
- Signaling latency for off-LAN on-demand pulls is bounded by the long-poll or adaptive poll interval (seconds rather than milliseconds), which is acceptable for user-initiated large file downloads.
