# Encrypt Server Relay Packages With Per-Transfer Envelope Keys Wrapped Per Trusted Device

Paxclip Server already stores `.clipdb` text history encrypted with a shared history password, but reusing that shared password for Relay packages would allow a revoked device to keep decrypting future relayed files unless every device rotated its history password. We decided to encrypt each Relay package's metadata and chunks with a fresh random per-transfer content key and wrap that key separately for each authorized Trusted Device's public key (ECDH P-256), leaving Paxclip Server strictly blind to filenames and file bytes.

## Considered Options

- **Reuse the shared PBKDF2 history password for Relay encryption**: Rejected because revoking a single device would fail to revoke its access to subsequent relayed files without coordinated password rotation across all remaining devices.

## Consequences

- Revoking a Trusted Device immediately prevents it from decrypting any future Relay Envelope because senders stop wrapping keys for its public key.
- Existing `.clipdb` encryption and password semantics remain completely untouched.
- Senders and receivers must hold each other's pinned public keys before using Relay.
