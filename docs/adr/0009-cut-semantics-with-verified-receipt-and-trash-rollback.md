# Cut Semantics Require a Verified Receipt, Trash Moves, and Rollback

Paxclip's first cross-device file clipboard release deliberately treated Cut as Copy-only: a `Move`/`Cut` clipboard operation stayed on the sending device and source files were never deleted automatically. We decided to support Cut for the `file-transfer/3` metadata-first path as a two-phase transaction: the sender announces the clip with an optional `"operation": "cut"` field, never deletes anything before a receipt, and only treats the receiver's `FILE_CLIP_CUT_CONFIRM` (frame 28) as authorization after the receiver has verified whole-file digests and committed every file to its cache. The sender then re-verifies each source file (size and SHA-256), moves each source into the system Trash, and writes a durable `file-cut-journal.json` before and after every move. Any failure rolls back the files already trashed; a rollback failure is recorded per file for manual recovery.

## Considered Options

- **Delete sources when the user presses Cut, before receiver confirmation**: Rejected because a failed, declined, expired or unreachable transfer would lose the user's files.
- **Delete sources when the metadata announcement is acknowledged (`FILE_CLIP_META_ACK`)**: Rejected because an announcement only reserves metadata; no bytes have reached the receiver and its cache may never hold them.
- **Permanently delete confirmed sources**: Rejected because errors in the receiver or user intent would be irreversible; moving to the system Trash keeps a recoverable copy.
- **Generalize Cut to v1 auto-cache and v2 Direct Send now**: Deferred. Those paths keep their existing copy-only validation and "Cut stays on this computer" behaviour.

## Consequences

- `FILE_CLIP_META` gains an optional `operation` field (`copy` default, omitted on the wire for copy; `cut` explicit), validated after `transfer_mode` with refusal reason `operation_not_supported`. `meta_digest` is unchanged.
- Frame number 28 is frozen as `FILE_CLIP_CUT_CONFIRM` with `protocol`, `clip_id`, `confirmed`, `entries[{entry_index,sha256,size}]`, and optional `reason`/`message`. Receivers send it on the same pull connection only after all files are committed; senders that do not know frame 28 ignore it and never delete.
- A missing receipt, `confirmed:false`, mismatched `clip_id`/entry table, changed source, or digest mismatch leaves every source file untouched (`cut_not_confirmed`, `cut_entries_mismatch`, `cut_digest_mismatch`, `cut_source_changed`).
- Journal states are `pending` → `trashing` → `trashed` → `completed`, or `rolled_back` / `failed` / `interrupted`; a crash during a move is reconciled on next launch as `unknown` without guessing or deleting.
- Shared vectors live in `tools/file-transfer-vectors/cut-confirm-cases.json`. Swift (macOS sender/receiver and iOS receiver) implements this first; Windows C# sender/receiver matches it (`src/FileTransferCutJournal.cs`, `tests/FileTransferCutTests.cs`, Recycle Bin moves with journal and rollback). Go/Kotlin senders and receivers still need Cut parity before cross-platform Cut is enabled.
