# Paxclip

Paxclip is a cross-platform, accessibility-first clipboard manager that keeps local and **Local Network** cross-device clipboard workflows fast, predictable, and under user control.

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
_Avoid_: Whitelisted host, named peer

**Local Network**:
The network boundary permitted for Paxclip cross-device communication—covering loopback, link-local, RFC 1918 private subnets, IPv6 unique local addresses, and private tunnel subnets (`100.64.0.0/10`)—with all public IP addresses and public domains rejected.
_Avoid_: Public internet, WAN, cloud sync, remote server

**Shared Folder**:
A local or **Local Network** mounted directory (such as SMB or NAS) used to share a single clipboard history file across devices without a server.
_Avoid_: Cloud drive, cloud backup, sync server
