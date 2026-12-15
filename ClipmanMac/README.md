# Paxclip for macOS

Native macOS implementation of Paxclip, sharing the same text-history `.clipdb` database contract as the Windows Paxclip project.

## Project Shape

Swift package targets:

- `PaxclipCore`: shared `.clipdb` codec and models.
- `Paxclip`: AppKit menu-bar application.
- `PaxclipCodecSmoke`: codec smoke tests for compressed and encrypted database round-trips.
- `PaxclipSyncSmoke`: shared-history folder watcher/reload smoke tests.
- `PaxclipFileHistorySmoke`: machine-specific file-history `.clipdb` smoke tests.

## Storage

The shared text history database is always named:

```text
Paxclip-history.clipdb
```

Preferences choose a Paxclip data folder and the app derives that file name inside it. File clipboard events are stored separately in a machine-specific database beside it:

```text
<MachineName>-file-history.clipdb
```

The file-history database stores file paths and event metadata, not file contents. It uses the same history password as the shared text database when one is configured.

The active machine settings file also lives in the selected data folder:

```text
<MachineName>-settings.json
```

macOS keeps only a small Application Support pointer so it can find that folder again on launch.

An install that used the older Clipman name is migrated once, on the first Paxclip launch: `~/Library/Application Support/Clipman` is moved to `~/Library/Application Support/Paxclip`, `clipman-history.clipdb` becomes `Paxclip-history.clipdb` in the data folder, and saved passwords are read from the old Keychain entries and re-saved under the Paxclip names. `clipman-legacy-migration.json` in the Application Support folder records what was moved.

Ignored applications are machine-specific settings. Add one Mac app name, bundle identifier, or executable name per line in Preferences, such as `Safari`, `com.apple.TextEdit`, or `KeePassXC`. When the foreground app matches that list, Paxclip does not capture text or file clipboard changes from it.

## Smoke Test

The normal development build runs all three smoke executables and keeps compiler output beneath `~/Projects/Codex/Temp/clipman`:

```bash
Scripts/build-dev-app.sh
```

When database compatibility changes, also perform a manual cross-platform smoke:

1. Windows writes a text entry and Mac reads it.
2. Mac writes a text entry and Windows reads it.
3. Source machine names survive both ways.
4. Encrypted databases reject wrong passwords without corrupting the file.
5. Finder/file clipboard events appear in File History and do not appear in shared Text History.

## Window and Menu Bar

Paxclip keeps its menu extra while running. Opening History, Preferences, Secrets, or Sync Rules shows Paxclip in the Dock and Command-Tab with native menus. After the last window closes, Paxclip returns to menu-extra-only mode without quitting clipboard monitoring.

The native menu bar provides Paxclip, File, Edit, Actions, Groups, Quick Paste, View, Window, and Help menus. Check for Updates is in the Paxclip menu. History commands follow the current tab and selection. Commands that require a history selection are disabled when another Paxclip window has focus. In File History, Actions also provides Clear Unpinned File History and Remove Unavailable File Events. Clearing asks for confirmation and never deletes files from disk.

## History Window Shortcuts

The history window includes an accessible toolbar after the history type control. Set Group, Set to current filter, Filter, selected group status, Sort, Direction, and Preferences remain available there without adding extra Tab stops. Use the native menu bar for the full command set.

- `Command+1` through `Command+4`: switch to the visible history area currently shown at that position. The View menu shows the current assignments.
- `Option+Left` or `Option+Right`: move the focused history tab, keep focus on it, and update the positional `Command+number` assignments.
- `Tab` or `Shift+Tab`: move between search, the selected history tab, available toolbar controls and the history list. Dialogs also include buttons, checkboxes and pop-up menus, without changing the system keyboard-navigation preference.
- `Command+G`: group selected text entries.
- `Option+G`: open the group filter menu.
- `Option+1` through `Option+0`: apply one of the first ten group filters in menu order: All, Pinned, Named, Ungrouped, then custom groups.
- `Control+1` through `Control+0`: choose one of the first ten pinned items in the active history.
- `Option+Up` or `Option+Down`: move selected entries in manual order.
- `Enter`: choose the selected text entry or restore the selected file event.
- `Shift+Enter`: pin or unpin the selected item.
- `Command+C`: copy selected text entries or selected file paths.
- `Command+X`: cut selected text entries.
- `Command+V`: paste clipboard text after the selected text entry.
- `Command+N`: open Quick Clip and type a new saved entry directly.
- `Option+Enter`: open the selected standalone HTTP or HTTPS link in the default browser.
- In the `F4` review text, `Command+C` copies highlighted text. When the clip contains web addresses, `Tab` moves to Links, where `Command+C` copies the selected address and `Return` opens it. Both leave the review window open.
- In the `F4` Details table, use the arrow keys to choose a field and press `F1` for help with that field.
- `Command+I`: import clipboard entries from `.clipdb`, JSON, or text.
- `Command+E`: export clipboard entries to `.clipdb`, JSON, or text.
- `Command+Shift+R`: remove URL tracking from selected text entries.
- `Command+Shift+S`: clean selected links for sharing.
- `Command+Enter`: go to the selected file-history file or folder in Finder.
- `Command+Backspace`: delete selected unpinned items.
- `Control+Backspace`: clear unpinned File History after confirmation.
- `Option+Backspace`: remove unavailable unpinned file-history events.
- `Backspace`: jump to the first normal item below pinned items.
- `Home` or `End`: jump to the first or last history row.
- `Page Up` or `Page Down`: move through the history list by page.
- `Command+F`: focus search.
- `Escape`: hide the history window.
- `Command+W`: close the focused Paxclip window. Closing History hides it in the menu bar.

