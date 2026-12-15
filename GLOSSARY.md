# Paxclip

Paxclip is a cross-platform, accessibility-first clipboard manager that keeps local and cross-device clipboard workflows fast, predictable, and under user control.

## Language

### Clipboard & File History

**Local File History**:
A machine-local list of file paths copied on the same device, meaningful only on that device and never synced to other devices.
_Avoid_: Synced file history, remote file list, file history (when ambiguous)

**Cross-device File Clipboard**:
The opt-in capability that shares copied files across **Trusted Devices** using metadata-first synchronization, **Auto-cache Mode** for small files, **On-demand Mode** for large files, **Manual Send**, and native system clipboard integration.
_Avoid_: Clipboard follow, file sync, cloud drive, background sync

**File Clip**:
A single **Cross-device File Clipboard** entry produced by one copy event, containing one or more regular files that are tracked, cached, and pasted together as a unit.
_Avoid_: File transfer job, folder batch, upload task

**Auto-cache Mode**:
The **Cross-device File Clipboard** transfer mode for **File Clips** within the user's configured limits, where metadata and file content are transferred automatically into the recipient's **File Cache**.
_Avoid_: Auto sync, push mode

**On-demand Mode**:
The **Cross-device File Clipboard** transfer mode for **File Clips** exceeding automatic caching limits, where only metadata synchronizes initially and file content transfers only when the recipient requests it.
_Avoid_: Lazy sync, cloud placeholder, deferred push

**Manual Send**:
An explicit, user-initiated transfer of a **File Clip** from history to one or more authorized **Trusted Devices** into their **File Cache**, distinct from **Direct Send** which writes straight to a user-chosen folder.
_Avoid_: Direct Send, auto-cache, broadcast sync

**File Cache**:
The Paxclip-managed local storage area that holds received **Cross-device File Clipboard** files, isolated from the user's own folders and governed by retention, space quotas, and content deduplication.
_Avoid_: Download folder, destination directory, user folder

**Clipboard Guard**:
The safety check preventing a newly completed remote **File Clip** from overwriting the recipient's system clipboard if the local clipboard changed during transfer or a newer remote **File Clip** already arrived.
_Avoid_: Echo suppression, clipboard lock

**Sensitive File Filter**:
Pre-transfer rules evaluated on the sending device before any metadata or file content leaves the device, blocking excluded extensions, folders, hidden or system files, and ignored source apps.
_Avoid_: Post-transfer cleanup, quarantine, blocklist deletion

**Rolling Digest**:
End-to-end content integrity verification computed while streaming bytes during transfer rather than pre-reading large files before announcing metadata.
_Avoid_: Pre-hash, pre-scan, chunk hash

### Direct Send

**Direct Send**:
An explicit, user-initiated transfer of files or folders to a chosen device where file data flows only after the recipient accepts the **Offer** and selects a destination folder, bypassing the **File Cache** and system clipboard.
_Avoid_: P2P transfer, feiq mode, direct transfer

**Offer**:
The pre-transfer announcement in a **Direct Send** carrying top-level names, estimated item counts and size, and an expiry window without sending any file content.
_Avoid_: Request, invitation, handshake, manifest

**Session Grant**:
A temporary, in-memory permission granted when accepting a **Direct Send** **Offer** from an unpaired device, valid only for that session and never creating a **Trusted Device**.
_Avoid_: Temporary pairing, trust cache

### Trust, Sync & Transport

**Trusted Device**:
A peer device bound to a long-term cryptographic identity approved by the user, serving as the authorization boundary for **Cross-device File Clipboard** rules and revocation.
_Avoid_: Sync channel device, whitelisted host, named peer

**Remote Pairing**:
Establishing a **Trusted Device** relationship outside the local network via a short-lived QR code or pairing token exchanged through **Relay** to pin both devices' cryptographic identities.
_Avoid_: Cloud login, account sync

**Sync Channel**:
A named partition of shared text, link, and rich-text clipboard history used to organize and reduce sync traffic; it is not a security boundary and does not govern **Cross-device File Clipboard** permissions.
_Avoid_: Permission group, file sync rule

**Relay**:
Optional end-to-end encrypted storage and forwarding through Paxclip Server used when **Trusted Devices** cannot reach each other directly on the local network or when a recipient is offline.
_Avoid_: Cloud storage, file backup, server drive

**Relay Envelope**:
An end-to-end encrypted **Relay** package whose per-transfer key is wrapped separately for each authorized **Trusted Device**, so Paxclip Server never sees plaintext and revoking a device immediately blocks future access.
_Avoid_: Shared-password blob, server bucket
