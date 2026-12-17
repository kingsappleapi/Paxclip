# Paxclip for iOS

Paxclip for iOS is a foreground-only clipboard-history client. It can keep history privately on the iPhone or iPad or synchronize through a folder selected in Files (such as a local-network SMB/NAS share).

The App Store listing and TestFlight beta entry will be added once the official Paxclip distribution channel is published.

The iOS app is built with SwiftUI. It intentionally does not poll the clipboard in the background, because iOS does not allow the same always-on clipboard workflow as desktop operating systems.

## Current Scope

- Optionally require Face ID, Touch ID, or the device passcode whenever Paxclip returns to the foreground. This is off by default.
- Choose private **Local** storage (with optional local encryption password) or **Shared folder** sync.
- Use Shared folder sync with the same selected folder (via Files) and history password on each device. Paxclip keeps a private local cache, merges entries and deletion records while open, and never puts settings or passwords in that folder.
- Show the private local cache immediately in Shared folder mode, then refresh and merge with the selected folder in the background.
- Legacy configurations stored as `server` automatically downgrade to Local storage while keeping existing local history intact.
- Browse Text, Links, and optional Rich Text history.
- Add the current iOS clipboard text into Paxclip while the app is open.
- Use Quick Clip to type a new entry directly, including its optional Name, Group, pinned state, and template setting. An unfinished Quick Clip or existing-entry edit survives leaving or suspending the app until it is saved or explicitly cancelled.
- Optionally offer to add the current iOS clipboard text after each successful unlock and initial history refresh. Paxclip only presents the choice when the pasteboard advertises text. The full-screen choice uses Apple's paste control, so Paste is explicit and Cancel or a VoiceOver scrub leaves history unchanged.
- Copy an entry back to the iOS clipboard. Named links provide one context-aware alternative action: name plus link when ordinary copy uses the bare link, or bare link when the off-by-default name setting is enabled.
- Use the built-in **Quick Clip**, **Add Clipboard to Paxclip**, and **Copy Latest Clip** actions from Shortcuts, Siri, or the iPhone Action Button. The actions honour Paxclip's authentication setting. Copy Latest refreshes synchronized history before choosing an entry and does not replace the clipboard with stale cached data when current history cannot be reached.
- Long-press the Paxclip Home Screen icon for the same Quick Clip, Add Clipboard, and Copy Latest Clip commands.
- View, edit, pin, unpin, delete, search, and filter entries.
- Use VoiceOver-friendly rows and actions so one swipe moves between entries.
- When authentication is enabled, lock whenever Paxclip leaves the foreground and authenticate again when returning.
- Check the shared-folder revision every five seconds while active, load history only when it changed, pause behind Settings or in the background, and back off transient read failures.
- Preserve supported iOS clipboard content across the initial shared-folder refresh and add it only when it is not already in history, so launch capture cannot take ownership of an existing entry.

## Build Notes

Full Xcode is required to compile, sign, and install the iOS app on a device. Xcode Command Line Tools alone are not enough for iOS device deployment.

The app source is under `ClipmanIOS/`. The project is generated from `project.yml` with XcodeGen:

```bash
cd ClipmanIOS
xcodegen generate
open ClipmanIOS.xcodeproj
```

If XcodeGen is not installed:

```bash
/opt/homebrew/bin/brew install xcodegen
```

### Localizations

The shared language pack is `locales/zh-CN.json`. After changing user-facing strings, regenerate
the bundle catalogs and audit coverage:

```bash
python3 tools/build-apple-localizations.py catalog
python3 tools/check-localization.py --strict
```

The generated `ClipmanIOS/Resources/zh-Hans.lproj/Localizable.strings` is bundled automatically;
XcodeGen also lists it through the `ClipmanIOS/Resources` resource path. Runtime strings built on the
fly (enum labels, status messages) go through `Localization.t` / `Localization.format`.

## Accessibility Notes

Rows expose a compact VoiceOver label and custom actions for common operations. Double-tap copies the selected entry to the clipboard. Use the Actions rotor for View, Edit, Pin or Unpin, and Delete.

Use a three-finger swipe up or down to move through history one page at a time. Three-finger left and right swipes continue to switch between enabled history sections.

In Settings, use the VoiceOver scrub gesture to cancel unsaved changes and return to history.

The shared-folder picker and history password fields have explicit VoiceOver labels and instructions. Secure field contents remain hidden. Shared folder sync requires a nonblank, preferably unique history password.

Activate Paxclip's status line to move to the bottom of the current history list. The standard iOS status-bar gesture remains available for returning to the top.

Paxclip's App Shortcuts appear automatically in Apple's Shortcuts app. To use one with the Action Button, choose **Shortcut** in the Action Button settings and select a Paxclip action. Siri phrases include "Create a Quick Clip in Paxclip", "Add clipboard to Paxclip", and "Copy latest from Paxclip".
