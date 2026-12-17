package me.onj.clipman.filetransfer

import me.onj.clipman.Localization

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import java.io.File

/**
 * Puts cached files where the rest of Android can use them.
 *
 * The platform rules are the design here:
 * * Android never lets a background app read the clipboard, so Paxclip does not try to listen; the
 *   user copies from the inbox screen, and that is the only moment the clipboard is written.
 * * A clipboard entry is a `content://` URI from the FileProvider, never a path string, and it is
 *   written only when the user taps "Copy as file", never automatically.
 * * Sharing and opening are first-class buttons beside copying, because many chat apps paste text or
 *   images only: the honest fallback for a PDF is "share the file", not a fake paste.
 */
class FileClipboardAdapter(private val context: Context) {
    companion object {
        const val AUTHORITY_SUFFIX = ".fileprovider"
        const val MIME_ANY = "*/*"
    }

    fun authority(): String = context.packageName + AUTHORITY_SUFFIX

    fun uriFor(file: File, mimeType: String = FileTransferMime.FALLBACK): Uri =
        FileProvider.getUriForFile(context, authority(), file)

    /** Writes the files as a real file clipboard entry; returns false when the system refuses. */
    fun copyFiles(files: List<File>): Boolean {
        if (files.isEmpty()) return false
        val uris = files.map { uriFor(it) }
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = if (uris.size == 1) {
            ClipData.newUri(context.contentResolver, files[0].name, uris[0])
        } else {
            val first = ClipData.newUri(context.contentResolver, files[0].name, uris[0])
            for (index in 1 until uris.size) {
                first.addItem(ClipData.Item(uris[index]))
            }
            first
        }
        return try {
            clipboard.setPrimaryClip(clip)
            true
        } catch (error: SecurityException) {
            false
        } catch (error: IllegalStateException) {
            // Android 10+ refuses a background clipboard write; the user must be in the app.
            false
        }
    }

    /** Writes plain text to the system clipboard; returns false when the system refuses. */
    fun copyText(text: String): Boolean {
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = ClipData.newPlainText("Paxclip", text)
        return try {
            clipboard.setPrimaryClip(clip)
            true
        } catch (error: SecurityException) {
            false
        } catch (error: IllegalStateException) {
            false
        }
    }

    /** Reads plain text from the system clipboard while the app is in foreground. */
    fun readClipboardText(): String? = runCatching {
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.primaryClip
            ?.takeIf { it.itemCount > 0 }
            ?.getItemAt(0)
            ?.coerceToText(context)
            ?.toString()
            ?.takeIf { it.isNotEmpty() }
    }.getOrNull()

    /** Opens the system share sheet for plain text. */
    fun shareText(text: String): Boolean {
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
        return startChooser(intent, Localization.t("Share text"))
    }

    /** Opens the system share sheet with the cached files, which is the route that always works. */
    fun shareFiles(files: List<File>, mimeType: String = MIME_ANY): Boolean {
        if (files.isEmpty()) return false
        val uris = ArrayList(files.map { uriFor(it, mimeType) })
        val intent = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).apply {
                type = mimeType
                putExtra(Intent.EXTRA_STREAM, uris[0])
            }
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = mimeType
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
            }
        }
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        return startChooser(intent, Localization.t("Share files"))
    }

    /** Opens the file in whatever app owns that type; Paxclip never launches anything by itself. */
    fun openFile(file: File, mimeType: String): Boolean {
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uriFor(file, mimeType), mimeType)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return try {
            context.startActivity(intent)
            true
        } catch (error: android.content.ActivityNotFoundException) {
            false
        }
    }

    /** Saves a copy outside the cache through the system document picker. */
    fun saveIntent(file: File, mimeType: String): Intent =
        Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            putExtra(Intent.EXTRA_TITLE, file.name)
        }

    private fun startChooser(intent: Intent, title: String): Boolean {
        val chooser = Intent.createChooser(intent, title).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            context.startActivity(chooser)
            true
        } catch (error: android.content.ActivityNotFoundException) {
            false
        }
    }
}