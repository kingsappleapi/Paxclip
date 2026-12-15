# Evolve Existing File Transfer Stack and Keep Direct Send Separate

Paxclip already ships LAN `file-transfer/1` (automatic clipboard follow) and `file-transfer/2` (feiq-style Direct Send with Offer → Save-to-folder and no artificial byte cap) across Windows, macOS, and Linux(Go). We decided to preserve `file-transfer/2` Direct Send untouched for explicit save-to-folder transfers, and evolve the existing file-transfer foundation (identity, pairing, discovery, TLS framing, chunking, cache) to deliver the new Cross-device File Clipboard semantics (metadata-first, small-file auto-cache, large-file on-demand pull, no default recursive folder sync, safe clipboard defaults).

## Considered Options

- **Build a third parallel file-clipboard engine from scratch**: Rejected because it duplicates identity, pairing, discovery, TLS transport, and path-safety logic across five platforms and creates three competing file-transfer paths.
- **Collapse Direct Send and Cross-device File Clipboard into one mode**: Rejected because Direct Send bypasses cache quotas and clipboard writes for arbitrarily large folders, whereas Cross-device File Clipboard requires bounded cache retention, clipboard integration, and fast small-file flow.

## Consequences

- Shared infrastructure (identity certificates, trust store, path policy, framing, test vectors) is reused across all five platforms.
- Protocol negotiation must distinguish legacy `file-transfer/1` peers from peers supporting metadata-first and on-demand pull without silently falling back to unsafe auto-push behavior.
