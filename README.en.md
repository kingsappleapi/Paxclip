<p align="center">
  <img src="Assets/brand/icons/paxclip-icon-256.png" alt="Paxclip Logo" width="112" />
</p>

# Paxclip

> Published by **ZhuRiver** (derived from Clipman under the MIT License).

[简体中文](README.md) | [English](README.en.md)

Paxclip is an accessible clipboard manager for Windows, macOS, Linux, Android, iPhone, and iPad. It keeps useful text close at hand without turning clipboard history into a mouse-first workflow, and operates strictly within your **Local Network**—with no public-internet server, relay, or third-party account.

Paxclip is designed around fast keyboard and screen-reader use. History is a real working list: search it, name entries, arrange them, group them, pin the important ones, edit mistakes, preserve formatting, or paste a saved item without opening Paxclip first.

## Get Paxclip

- [Follow the Getting Started guide, with step-by-step examples for screen-reader users](docs/help/getting-started.html).
- [Read the complete Paxclip manual](docs/help/manual.html).
- Release archives and checksums are published on [GitHub Releases](https://github.com/kingscodesforyou/Paxclip/releases).

Windows is portable, macOS provides Apple Silicon and Intel builds, Linux includes a per-user installer, and the mobile apps use standard platform installation flows.

## What Makes It Useful

- **Serverless, local-network-only device sharing.** Paired devices across Windows, macOS, Linux, and Android can exchange clips and files directly on the local network (`file-transfer/1,2,3` over mutual TLS with SHA-256 verification). Clients that support Shared Folder storage can also merge one encrypted `clipvault-history.clipdb` database through a local or LAN SMB/NAS share. All public-internet server, relay, and cloud-provider sync features have been removed.
- **Built for nonvisual use.** Controls expose useful names, roles, states, values, and predictable keyboard behavior. Lists are designed for quick movement, type-to-jump navigation, search, and concise screen-reader speech.
- **Text, links, formatting, images, and files have their place.** Optional Links and Rich Text views reduce clutter without splitting the text database. Links receive offline labels locally without contacting remote websites. Rich Text can optionally carry bounded PNG and JPEG images, and desktop/Android clients can transfer local files directly between paired devices on the local network.
- **Your important clips stay reachable.** Pin entries, organize them into groups, filter by group or contributing device, sort normal entries per device, and give entries short names that are easier to find than their full contents.
- **Quick Paste removes the detour.** Assign a global hotkey to a frequently used entry and paste it into the active application without opening history. Templates can resolve dates, device information, and other fields at the moment they are used. On desktop, optional ClipMerge can also append text or file selections when you deliberately copy or cut the next selection twice in quick succession; cuts merge only while every source path still exists.
- **Quick Clip captures a thought directly.** Create and save a new entry from Paxclip without first copying it in another app. Desktop clients use `Ctrl+N` or `Command+N` and can assign an optional global Quick Clip hotkey; mobile clients expose the same editor beside Paste.
- **Privacy features are opt-in and visible.** Encrypt history with a password, ignore selected applications, honor supported private-clipboard signals, or exclude likely sensitive values from automatic capture. Machine-local Secrets provide deliberate hotkey access to short private snippets without putting them in normal shared history.
- **Conflict-safe local and shared-folder merging.** Clients retain local history and merge edits and deletion records cleanly whenever the shared folder is reachable, rather than letting the last writer discard earlier changes.
- **It remains small and direct.** Sounds, startup behavior, LAN clipboard receipt, automatic paste, monitoring, manual update checks, retention, and deletion confirmation can be adjusted without changing the basic copy-and-paste workflow.

## Start Here

1. Install or extract the build for your platform and open Paxclip.
2. Copy a few pieces of text, then open history using the shortcut shown by the app or its menu.
3. Press Enter or activate an entry to return it to the clipboard. On desktop, the Edit menu also offers Copy Name and Content when you want an entry's short Name and full content together.
4. Use Quick Clip when you want to type a new saved entry directly, or open Preferences or Settings when you want to enable optional views, encryption, shared-folder sync, LAN device pairing, sounds, or other behavior.

That is enough for ordinary local use. The [Getting Started guide](docs/help/getting-started.html) walks through everyday tasks and LAN shared-folder setup with worked examples. The [full manual](docs/help/manual.html) covers every command, platform shortcut, accessibility behavior, import and export option, privacy control, and local-network workflow.

## Choose How To Store History

- **Local:** Keep history private to one device. This is the default on mobile and is always available. Legacy configurations set to Server mode automatically downgrade to Local while preserving existing history.
- **Shared folder:** Store the encrypted `clipvault-history.clipdb` file in a local folder or a local-network SMB/NAS share accessible from each participating device with the same history password.

## Project

- Release history and downloads: [GitHub Releases](https://github.com/kingscodesforyou/Paxclip/releases)
- [Code signing and privacy policy](CODE_SIGNING_POLICY.md)
- [Security policy and private vulnerability reporting](SECURITY.md)

Paxclip is free and open source under the MIT License. See [LICENSE.txt](LICENSE.txt).

## Code Signing

Free code signing provided by SignPath.io, certificate by SignPath Foundation. Official Windows signing requests are produced from the public source revision by a trusted build and are manually approved before release. See the [Code Signing Policy](CODE_SIGNING_POLICY.md) for scope, project roles, privacy, network access, and release-integrity details.
