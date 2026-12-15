# Write Native File Clipboard Payloads Without Plain-Text Path Fallbacks

Existing Windows code (`src/FileTransferClipboardAdapter.cs`) wrote both `CF_HDROP` and a plain-text file path (`UnicodeText`) to the clipboard, which causes chat apps and text-preferring editors to paste a raw local cache path string instead of the file itself. We decided to prohibit plain-text path fallbacks when placing received files on the system clipboard on both Windows (write only `CF_HDROP` plus `Preferred DropEffect = Copy`) and Android (write only `content://` `ClipData.newUri` plus explicit Share/Open/Save fallbacks), paired with a clipboard sequence/timestamp guard that prevents late transfers from overwriting newer local clipboard contents.

## Considered Options

- **Keep plain-text cache paths alongside native file objects**: Rejected because target applications such as chat inputs or rich editors may prefer plain text and paste meaningless internal cache paths, breaking the product contract that files must be recognized as files rather than path strings.

## Consequences

- Existing Windows tests asserting `UnicodeText` on `FileTransferClipboardAdapter.BuildCopyDataObject` must be updated to assert its absence.
- Copying a local path as text remains an explicit separate user action, never an implicit side effect of cross-device file paste.
