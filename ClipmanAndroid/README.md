# Paxclip Android

Paxclip Android is a foreground-only clipboard-history client restricted strictly to the **Local Network**. It keeps history privately on the Android device, synchronizes encrypted `clipvault-history.clipdb` through a folder chosen with Android's system picker (such as a mounted local or LAN SMB/NAS document provider), and supports LAN P2P file and clip transfer (`file-transfer/1,2,3`) with paired devices on the local network. While the app is open, users can browse, search, copy, add, edit, pin, delete, and open links.

Quick Clip lets users type a new entry directly, including an optional Name and Group, without first replacing the Android clipboard. It is available beside Paste and from the launcher icon's long-press menu. An unfinished draft survives leaving or suspending the app until it is saved or explicitly cancelled. The compact history toolbar keeps Paste, Quick Clip, and More together; More contains section switching and Settings, while Filter and Android's dedicated Top command remain directly available. Named links provide one context-aware alternative action: name plus link when ordinary copy uses the bare link, or bare link when the off-by-default name setting is enabled. If startup clipboard import and automatic remote copying are both enabled, Paxclip preserves supported device clipboard content across the initial shared-folder refresh and adds it only when it is not already in history, without reassigning an existing entry's metadata to Android.

For user setup and testing instructions, read `Manual.html`.

Settings support two storage modes (`Local` and `Shared folder`) exposed as one labelled TalkBack radio control each, without a second swipe stop for the adjacent text. Legacy settings previously configured for Server mode automatically downgrade to `Local` while preserving existing local history.

Settings can optionally require biometric or device authentication whenever Paxclip returns to the foreground (off by default).

Paxclip can check official `kingscodesforyou/Paxclip` GitHub releases on demand from Settings (or automatically at most once per day while open when enabled; disabled by default). Paxclip verifies the downloaded package before Android asks the user to approve installation.

Settings can optionally preserve copied HTML formatting and add a separate Rich Text history section. Android copies HTML and the plain-text fallback together, preserves synchronized RTF fields, and uses plain text for RTF-only entries because Android's standard text clipboard does not publish RTF.

Settings can optionally synchronize encrypted history through a folder selected with Android's system picker. The folder may be on-device or supplied by an installed storage provider that grants persistent read and write access. Paxclip keeps a private cache, rereads the shared revision before writing, merges concurrent changes and recognised provider conflict copies, and retries failures while open. It never receives the provider account. Shared folder mode requires a nonblank, preferably unique history password.

## Localization

Paxclip Android shares the repository's `locales/*.json` translation packs with the desktop and Apple clients. User-facing Compose text, settings, Quick Clip, cross-device files, notifications and launcher labels go through `Localization.t(...)` / `Localization.format(...)`; the Simplified Chinese entries are compiled into the generated `LocalizationCatalog.kt` by `tools/build-android-localizations.py`. The interface follows the Android system language: Simplified Chinese (`zh-CN`, `zh-Hans`, `zh-SG`) uses the Chinese pack, while Traditional Chinese (`zh-Hant`, `zh-TW`, `zh-HK`, `zh-MO`) and every other locale stay on English. Missing entries fall back to the English sentence.

After adding or changing a user-facing sentence, add its translation to `locales/zh-CN.json`, regenerate the catalog from the repository root with `python tools/build-android-localizations.py catalog`, and run `python tools/check-localization.py --only android` to verify keys, placeholders and `res/values*/strings.xml` resource names. `tools/build-android-localizations.py scan` and `missing` list the keys found in Kotlin sources and any keys without a translation. The four system-resource strings live in `app/src/main/res/values/strings.xml` and `app/src/main/res/values-zh-rCN/strings.xml`.