Preferences can assign an optional global Quick Clip hotkey. It is unset by default and opens the same editor from another application without reading or replacing the current clipboard.

Add current clipboard item on start adds genuinely new content but leaves an existing entry or file event unchanged, including its original device, group, and timestamp.

For VoiceOver users, the native File, Edit, Actions, Groups, Quick Paste, View, Window, and Help menus provide history commands while a Paxclip window is open. If macOS reports a new Paxclip window but focus lands badly, press the Show History global hotkey once to dismiss the window and again to reopen it with a fresh focus attempt.

## Localizations

`locales/zh-CN.json` is shared by the Windows and Linux clients (the English sentence is the key);
the Mac client resolves the same sentences through its `Localizable.strings` resource. After changing
user-facing strings, regenerate the catalogs and audit coverage:

```bash
python3 tools/build-apple-localizations.py catalog
python3 tools/check-localization.py --strict
```

The generated file is `Sources/Clipman/Resources/zh-Hans.lproj/Localizable.strings`; both app build
scripts copy it into the bundle. The client looks strings up through its `Localization.t` wrapper,
which also records the English key behind a translated title so the F1 contextual help dictionary
keeps matching after translation.

## Development App Build

Build a normal launchable development app with:

```bash
Scripts/build-dev-app.sh
```

The app is created at:

```text
~/Projects/Codex/Temp/clipman/mac-dev/Paxclip.app
```

Compiler intermediates are removed after each build so the source tree remains clean.

To rebuild and restart it after changes:

```bash
Scripts/build-dev-app.sh --restart
```

This is an ad-hoc signed development app, not a notarized public release.

## Release Zip

Build a release app zip for testers with:

```bash
Scripts/package-release.sh
```

The default Apple Silicon signed and notarized ZIP is created at:

```text
~/Projects/Codex/Temp/clipman/mac-release-dist/Paxclip-macOS-<version>.zip
```

Set `CLIPMAN_MAC_ARCH=x86_64` to build the Intel ZIP named `Paxclip-macOS-Intel-<version>.zip` instead. Each package contains a single-architecture app for macOS 13 or later. The in-app updater selects the matching architecture automatically.

On Apple Silicon without Rosetta, explicitly setting `CLIPMAN_MAC_CROSS_COMPILE_ONLY=1` alongside `CLIPMAN_MAC_ARCH=x86_64` builds the Intel package without executing its Intel runtime smoke tests. Architecture, signing, notarization and package checks still run. Run the native Apple Silicon codec, sync and file-history tests separately, and record Intel runtime testing as unverified rather than passed. The default packaging path continues to require runtime smoke tests.

For a Mac-only release, `VERSION` supplies the Mac app and ZIP version without changing other clients. Update or remove that file when the next coordinated release catches up.

Testers should unzip it, move or drag `Paxclip.app` into `/Applications`, and open it normally. The package is Developer ID signed, notarized by Apple, stapled, and verified with Gatekeeper before release.

In Preferences, enable `Run Paxclip at login` after the app is in `/Applications`. This writes a per-user LaunchAgent pointing at the current app bundle path, so if the app is moved later, save Preferences again to refresh the login item.

For a startup problem that prevents the menu extra from appearing, quit or force-quit every existing Paxclip process and run:

```bash
CLIPMAN_DEBUG_LOG=1 /Applications/Paxclip.app/Contents/MacOS/Paxclip 2>&1 | tee ~/Desktop/clipman-debug.log
```

The opt-in console trace records startup phases, result states, timings, and error types. It does not record passwords, server tokens, clipboard contents, or history data. Normal launches remain silent.
