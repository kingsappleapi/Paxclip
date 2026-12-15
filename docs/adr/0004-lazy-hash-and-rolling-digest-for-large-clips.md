# Use Pre-Transfer Hashing Only for Small Clips and Rolling Digest for Large On-Demand Clips

Computing a full-file SHA-256 synchronously before announcing metadata for multi-gigabyte files stalls metadata delivery on slow disks and conflicts with instant metadata-first on-demand downloads. We decided to compute SHA-256 before transfer only for File Clips eligible for Auto-cache Mode (enabling immediate cache deduplication), while leaving `sha256` empty on initial metadata announcements for On-demand Mode clips and verifying full-file integrity via a streaming Rolling Digest when chunks are actually pulled.

## Considered Options

- **Always compute full-file SHA-256 before announcing metadata**: Rejected because copying a multi-gigabyte video or archive would delay metadata visibility on receiving devices by seconds or minutes and cause unnecessary disk reads for files the user may never download.

## Consequences

- Wire metadata schemas across all five platforms must treat `sha256` as optional on initial announcement and authoritative upon completion (`ENTRY_COMPLETE` / pull finalization).
- Cache deduplication occurs before transfer for small clips and upon completion (or optional background verification) for large clips.
