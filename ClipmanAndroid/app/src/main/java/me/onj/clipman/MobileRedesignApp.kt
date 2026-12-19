package me.onj.clipman

import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import me.onj.clipman.filetransfer.FileClipboardAdapter
import me.onj.clipman.filetransfer.FileTransferCache
import me.onj.clipman.filetransfer.FileTransferClipAnnouncer
import me.onj.clipman.filetransfer.FileTransferDiscovery
import me.onj.clipman.filetransfer.FileTransferFilter
import me.onj.clipman.filetransfer.FileTransferFilterRules
import me.onj.clipman.filetransfer.FileTransferForegroundService
import me.onj.clipman.filetransfer.FileTransferIdentity
import me.onj.clipman.filetransfer.FileTransferInboxStore
import me.onj.clipman.filetransfer.FileTransferLocalIdentity
import me.onj.clipman.filetransfer.FileTransferMime
import me.onj.clipman.filetransfer.FileTransferOutbox
import me.onj.clipman.filetransfer.FileTransferOutboxStore
import me.onj.clipman.filetransfer.FileTransferPairingClient
import me.onj.clipman.filetransfer.FileTransferPairingOutcome
import me.onj.clipman.filetransfer.FileTransferRuntime
import me.onj.clipman.filetransfer.FileTransferSender
import me.onj.clipman.filetransfer.FileTransferTls
import me.onj.clipman.filetransfer.FileTransferTrustStore
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * The redesigned mobile home: four first-level tabs (Inbox, Send, Devices, Settings) on the same
 * moss-green palette as the desktop redesign. It drives the existing LAN transfer stack directly;
 * the previous clipboard history and full settings screen stay reachable from Settings.
 */

private object MobilePalette {
    val Bg = Color(0xFFF2F4F1)
    val Surface = Color(0xFFFFFFFF)
    val Surface2 = Color(0xFFF7F9F6)
    val Ink = Color(0xFF1D2723)
    val Ink2 = Color(0xFF55615B)
    val Ink3 = Color(0xFF8A948E)
    val Line = Color(0xFFE3E8E3)
    val Accent = Color(0xFF3F6F5F)
    val AccentStrong = Color(0xFF335C4E)
    val AccentSoft = Color(0xFFE6F0EC)
    val Warn = Color(0xFF9A6418)
    val WarnSoft = Color(0xFFFAF1E1)
    val Danger = Color(0xFFA4493D)
    val DangerSoft = Color(0xFFF8EAE7)
    val DotOff = Color(0xFFC5CEC8)
}

private enum class MobileTab(val labelKey: String, val glyph: String) {
    Inbox("Inbox", "↓"),
    Send("Send", "↑"),
    Devices("Devices", "◎"),
    Settings("Settings", "≡")
}

private enum class UserFileState(val labelKey: String) {
    Waiting("Waiting for download"),
    Downloading("Downloading"),
    Cached("Cached"),
    Expired("Expired")
}

private enum class MButtonKind { Primary, Soft, Ghost }

private data class PickedFile(val uri: Uri, val name: String, val size: Long)

private data class SentItem(
    val title: String,
    val sizeBytes: Long,
    val targetName: String,
    val sentAtMs: Long
)

private fun userFileState(record: FileTransferInboxStore.Record): UserFileState = when (record.state) {
    FileTransferInboxStore.STATE_WAITING_DOWNLOAD, FileTransferInboxStore.STATE_FAILED -> UserFileState.Waiting
    FileTransferInboxStore.STATE_WAITING_TRANSFER, FileTransferInboxStore.STATE_TRANSFERRING -> UserFileState.Downloading
    FileTransferInboxStore.STATE_CACHED -> UserFileState.Cached
    FileTransferInboxStore.STATE_EXPIRED, FileTransferInboxStore.STATE_CLEANED -> UserFileState.Expired
    else -> UserFileState.Waiting
}

private fun mobileBytes(bytes: Long): String = when {
    bytes >= 1024L * 1024L * 1024L -> String.format(Locale.US, "%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0))
    bytes >= 1024L * 1024L -> String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
    bytes >= 1024L -> String.format(Locale.US, "%.1f KB", bytes / 1024.0)
    else -> "$bytes B"
}

private fun relativeTime(unixMs: Long): String {
    val diff = System.currentTimeMillis() - unixMs
    return when {
        diff in 0 until 60_000L -> Localization.t("Just now")
        diff in 0 until 3_600_000L -> Localization.format("{0} min ago", diff / 60_000L)
        diff in 0 until 86_400_000L -> Localization.format("{0} h ago", diff / 3_600_000L)
        else -> SimpleDateFormat("MM-dd HH:mm", Locale.getDefault()).format(Date(unixMs))
    }
}

private fun extensionLabel(name: String): String {
    val ext = name.substringAfterLast('.', "").trim()
    return if (ext.isEmpty() || ext.length > 5) "FILE" else ext.uppercase(Locale.ROOT).take(4)
}

private fun readPickedFile(context: Context, uri: Uri): PickedFile {
    var name = uri.lastPathSegment?.substringAfterLast('/') ?: "file"
    var size = 0L
    runCatching {
        context.contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null,
            null,
            null
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0 && !cursor.isNull(nameIndex)) {
                    name = cursor.getString(nameIndex) ?: name
                }
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                    size = cursor.getLong(sizeIndex)
                }
            }
        }
    }
    return PickedFile(uri, name, size)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PaxclipMobileApp(
    settings: AndroidSettings,
    appIsForeground: Boolean,
    onOpenLegacy: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val store = remember { FileTransferInboxStore(File(context.filesDir, "file-transfer/inbox.json")) }
    val cache = remember { FileTransferCache(File(context.cacheDir, "file-clipboard-cache")) }
    val trust = remember { FileTransferTrustStore(File(context.filesDir, "file-transfer/paired-devices.json")) }
    val adapter = remember { FileClipboardAdapter(context) }
    val discovery = remember { FileTransferDiscovery(context, trust) }
    val outbox = remember { FileTransferOutbox.store(context) }

    var tab by remember { mutableStateOf(MobileTab.Inbox) }
    var transferEnabled by remember { mutableStateOf(settings.fileTransferEnabled) }
    var backgroundReceive by remember { mutableStateOf(settings.backgroundReceive) }
    var preferredPeerId by remember { mutableStateOf(settings.preferredFilePeerId) }
    var records by remember { mutableStateOf(store.all()) }
    var offers by remember { mutableStateOf(outbox.all()) }
    var pairedDevices by remember { mutableStateOf(trust.devices()) }
    var peers by remember { mutableStateOf(emptyList<FileTransferDiscovery.Peer>()) }
    var message by remember { mutableStateOf("") }
    var cacheUsedBytes by remember { mutableStateOf(cache.totalBytes() + outbox.stagingBytes()) }

    var pickedUris by remember { mutableStateOf(emptyList<Uri>()) }
    var pickedMeta by remember { mutableStateOf(emptyList<PickedFile>()) }
    var sending by remember { mutableStateOf(false) }
    var selectedTargetId by remember { mutableStateOf<String?>(null) }
    var recentSent by remember { mutableStateOf(emptyList<SentItem>()) }

    var unpairCandidate by remember { mutableStateOf<FileTransferTrustStore.Device?>(null) }
    var moreRecord by remember { mutableStateOf<FileTransferInboxStore.Record?>(null) }
    var showTargetSheet by remember { mutableStateOf(false) }
    var showPairSheet by remember { mutableStateOf(false) }
    var showStorageSheet by remember { mutableStateOf(false) }
    var showAdvancedSheet by remember { mutableStateOf(false) }
    var pairingPeerId by remember { mutableStateOf<String?>(null) }
    var pairingStatus by remember { mutableStateOf("") }
    var pendingSaveFile by remember { mutableStateOf<File?>(null) }

    val listening by FileTransferRuntime.listeningState.collectAsState()
    val pendingPairPrompt by FileTransferRuntime.pendingPairPrompt.collectAsState()
    val inboxRevision by FileTransferRuntime.inboxRevision.collectAsState()
    val trustRevision by FileTransferRuntime.trustRevision.collectAsState()

    fun refreshNow() {
        records = store.all()
        offers = outbox.all()
        pairedDevices = trust.devices()
        cacheUsedBytes = cache.totalBytes() + outbox.stagingBytes()
    }

    val saveLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        val targetFile = pendingSaveFile
        pendingSaveFile = null
        val uri = result.data?.data
        if (result.resultCode == android.app.Activity.RESULT_OK && targetFile != null && uri != null) {
            scope.launch {
                val saved = withContext(Dispatchers.IO) {
                    runCatching {
                        context.contentResolver.openOutputStream(uri)?.use { output ->
                            targetFile.inputStream().use { input -> input.copyTo(output) }
                        } != null
                    }.getOrDefault(false)
                }
                message = if (saved) {
                    Localization.format("Saved {0}.", targetFile.name)
                } else {
                    Localization.format("Could not save {0}.", targetFile.name)
                }
            }
        }
    }

    val openFilePicker = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (!uris.isNullOrEmpty()) {
            scope.launch {
                val described = withContext(Dispatchers.IO) {
                    uris.map { readPickedFile(context, it) }
                }
                val nextUris = pickedUris.toMutableList()
                val nextMeta = pickedMeta.toMutableList()
                for (item in described) {
                    if (!nextUris.contains(item.uri)) {
                        nextUris.add(item.uri)
                        nextMeta.add(item)
                    }
                }
                pickedUris = nextUris
                pickedMeta = nextMeta
            }
        }
    }

    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) {
            runCatching {
                val identity = FileTransferIdentity.load(context)
                discovery.setOwnDeviceId(identity.deviceId)
            }
            runCatching {
                store.expire()
                cache.sweep()
                outbox.sweep()
                store.load()
                trust.load()
            }
        }
        refreshNow()
    }

    // The master switch owns the foreground receiver. With background receiving off, the receiver
    // stops as soon as the app leaves the foreground; active downloads still finish.
    LaunchedEffect(transferEnabled, backgroundReceive, appIsForeground) {
        if (transferEnabled && (backgroundReceive || appIsForeground)) {
            if (!FileTransferRuntime.listeningState.value.active) {
                runCatching { FileTransferForegroundService.startReceiving(context) }
            }
        } else if (!transferEnabled || !appIsForeground) {
            runCatching { FileTransferForegroundService.stopReceiving(context) }
            if (!appIsForeground && !backgroundReceive) {
                message = Localization.t("Background receiving is off, so Paxclip is not receiving files now.")
            }
        }
    }

    // Discovery only runs while the app is in front and cross-device transfer is enabled.
    LaunchedEffect(transferEnabled, appIsForeground) {
        if (transferEnabled && appIsForeground) {
            runCatching { discovery.start { found -> peers = found } }
        } else {
            runCatching { discovery.stop() }
            if (!transferEnabled) peers = emptyList()
        }
    }

    DisposableEffect(Unit) {
        onDispose { runCatching { discovery.stop() } }
    }

    LaunchedEffect(inboxRevision) {
        withContext(Dispatchers.IO) {
            runCatching {
                store.load()
                outbox.load()
            }
        }
        refreshNow()
    }

    LaunchedEffect(trustRevision) {
        withContext(Dispatchers.IO) { runCatching { trust.load() } }
        runCatching { discovery.refreshTrust() }
        refreshNow()
    }

    fun downloadRecord(record: FileTransferInboxStore.Record, peer: FileTransferDiscovery.Peer?) {
        val address = peer?.address?.ifEmpty { record.sourceAddress } ?: record.sourceAddress
        val port = peer?.port?.takeIf { it > 0 } ?: record.sourcePort
        val pin = peer?.certificatePin ?: record.sourcePin
        if (address.isEmpty() || port <= 0) {
            message = Localization.t("The sending device is not currently reachable on this Wi-Fi.")
            return
        }
        if (peer != null) {
            record.sourceAddress = peer.address
            record.sourcePort = peer.port
            record.sourcePin = peer.certificatePin
            store.upsert(record)
        }
        FileTransferForegroundService.start(context, record.clipId, address, port, pin)
    }

    fun removeRecord(record: FileTransferInboxStore.Record) {
        cache.removeClip(record.clipId)
        store.remove(record.clipId)
        refreshNow()
        message = Localization.t("Removed from the inbox.")
    }

    fun saveRecordFile(record: FileTransferInboxStore.Record) {
        val files = record.cachedPaths.map { File(it) }
        val target = files.firstOrNull()
        if (target == null) {
            message = Localization.t("The cached files are no longer on this phone.")
            return
        }
        val mime = FileTransferMime.typeOf(FileTransferFilter.extensionOf(target.name))
        pendingSaveFile = target
        runCatching { saveLauncher.launch(adapter.saveIntent(target, mime)) }.onFailure {
            pendingSaveFile = null
            message = Localization.t("No document picker is available on this device.")
        }
    }

    fun openRecordFile(record: FileTransferInboxStore.Record) {
        val target = record.cachedPaths.map { File(it) }.firstOrNull() ?: return
        val mime = FileTransferMime.typeOf(FileTransferFilter.extensionOf(target.name))
        if (!adapter.openFile(target, mime)) {
            message = Localization.t("No app can open this file type.")
        }
    }

    fun shareRecordFiles(record: FileTransferInboxStore.Record) {
        val files = record.cachedPaths.map { File(it) }
        if (files.isEmpty() || !adapter.shareFiles(files)) {
            message = Localization.t("No app accepted a share for this file.")
        }
    }

    fun pairWithPeer(peer: FileTransferDiscovery.Peer) {
        if (pairingPeerId != null) return
        pairingPeerId = peer.deviceId
        pairingStatus = Localization.format("Sending a pairing request to {0}...", peer.name)
        scope.launch {
            val outcome = withContext(Dispatchers.IO) {
                runCatching {
                    val identity = FileTransferIdentity.load(context)
                    val deviceName = Build.MODEL?.takeIf { it.isNotBlank() }
                        ?: Localization.t("Android device")
                    FileTransferPairingClient.requestPairing(
                        socketFactory = FileTransferTls.clientFactory(context, peer.certificatePin),
                        host = peer.address,
                        port = peer.port,
                        expectedPin = peer.certificatePin,
                        expectedDeviceId = peer.deviceId,
                        identity = FileTransferLocalIdentity(
                            identity.deviceId,
                            deviceName,
                            identity.certificatePin
                        ),
                        listenPort = FileTransferRuntime.listeningState.value.port,
                        trustStore = trust,
                        onStatus = { status ->
                            scope.launch(Dispatchers.Main) {
                                if (pairingPeerId == peer.deviceId) pairingStatus = status
                            }
                        }
                    )
                }.getOrElse { error ->
                    FileTransferPairingOutcome(
                        succeeded = false,
                        reason = "pairing_failed",
                        message = error.message ?: Localization.t("Pairing failed.")
                    )
                }
            }
            pairingPeerId = null
            val outcomeMessage = when {
                outcome.succeeded && outcome.alreadyPaired -> Localization.format("{0} is already paired.", peer.name)
                outcome.succeeded -> Localization.format("Paired with {0}.", peer.name)
                else -> outcome.message.ifEmpty { Localization.t("Pairing failed.") }
            }
            pairingStatus = outcomeMessage
            message = outcomeMessage
            if (outcome.succeeded) {
                FileTransferRuntime.notifyTrustChanged()
                refreshNow()
            }
        }
    }

    fun sendPickedFiles(target: FileTransferDiscovery.Peer) {
        if (sending || pickedUris.isEmpty()) return
        val uris = pickedUris
        val meta = pickedMeta
        sending = true
        message = Localization.format("Sending {0} file(s) to {1}…", uris.size, target.name)
        scope.launch {
            val outcome = withContext(Dispatchers.IO) {
                runCatching {
                    FileTransferSender.sendSelection(
                        context = context,
                        peer = target,
                        listenPort = FileTransferRuntime.listeningState.value.port,
                        uris = uris,
                        rules = FileTransferFilterRules.DEFAULT
                    )
                }.getOrElse { error ->
                    FileTransferSender.Result(
                        succeeded = false,
                        announced = false,
                        reason = "send_failed",
                        message = error.message ?: Localization.t("Could not send file.")
                    )
                }
            }
            sending = false
            refreshNow()
            if (outcome.succeeded) {
                if (!outcome.announced) {
                    recentSent = listOf(
                        SentItem(
                            title = meta.joinToString(", ") { it.name }.ifEmpty { Localization.t("Files") },
                            sizeBytes = outcome.bytes,
                            targetName = target.name,
                            sentAtMs = System.currentTimeMillis()
                        )
                    ) + recentSent
                }
                message = if (outcome.announced) {
                    Localization.format("Offered {0} file(s) to {1}. The computer downloads them when it is ready.", outcome.fileCount, target.name)
                } else {
                    Localization.format("Sent {0} file(s) to {1}.", outcome.fileCount, target.name)
                }
                pickedUris = emptyList()
                pickedMeta = emptyList()
            } else {
                message = outcome.message.ifEmpty { Localization.t("Could not send file.") }
            }
        }
    }

    val prompt = pendingPairPrompt
    if (prompt != null) {
        var remainingSeconds by remember(prompt) {
            mutableStateOf(maxOf(0L, (prompt.request.expiresAtMs - System.currentTimeMillis() + 999L) / 1000L))
        }
        LaunchedEffect(prompt) {
            while (true) {
                val next = maxOf(0L, (prompt.request.expiresAtMs - System.currentTimeMillis() + 999L) / 1000L)
                remainingSeconds = next
                if (next <= 0L) break
                delay(1000L)
            }
        }
        AlertDialog(
            onDismissRequest = { prompt.decline() },
            title = { Text(Localization.format("Pair with {0}?", prompt.request.deviceName)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(Localization.format("Device: {0}", prompt.request.deviceName))
                    if (prompt.request.address.isNotEmpty()) {
                        Text(Localization.format("Address: {0}", prompt.request.address))
                    }
                    Text(Localization.format("Fingerprint: {0}", prompt.request.fingerprint))
                    Text(Localization.format("Expires in {0}s", remainingSeconds))
                }
            },
            confirmButton = {
                TextButton(onClick = { prompt.approve() }) { Text(Localization.t("Approve")) }
            },
            dismissButton = {
                TextButton(onClick = { prompt.decline() }) { Text(Localization.t("Decline")) }
            }
        )
    }

    val unpairTarget = unpairCandidate
    if (unpairTarget != null) {
        AlertDialog(
            onDismissRequest = { unpairCandidate = null },
            title = { Text(Localization.format("Unpair from {0}?", unpairTarget.name)) },
            text = { Text(Localization.t("This phone will stop exchanging files with that computer until it is paired again.")) },
            confirmButton = {
                TextButton(onClick = {
                    unpairCandidate = null
                    scope.launch {
                        withContext(Dispatchers.IO) { runCatching { trust.remove(unpairTarget.deviceId) } }
                        if (preferredPeerId == unpairTarget.deviceId) {
                            settings.preferredFilePeerId = ""
                            preferredPeerId = ""
                        }
                        runCatching { discovery.refreshTrust() }
                        FileTransferRuntime.notifyTrustChanged()
                        refreshNow()
                        message = Localization.format("Unpaired {0}.", unpairTarget.name)
                    }
                }) { Text(Localization.t("Unpair"), color = MobilePalette.Danger) }
            },
            dismissButton = {
                TextButton(onClick = { unpairCandidate = null }) { Text(Localization.t("Cancel")) }
            }
        )
    }

    val onlinePeers = peers.filter { it.usable }
    val sendTarget = onlinePeers.firstOrNull { it.deviceId == selectedTargetId }
        ?: onlinePeers.firstOrNull { it.deviceId == preferredPeerId }
        ?: onlinePeers.firstOrNull()
    val waitingCount = records.count { !it.isText && userFileState(it) == UserFileState.Waiting }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(MobilePalette.Bg)
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            Box(modifier = Modifier.weight(1f)) {
                when (tab) {
                    MobileTab.Inbox -> InboxPage(
                        records = records,
                        peers = peers,
                        listening = listening,
                        transferEnabled = transferEnabled,
                        message = message,
                        onDismissMessage = { message = "" },
                        onEnableTransfer = {
                            transferEnabled = true
                            settings.fileTransferEnabled = true
                        },
                        onOpenSettings = { tab = MobileTab.Settings },
                        onGoDevices = { tab = MobileTab.Devices },
                        onDownload = { record, peer -> downloadRecord(record, peer) },
                        onOpenMore = { moreRecord = it },
                        onCopyText = { record ->
                            val copied = adapter.copyText(record.textContent)
                            message = if (copied) {
                                Localization.t("Copied text. Paste it anywhere.")
                            } else {
                                Localization.t("Android only allows copying while Paxclip is in front.")
                            }
                        },
                        onShareText = { record ->
                            if (!adapter.shareText(record.textContent)) {
                                message = Localization.t("No app accepted a share for this text.")
                            }
                        },
                        onShareFiles = { record -> shareRecordFiles(record) },
                        onOpenFile = { record -> openRecordFile(record) },
                        onSaveFile = { record -> saveRecordFile(record) },
                        onRemoveRecord = { record -> removeRecord(record) }
                    )

                    MobileTab.Send -> SendPage(
                        transferEnabled = transferEnabled,
                        message = message,
                        onDismissMessage = { message = "" },
                        onEnableTransfer = {
                            transferEnabled = true
                            settings.fileTransferEnabled = true
                        },
                        onlinePeers = onlinePeers,
                        target = sendTarget,
                        preferredPeerId = preferredPeerId,
                        sending = sending,
                        pickedMeta = pickedMeta,
                        offers = offers,
                        recentSent = recentSent,
                        onChooseTarget = { showTargetSheet = true },
                        onPickFiles = {
                            runCatching { openFilePicker.launch(arrayOf("*/*")) }.onFailure {
                                message = Localization.t("No document picker is available on this device.")
                            }
                        },
                        onRemovePicked = { uri ->
                            pickedUris = pickedUris.filterNot { it == uri }
                            pickedMeta = pickedMeta.filterNot { it.uri == uri }
                        },
                        onSend = { target -> sendPickedFiles(target) },
                        onWithdraw = { record ->
                            scope.launch {
                                withContext(Dispatchers.IO) {
                                    runCatching { FileTransferSender.withdraw(context, record.clipId) }
                                }
                                refreshNow()
                                message = Localization.t("No longer offering those files.")
                            }
                        },
                        onGoDevices = { tab = MobileTab.Devices }
                    )

                    MobileTab.Devices -> DevicesPage(
                        deviceName = settings.deviceName,
                        listening = listening,
                        transferEnabled = transferEnabled,
                        pairedDevices = pairedDevices,
                        peers = peers,
                        preferredPeerId = preferredPeerId,
                        message = message,
                        onDismissMessage = { message = "" },
                        onSendFile = { deviceId ->
                            selectedTargetId = deviceId
                            tab = MobileTab.Send
                        },
                        onSetPreferred = { deviceId ->
                            settings.preferredFilePeerId = deviceId
                            preferredPeerId = deviceId
                            message = Localization.t("This computer will be picked first when sending files.")
                        },
                        onUnpair = { device -> unpairCandidate = device },
                        onOpenPairing = {
                            pairingStatus = ""
                            showPairSheet = true
                        }
                    )

                    MobileTab.Settings -> SettingsPage(
                        transferEnabled = transferEnabled,
                        backgroundReceive = backgroundReceive,
                        cacheUsedBytes = cacheUsedBytes,
                        listening = listening,
                        onTransferChanged = { enabled ->
                            transferEnabled = enabled
                            settings.fileTransferEnabled = enabled
                        },
                        onBackgroundChanged = { enabled ->
                            backgroundReceive = enabled
                            settings.backgroundReceive = enabled
                        },
                        onOpenStorage = {
                            refreshNow()
                            showStorageSheet = true
                        },
                        onOpenAdvanced = {
                            refreshNow()
                            showAdvancedSheet = true
                        },
                        onOpenLegacy = onOpenLegacy
                    )
                }
            }
            MobileBottomBar(
                current = tab,
                waitingCount = waitingCount,
                onSelect = { tab = it }
            )
        }

        if (showTargetSheet) {
            ModalBottomSheet(
                onDismissRequest = { showTargetSheet = false },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = MobilePalette.Surface
            ) {
                SheetHeader(
                    title = Localization.t("Send to"),
                    onClose = { showTargetSheet = false }
                )
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 20.dp, end = 20.dp, bottom = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    onlinePeers.forEach { peer ->
                        val chosen = sendTarget?.deviceId == peer.deviceId
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(if (chosen) MobilePalette.AccentSoft else MobilePalette.Surface2)
                                .clickable {
                                    selectedTargetId = peer.deviceId
                                    showTargetSheet = false
                                }
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(peer.name, color = MobilePalette.Ink, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                                Text(
                                    Localization.t("Online on this Wi-Fi"),
                                    color = MobilePalette.Ink2,
                                    fontSize = 12.sp
                                )
                            }
                            if (peer.deviceId == preferredPeerId) {
                                Pill(Localization.t("Preferred"), MobilePalette.AccentStrong, MobilePalette.AccentSoft)
                            }
                            if (chosen) {
                                Spacer(modifier = Modifier.width(6.dp))
                                Text("✓", color = MobilePalette.AccentStrong, fontWeight = FontWeight.Bold)
                            }
                        }
                    }
                }
            }
        }

        if (showPairSheet) {
            val unpaired = peers.filter {
                !it.isPaired && it.supportsMetadataFirst && it.address.isNotEmpty() &&
                    it.port > 0 && it.certificatePin.length == 64
            }
            ModalBottomSheet(
                onDismissRequest = { showPairSheet = false },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = MobilePalette.Surface
            ) {
                SheetHeader(title = Localization.t("Pair a computer"), onClose = { showPairSheet = false })
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 20.dp, end = 20.dp, bottom = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text(
                        Localization.t("Computers on this Wi-Fi appear below. Tap Pair, then approve the request on the computer."),
                        color = MobilePalette.Ink2,
                        fontSize = 13.sp
                    )
                    if (unpaired.isEmpty()) {
                        Text(
                            if (discovery.lastError.isEmpty()) {
                                Localization.t("Looking for other Paxclip devices…")
                            } else {
                                discovery.lastError
                            },
                            color = MobilePalette.Ink3,
                            fontSize = 13.sp
                        )
                    }
                    unpaired.forEach { peer ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(MobilePalette.Surface2)
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(peer.name, color = MobilePalette.Ink, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                                Text(
                                    if (peer.reason.isNotBlank()) peer.reason else Localization.t("Nearby computer"),
                                    color = MobilePalette.Ink2,
                                    fontSize = 12.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            Spacer(modifier = Modifier.width(8.dp))
                            MButton(
                                text = if (pairingPeerId == peer.deviceId) Localization.t("Pairing…") else Localization.t("Pair"),
                                onClick = { pairWithPeer(peer) },
                                enabled = pairingPeerId == null
                            )
                        }
                    }
                    if (pairingStatus.isNotEmpty()) {
                        Text(pairingStatus, color = MobilePalette.Ink2, fontSize = 13.sp)
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        MButton(
                            text = Localization.t("Search again"),
                            onClick = {
                                runCatching {
                                    discovery.stop()
                                    discovery.start { found -> peers = found }
                                }
                                pairingStatus = Localization.t("Looking for other Paxclip devices…")
                            },
                            kind = MButtonKind.Ghost,
                            compact = false,
                            modifier = Modifier.weight(1f)
                        )
                        MButton(
                            text = Localization.t("Done"),
                            onClick = { showPairSheet = false },
                            kind = MButtonKind.Soft,
                            compact = false,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
            }
        }

        if (showStorageSheet) {
            ModalBottomSheet(
                onDismissRequest = { showStorageSheet = false },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = MobilePalette.Surface
            ) {
                SheetHeader(title = Localization.t("Inbox and cache"), onClose = { showStorageSheet = false })
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 20.dp, end = 20.dp, bottom = 26.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    MCard(padding = 16.dp) {
                        Text(
                            Localization.format("Used {0}", mobileBytes(cacheUsedBytes)),
                            color = MobilePalette.Ink,
                            fontSize = 22.sp,
                            fontWeight = FontWeight.Bold
                        )
                        Spacer(modifier = Modifier.height(4.dp))
                        Text(
                            Localization.t("Cached received files and files this phone is currently offering to a computer."),
                            color = MobilePalette.Ink2,
                            fontSize = 13.sp
                        )
                    }
                    SheetInfoRow(Localization.t("Retention"), Localization.t("7 days"))
                    SheetInfoRow(
                        Localization.t("Cache limit"),
                        mobileBytes(FileTransferCache.DEFAULT_MAXIMUM_BYTES)
                    )
                    SheetInfoRow(
                        Localization.t("Inbox entries"),
                        Localization.format("{0} entries", records.size)
                    )
                    MButton(
                        text = Localization.t("Clean expired cache"),
                        onClick = {
                            scope.launch {
                                val before = cacheUsedBytes
                                withContext(Dispatchers.IO) {
                                    runCatching {
                                        cache.sweep()
                                        store.expire()
                                        store.load()
                                        outbox.sweep()
                                        outbox.load()
                                    }
                                }
                                refreshNow()
                                val freed = maxOf(0L, before - cacheUsedBytes)
                                message = if (freed > 0) {
                                    Localization.format("Cleaned expired files and freed {0}.", mobileBytes(freed))
                                } else {
                                    Localization.t("Nothing expired to clean.")
                                }
                            }
                        },
                        compact = false,
                        modifier = Modifier.fillMaxWidth()
                    )
                    if (message.isNotEmpty()) {
                        InfoBanner(text = message, onDismiss = { message = "" })
                    }
                }
            }
        }

        if (showAdvancedSheet) {
            ModalBottomSheet(
                onDismissRequest = { showAdvancedSheet = false },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = MobilePalette.Surface
            ) {
                SheetHeader(title = Localization.t("Advanced settings"), onClose = { showAdvancedSheet = false })
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(start = 20.dp, end = 20.dp, bottom = 26.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text(
                        Localization.t("These values come from the transfer rules and are read-only. The computer sending files decides whether a file arrives now or waits for you to tap Download."),
                        color = MobilePalette.Ink2,
                        fontSize = 13.sp
                    )
                    SheetInfoRow(
                        Localization.t("Direct receive range"),
                        Localization.format("Up to {0}", mobileBytes(FileTransferFilterRules.DEFAULT_AUTO_CACHE_MAX_BYTES))
                    )
                    SheetInfoRow(
                        Localization.t("Larger files"),
                        Localization.t("Wait in the inbox until you tap Download")
                    )
                    SheetInfoRow(Localization.t("Retention"), Localization.t("7 days"))
                    SheetInfoRow(
                        Localization.t("Cache limit"),
                        mobileBytes(FileTransferCache.DEFAULT_MAXIMUM_BYTES)
                    )
                    SheetInfoRow(
                        Localization.t("Blocked extensions"),
                        FileTransferFilterRules.DEFAULT_BLOCKED_EXTENSIONS.joinToString(", ")
                    )
                    SheetInfoRow(
                        Localization.t("Listening port"),
                        if (listening.active) listening.port.toString() else Localization.t("Not receiving")
                    )
                    SheetInfoRow(
                        Localization.t("Network discovery"),
                        if (transferEnabled) Localization.t("On while Paxclip is in front") else Localization.t("Off with cross-device transfer")
                    )
                    SheetInfoRow(
                        Localization.t("Visible to other devices as"),
                        settings.deviceName
                    )
                    SheetInfoRow(
                        Localization.t("Version"),
                        BuildConfig.VERSION_NAME
                    )
                }
            }
        }

        val selectedMore = moreRecord
        if (selectedMore != null) {
            val moreFiles = remember(selectedMore.cachedPaths) { selectedMore.cachedPaths.map { File(it) } }
            val moreMeta = remember(selectedMore.metaJson) { selectedMore.meta() }
            ModalBottomSheet(
                onDismissRequest = { moreRecord = null },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = MobilePalette.Surface
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 20.dp, end = 20.dp, bottom = 26.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            text = if (selectedMore.isText) Localization.t("Clipboard text") else {
                                moreMeta?.files?.joinToString(", ") { it.relativeName } ?: Localization.t("Unreadable clip")
                            },
                            color = MobilePalette.Ink,
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier.weight(1f),
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                        SheetCloseButton(onClick = { moreRecord = null })
                    }
                    Text(
                        text = if (selectedMore.isText) {
                            Localization.format("From {0}", selectedMore.sourceDeviceName)
                        } else {
                            Localization.format(
                                "{0} · from {1}",
                                mobileBytes(moreMeta?.totalBytes ?: 0L),
                                selectedMore.sourceDeviceName
                            )
                        },
                        color = MobilePalette.Ink2,
                        fontSize = 13.sp
                    )
                    if (!selectedMore.isText && moreFiles.isNotEmpty()) {
                        SheetActionRow(
                            title = Localization.t("Copy as file"),
                            subtitle = Localization.t("Android 10 and later only allows copying while Paxclip is in front."),
                            onClick = {
                                val copied = adapter.copyFiles(moreFiles)
                                moreRecord = null
                                message = if (copied) {
                                    Localization.t("Copied. Paste it in another app.")
                                } else {
                                    Localization.t("Android only allows copying while Paxclip is in front.")
                                }
                            }
                        )
                    }
                    if (!selectedMore.isText) {
                        SheetActionRow(
                            title = Localization.t("Save as"),
                            subtitle = Localization.t("Save a copy outside the Paxclip cache."),
                            onClick = {
                                moreRecord = null
                                saveRecordFile(selectedMore)
                            }
                        )
                    }
                    SheetActionRow(
                        title = Localization.t("Remove record"),
                        subtitle = Localization.t("Only clears the record on this phone; the sender is not affected."),
                        danger = true,
                        onClick = {
                            moreRecord = null
                            removeRecord(selectedMore)
                        }
                    )
                }
            }
        }
    }
}

@Composable
private fun MobileBottomBar(current: MobileTab, waitingCount: Int, onSelect: (MobileTab) -> Unit) {
    Column {
        Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(MobilePalette.Line))
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(MobilePalette.Surface)
                .padding(horizontal = 8.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.SpaceEvenly,
            verticalAlignment = Alignment.CenterVertically
        ) {
            MobileTab.entries.forEach { item ->
                val active = item == current
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(12.dp))
                        .clickable(role = Role.Tab) { onSelect(item) }
                        .padding(vertical = 6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Box(contentAlignment = Alignment.TopEnd) {
                        Text(
                            text = item.glyph,
                            color = if (active) MobilePalette.Accent else MobilePalette.Ink3,
                            fontSize = 19.sp,
                            fontWeight = if (active) FontWeight.Bold else FontWeight.Normal
                        )
                        if (item == MobileTab.Inbox && waitingCount > 0) {
                            Box(
                                modifier = Modifier
                                    .size(15.dp)
                                    .clip(CircleShape)
                                    .background(MobilePalette.Accent),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    text = waitingCount.coerceAtMost(9).toString(),
                                    color = Color.White,
                                    fontSize = 9.sp,
                                    fontWeight = FontWeight.Bold
                                )
                            }
                        }
                    }
                    Spacer(modifier = Modifier.height(2.dp))
                    Text(
                        text = Localization.t(item.labelKey),
                        color = if (active) MobilePalette.AccentStrong else MobilePalette.Ink3,
                        fontSize = 11.sp,
                        fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal
                    )
                }
            }
        }
    }
}

@Composable
private fun InboxPage(
    records: List<FileTransferInboxStore.Record>,
    peers: List<FileTransferDiscovery.Peer>,
    listening: FileTransferRuntime.ListeningState,
    transferEnabled: Boolean,
    message: String,
    onDismissMessage: () -> Unit,
    onEnableTransfer: () -> Unit,
    onOpenSettings: () -> Unit,
    onGoDevices: () -> Unit,
    onDownload: (FileTransferInboxStore.Record, FileTransferDiscovery.Peer?) -> Unit,
    onOpenMore: (FileTransferInboxStore.Record) -> Unit,
    onCopyText: (FileTransferInboxStore.Record) -> Unit,
    onShareText: (FileTransferInboxStore.Record) -> Unit,
    onShareFiles: (FileTransferInboxStore.Record) -> Unit,
    onOpenFile: (FileTransferInboxStore.Record) -> Unit,
    onSaveFile: (FileTransferInboxStore.Record) -> Unit,
    onRemoveRecord: (FileTransferInboxStore.Record) -> Unit
) {
    val online = peers.filter { it.usable }
    val subtitle = when {
        !transferEnabled -> Localization.t("Cross-device transfer is off")
        online.isEmpty() -> Localization.t("No online device found · make sure both are on the same Wi-Fi")
        else -> {
            val first = online.first()
            if (online.size > 1) {
                Localization.format("Connected · {0} and {1} more", first.name, online.size - 1)
            } else {
                Localization.format("Connected · {0}", first.name)
            }
        }
    }
    val subtitleDot = when {
        !transferEnabled -> MobilePalette.DotOff
        online.isEmpty() -> MobilePalette.Warn
        else -> MobilePalette.Accent
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 16.dp, bottom = 22.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        item {
            MobilePageHeader(title = Localization.t("Inbox"), subtitle = subtitle, dotColor = subtitleDot)
        }
        if (!transferEnabled) {
            item {
                InfoBanner(
                    text = Localization.t("Cross-device transfer is off. Turn it on to receive or send files."),
                    actionLabel = Localization.t("Turn on"),
                    onAction = onEnableTransfer
                )
            }
        } else if (!listening.active && listening.error.isNotEmpty()) {
            item {
                InfoBanner(text = listening.error, tone = BannerTone.Warn)
            }
        }
        if (message.isNotEmpty()) {
            item { InfoBanner(text = message, onDismiss = onDismissMessage) }
        }
        if (records.isEmpty()) {
            item {
                EmptyState(
                    glyph = "↓",
                    title = Localization.t("No files yet"),
                    body = Localization.t("Copy or send files on a paired computer and they will appear here."),
                    buttonLabel = Localization.t("Open Devices"),
                    onButton = onGoDevices
                )
            }
        } else {
            item {
                SectionTitle(
                    left = Localization.t("Received files"),
                    right = Localization.format("{0} items", records.size)
                )
            }
            items(records, key = { it.clipId }) { record ->
                val peerForRecord = peers.firstOrNull { it.usable && it.deviceId == record.sourceDeviceId }
                InboxFileCard(
                    record = record,
                    peer = peerForRecord,
                    onDownload = { onDownload(record, peerForRecord) },
                    onOpenMore = { onOpenMore(record) },
                    onCopyText = { onCopyText(record) },
                    onShareText = { onShareText(record) },
                    onShareFiles = { onShareFiles(record) },
                    onOpenFile = { onOpenFile(record) },
                    onSaveFile = { onSaveFile(record) },
                    onRemoveRecord = { onRemoveRecord(record) }
                )
            }
        }
    }
}

@Composable
private fun InboxFileCard(
    record: FileTransferInboxStore.Record,
    peer: FileTransferDiscovery.Peer?,
    onDownload: () -> Unit,
    onOpenMore: () -> Unit,
    onCopyText: () -> Unit,
    onShareText: () -> Unit,
    onShareFiles: () -> Unit,
    onOpenFile: () -> Unit,
    onSaveFile: () -> Unit,
    onRemoveRecord: () -> Unit
) {
    val meta = remember(record.metaJson) { record.meta() }
    val state = userFileState(record)
    val files = remember(record.cachedPaths) { record.cachedPaths.map { File(it) } }

    if (record.isText) {
        MCard {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    modifier = Modifier
                        .size(44.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(MobilePalette.AccentSoft),
                    contentAlignment = Alignment.Center
                ) {
                    Text("TXT", color = MobilePalette.AccentStrong, fontSize = 10.sp, fontWeight = FontWeight.Bold)
                }
                Spacer(modifier = Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = Localization.t("Clipboard text"),
                        color = MobilePalette.Ink,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        text = Localization.format(
                            "From {0} · {1}",
                            record.sourceDeviceName,
                            relativeTime(record.updatedUnixMs)
                        ),
                        color = MobilePalette.Ink2,
                        fontSize = 12.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Pill(Localization.t("Cached"), MobilePalette.AccentStrong, MobilePalette.AccentSoft)
            }
            Spacer(modifier = Modifier.height(10.dp))
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(MobilePalette.Surface2)
                    .padding(10.dp)
            ) {
                val preview = if (record.textContent.length > 180) record.textContent.take(180) + "…" else record.textContent
                Text(text = preview, color = MobilePalette.Ink, fontSize = 13.sp, maxLines = 4, overflow = TextOverflow.Ellipsis)
            }
            Spacer(modifier = Modifier.height(12.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                MButton(text = Localization.t("Copy text"), onClick = onCopyText)
                MButton(text = Localization.t("Share"), onClick = onShareText, kind = MButtonKind.Ghost)
                Spacer(modifier = Modifier.weight(1f))
                MButton(text = Localization.t("Remove"), onClick = onRemoveRecord, kind = MButtonKind.Ghost, danger = true)
            }
        }
        return
    }

    val names = meta?.files?.joinToString(", ") { it.relativeName } ?: Localization.t("Unreadable clip")
    val totalBytes = meta?.totalBytes ?: 0L
    val fileCount = meta?.files?.size ?: 0
    val firstName = meta?.files?.firstOrNull()?.relativeName ?: names

    MCard {
        Row(verticalAlignment = Alignment.Top) {
            FileExtBadge(extensionLabel(firstName))
            Spacer(modifier = Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = names,
                    color = MobilePalette.Ink,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                Spacer(modifier = Modifier.height(3.dp))
                Text(
                    text = Localization.format(
                        "From {0} · {1} · {2}",
                        record.sourceDeviceName.ifBlank { Localization.t("Unknown device") },
                        relativeTime(record.updatedUnixMs),
                        mobileBytes(totalBytes)
                    ),
                    color = MobilePalette.Ink2,
                    fontSize = 12.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Spacer(modifier = Modifier.width(8.dp))
            when (state) {
                UserFileState.Waiting -> Pill(Localization.t("Waiting for download"), MobilePalette.Warn, MobilePalette.WarnSoft)
                UserFileState.Downloading -> Pill(Localization.t("Downloading"), MobilePalette.AccentStrong, MobilePalette.AccentSoft)
                UserFileState.Cached -> Pill(Localization.t("Cached"), MobilePalette.AccentStrong, MobilePalette.AccentSoft)
                UserFileState.Expired -> Pill(Localization.t("Expired"), MobilePalette.Ink3, MobilePalette.Surface2)
            }
        }

        when (state) {
            UserFileState.Waiting -> {
                Spacer(modifier = Modifier.height(10.dp))
                if (record.state == FileTransferInboxStore.STATE_FAILED && record.errorMessage.isNotEmpty()) {
                    Text(record.errorMessage, color = MobilePalette.Danger, fontSize = 12.5.sp)
                } else {
                    Text(
                        text = if (totalBytes > FileTransferFilterRules.DEFAULT_AUTO_CACHE_MAX_BYTES) {
                            Localization.t("Larger than 20 MB. It downloads only when you ask, so it never uses data in the background.")
                        } else {
                            Localization.t("Tap Download to fetch it from the computer.")
                        },
                        color = MobilePalette.Ink2,
                        fontSize = 12.5.sp
                    )
                }
                Spacer(modifier = Modifier.height(12.dp))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val reachable = (peer?.port ?: record.sourcePort) > 0 &&
                        ((peer?.address?.isNotEmpty() == true) || record.sourceAddress.isNotEmpty())
                    MButton(
                        text = if (record.state == FileTransferInboxStore.STATE_FAILED) Localization.t("Retry") else Localization.t("Download"),
                        onClick = onDownload,
                        enabled = reachable || record.state != FileTransferInboxStore.STATE_FAILED
                    )
                    MButton(
                        text = Localization.t("Remove"),
                        onClick = onRemoveRecord,
                        kind = MButtonKind.Ghost,
                        danger = true
                    )
                    if (!reachable) {
                        Text(
                            Localization.t("Open the computer and make sure it is on this Wi-Fi."),
                            color = MobilePalette.Ink3,
                            fontSize = 11.5.sp,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }

            UserFileState.Downloading -> {
                Spacer(modifier = Modifier.height(12.dp))
                LinearProgressIndicator(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(6.dp)
                        .clip(RoundedCornerShape(3.dp)),
                    color = MobilePalette.Accent,
                    trackColor = MobilePalette.Line
                )
                Spacer(modifier = Modifier.height(6.dp))
                Text(
                    text = Localization.t("Downloading · direct over this Wi-Fi"),
                    color = MobilePalette.Ink2,
                    fontSize = 12.sp
                )
            }

            UserFileState.Cached -> {
                Spacer(modifier = Modifier.height(12.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    MButton(text = Localization.t("Share"), onClick = onShareFiles)
                    MButton(text = Localization.t("Open"), onClick = onOpenFile, kind = MButtonKind.Ghost)
                    MButton(text = Localization.t("Save as"), onClick = onSaveFile, kind = MButtonKind.Ghost)
                    Spacer(modifier = Modifier.weight(1f))
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(10.dp))
                            .clickable(role = Role.Button) { onOpenMore() }
                            .semantics { contentDescription = Localization.t("More") }
                            .padding(horizontal = 8.dp, vertical = 6.dp)
                    ) {
                        Text("···", color = MobilePalette.Ink2, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                    }
                }
                if (files.size > 1) {
                    Spacer(modifier = Modifier.height(4.dp))
                    Text(
                        Localization.format("Contains {0} files · open and save use the first file", fileCount),
                        color = MobilePalette.Ink3,
                        fontSize = 11.5.sp
                    )
                }
            }

            UserFileState.Expired -> {
                Spacer(modifier = Modifier.height(10.dp))
                Text(
                    text = if (record.state == FileTransferInboxStore.STATE_CLEANED) {
                        Localization.t("The cached files were deleted from this phone.")
                    } else {
                        Localization.t("Past the 7-day retention window, so the cached files were cleaned up.")
                    },
                    color = MobilePalette.Ink2,
                    fontSize = 12.5.sp
                )
                Spacer(modifier = Modifier.height(10.dp))
                MButton(
                    text = Localization.t("Remove record"),
                    onClick = onRemoveRecord,
                    kind = MButtonKind.Ghost,
                    danger = true
                )
            }
        }
    }
}

@Composable
private fun SendPage(
    transferEnabled: Boolean,
    message: String,
    onDismissMessage: () -> Unit,
    onEnableTransfer: () -> Unit,
    onlinePeers: List<FileTransferDiscovery.Peer>,
    target: FileTransferDiscovery.Peer?,
    preferredPeerId: String,
    sending: Boolean,
    pickedMeta: List<PickedFile>,
    offers: List<FileTransferOutboxStore.Record>,
    recentSent: List<SentItem>,
    onChooseTarget: () -> Unit,
    onPickFiles: () -> Unit,
    onRemovePicked: (Uri) -> Unit,
    onSend: (FileTransferDiscovery.Peer) -> Unit,
    onWithdraw: (FileTransferOutboxStore.Record) -> Unit,
    onGoDevices: () -> Unit
) {
    val totalBytes = pickedMeta.sumOf { it.size }
    val activeOffers = offers.filter { FileTransferOutboxStore.isActive(it.state) }
    val finishedOffers = offers.filterNot { FileTransferOutboxStore.isActive(it.state) }.take(5)

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 16.dp, bottom = 22.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        item {
            MobilePageHeader(
                title = Localization.t("Send"),
                subtitle = Localization.t("Send files from this phone straight to a paired computer")
            )
        }
        if (!transferEnabled) {
            item {
                InfoBanner(
                    text = Localization.t("Cross-device transfer is off. Turn it on before sending files."),
                    actionLabel = Localization.t("Turn on"),
                    onAction = onEnableTransfer
                )
            }
        }
        if (message.isNotEmpty()) {
            item { InfoBanner(text = message, onDismiss = onDismissMessage) }
        }
        if (target == null) {
            item {
                EmptyState(
                    glyph = "PC",
                    title = Localization.t("No paired computer is online"),
                    body = Localization.t("Keep the computer and this phone on the same Wi-Fi with Paxclip open. If you have not paired yet, start on the Devices tab."),
                    buttonLabel = Localization.t("Open Devices"),
                    onButton = onGoDevices
                )
            }
            return@LazyColumn
        }

        item {
            MCard(
                modifier = Modifier.clickable(enabled = onlinePeers.size > 1, onClick = onChooseTarget),
                padding = 13.dp
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        modifier = Modifier
                            .size(42.dp)
                            .clip(RoundedCornerShape(13.dp))
                            .background(MobilePalette.AccentSoft),
                        contentAlignment = Alignment.Center
                    ) {
                        Text("PC", color = MobilePalette.AccentStrong, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                    Spacer(modifier = Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            Localization.t("Send to"),
                            color = MobilePalette.Ink2,
                            fontSize = 11.5.sp
                        )
                        Text(
                            target.name,
                            color = MobilePalette.Ink,
                            fontSize = 15.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    if (target.deviceId == preferredPeerId) {
                        Pill(Localization.t("Preferred"), MobilePalette.AccentStrong, MobilePalette.AccentSoft)
                        Spacer(modifier = Modifier.width(6.dp))
                    }
                    Pill(Localization.t("Online"), MobilePalette.AccentStrong, MobilePalette.AccentSoft)
                    if (onlinePeers.size > 1) {
                        Spacer(modifier = Modifier.width(4.dp))
                        Text("⌄", color = MobilePalette.Ink3, fontSize = 14.sp)
                    }
                }
            }
        }

        item {
            SectionTitle(left = Localization.t("Choose files"), right = Localization.t("Multiple selection"))
        }
        item {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(MobilePalette.Surface)
                    .border(1.dp, MobilePalette.Line, RoundedCornerShape(16.dp))
                    .clickable(enabled = !sending, role = Role.Button) { onPickFiles() }
                    .padding(horizontal = 16.dp, vertical = 16.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    modifier = Modifier
                        .size(30.dp)
                        .clip(CircleShape)
                        .background(MobilePalette.AccentSoft),
                    contentAlignment = Alignment.Center
                ) {
                    Text("+", color = MobilePalette.AccentStrong, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                }
                Spacer(modifier = Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = if (pickedMeta.isEmpty()) Localization.t("Choose photos or files") else Localization.t("Add more files"),
                        color = MobilePalette.Ink,
                        fontSize = 14.5.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        text = Localization.t("Opens the system file picker"),
                        color = MobilePalette.Ink3,
                        fontSize = 11.5.sp
                    )
                }
            }
        }
        if (pickedMeta.isNotEmpty()) {
            item {
                MCard(padding = 6.dp) {
                    pickedMeta.forEachIndexed { index, item ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 8.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            FileExtBadge(extensionLabel(item.name), size = 36.dp)
                            Spacer(modifier = Modifier.width(10.dp))
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    item.name,
                                    color = MobilePalette.Ink,
                                    fontSize = 13.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    mobileBytes(item.size),
                                    color = MobilePalette.Ink2,
                                    fontSize = 11.5.sp
                                )
                            }
                            Box(
                                modifier = Modifier
                                    .size(30.dp)
                                    .clip(CircleShape)
                                    .clickable(enabled = !sending, role = Role.Button) { onRemovePicked(item.uri) }
                                    .semantics { contentDescription = Localization.t("Remove") },
                                contentAlignment = Alignment.Center
                            ) {
                                Text("×", color = MobilePalette.Ink3, fontSize = 18.sp)
                            }
                        }
                        if (index < pickedMeta.lastIndex) {
                            Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(MobilePalette.Line))
                        }
                    }
                }
            }
        }
        item {
            val hasLarge = totalBytes > FileTransferFilterRules.DEFAULT_AUTO_CACHE_MAX_BYTES
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                MButton(
                    text = when {
                        sending -> Localization.t("Sending…")
                        pickedMeta.isEmpty() -> Localization.t("Choose files first")
                        else -> Localization.format("Send {0} files · {1}", pickedMeta.size, mobileBytes(totalBytes))
                    },
                    onClick = { onSend(target) },
                    enabled = transferEnabled && pickedMeta.isNotEmpty() && !sending,
                    compact = false,
                    modifier = Modifier.fillMaxWidth()
                )
                if (hasLarge) {
                    Text(
                        Localization.t("Includes files larger than 20 MB: after you tap Send, the computer accepts the offer before the transfer starts."),
                        color = MobilePalette.Ink2,
                        fontSize = 12.sp
                    )
                }
            }
        }

        if (activeOffers.isNotEmpty()) {
            item {
                SectionTitle(left = Localization.t("Offering now"), right = Localization.t("Waiting for the computer"))
            }
            items(activeOffers, key = { "offer-${it.clipId}" }) { record ->
                val meta = remember(record.metaJson) { record.meta() }
                val names = meta?.files?.joinToString(", ") { it.relativeName } ?: Localization.t("Unreadable clip")
                MCard {
                    Row(verticalAlignment = Alignment.Top) {
                        FileExtBadge(extensionLabel(meta?.files?.firstOrNull()?.relativeName ?: names))
                        Spacer(modifier = Modifier.width(12.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                names,
                                color = MobilePalette.Ink,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                            Spacer(modifier = Modifier.height(3.dp))
                            Text(
                                mobileBytes(meta?.totalBytes ?: 0L),
                                color = MobilePalette.Ink2,
                                fontSize = 12.sp
                            )
                        }
                        Pill(
                            if (record.state == FileTransferOutboxStore.STATE_TRANSFERRING) {
                                Localization.t("Transferring")
                            } else {
                                Localization.t("Waiting for download")
                            },
                            if (record.state == FileTransferOutboxStore.STATE_TRANSFERRING) MobilePalette.AccentStrong else MobilePalette.Warn,
                            if (record.state == FileTransferOutboxStore.STATE_TRANSFERRING) MobilePalette.AccentSoft else MobilePalette.WarnSoft
                        )
                    }
                    Spacer(modifier = Modifier.height(10.dp))
                    if (record.state == FileTransferOutboxStore.STATE_TRANSFERRING) {
                        LinearProgressIndicator(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(6.dp)
                                .clip(RoundedCornerShape(3.dp)),
                            color = MobilePalette.Accent,
                            trackColor = MobilePalette.Line
                        )
                        Spacer(modifier = Modifier.height(6.dp))
                        Text(
                            Localization.t("The computer is downloading over this Wi-Fi."),
                            color = MobilePalette.Ink2,
                            fontSize = 12.sp
                        )
                    } else {
                        Text(
                            Localization.t("Large files do not use the network yet: the transfer starts after the computer accepts."),
                            color = MobilePalette.Ink2,
                            fontSize = 12.sp
                        )
                    }
                    Spacer(modifier = Modifier.height(10.dp))
                    MButton(
                        text = Localization.t("Stop offering"),
                        onClick = { onWithdraw(record) },
                        kind = MButtonKind.Ghost,
                        danger = true
                    )
                }
            }
        }

        if (offers.isNotEmpty()) {
            item {
                SectionTitle(left = Localization.t("Offer history"), right = Localization.format("{0} items", offers.size))
            }
            items(finishedOffers, key = { "offer-history-${it.clipId}" }) { record ->
                val meta = remember(record.metaJson) { record.meta() }
                val names = meta?.files?.joinToString(", ") { it.relativeName } ?: Localization.t("Unreadable clip")
                MCard(padding = 12.dp) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        FileExtBadge(extensionLabel(meta?.files?.firstOrNull()?.relativeName ?: names), size = 34.dp)
                        Spacer(modifier = Modifier.width(10.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                names,
                                color = MobilePalette.Ink,
                                fontSize = 13.5.sp,
                                fontWeight = FontWeight.Medium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                offerStateSummary(record),
                                color = MobilePalette.Ink2,
                                fontSize = 11.5.sp,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }

        if (recentSent.isNotEmpty()) {
            item {
                SectionTitle(left = Localization.t("Recently sent"), right = Localization.format("{0} items", recentSent.size))
            }
            items(recentSent, key = { "sent-${it.sentAtMs}-${it.title}" }) { item ->
                MCard(padding = 12.dp) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        FileExtBadge(extensionLabel(item.title), size = 34.dp)
                        Spacer(modifier = Modifier.width(10.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                item.title,
                                color = MobilePalette.Ink,
                                fontSize = 13.5.sp,
                                fontWeight = FontWeight.Medium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                Localization.format(
                                    "{0} · delivered to {1} · {2}",
                                    relativeTime(item.sentAtMs),
                                    item.targetName,
                                    mobileBytes(item.sizeBytes)
                                ),
                                color = MobilePalette.Ink2,
                                fontSize = 11.5.sp,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        Spacer(modifier = Modifier.width(8.dp))
                        Pill(Localization.t("Delivered"), MobilePalette.AccentStrong, MobilePalette.AccentSoft)
                    }
                }
            }
        }
    }
}

private fun offerStateSummary(record: FileTransferOutboxStore.Record): String = when (record.state) {
    FileTransferOutboxStore.STATE_SERVED -> Localization.format(
        "Downloaded by {0}",
        record.servedDeviceName.ifEmpty { Localization.t("the other device") }
    )
    FileTransferOutboxStore.STATE_FAILED -> record.errorMessage.ifEmpty { Localization.t("Failed") }
    FileTransferOutboxStore.STATE_EXPIRED -> Localization.t("Expired")
    FileTransferOutboxStore.STATE_CLEANED -> Localization.t("Cleaned")
    else -> record.state
}

@Composable
private fun DevicesPage(
    deviceName: String,
    listening: FileTransferRuntime.ListeningState,
    transferEnabled: Boolean,
    pairedDevices: List<FileTransferTrustStore.Device>,
    peers: List<FileTransferDiscovery.Peer>,
    preferredPeerId: String,
    message: String,
    onDismissMessage: () -> Unit,
    onSendFile: (String) -> Unit,
    onSetPreferred: (String) -> Unit,
    onUnpair: (FileTransferTrustStore.Device) -> Unit,
    onOpenPairing: () -> Unit
) {
    val onlineIds = peers.filter { it.usable }.map { it.deviceId }.toSet()
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 16.dp, bottom = 22.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        item {
            MobilePageHeader(
                title = Localization.t("Devices"),
                subtitle = Localization.t("Visible to each other on the same Wi-Fi; files travel only over the local network")
            )
        }
        if (message.isNotEmpty()) {
            item { InfoBanner(text = message, onDismiss = onDismissMessage) }
        }
        item {
            MCard(padding = 13.dp) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        modifier = Modifier
                            .size(42.dp)
                            .clip(RoundedCornerShape(13.dp))
                            .background(MobilePalette.AccentSoft),
                        contentAlignment = Alignment.Center
                    ) {
                        Text("ME", color = MobilePalette.AccentStrong, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                    Spacer(modifier = Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                deviceName,
                                color = MobilePalette.Ink,
                                fontSize = 15.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false)
                            )
                            Spacer(modifier = Modifier.width(6.dp))
                            Pill(Localization.t("This phone"), MobilePalette.Ink2, MobilePalette.Surface2)
                        }
                        Text(
                            if (transferEnabled) {
                                if (listening.active) {
                                    if (listening.address.isNotEmpty()) {
                                        Localization.format("Receiving on {0}:{1}", listening.address, listening.port)
                                    } else {
                                        Localization.format("Receiving on port {0}", listening.port)
                                    }
                                } else {
                                    Localization.t("Starting receiver…")
                                }
                            } else {
                                Localization.t("Cross-device transfer is off")
                            },
                            color = MobilePalette.Ink2,
                            fontSize = 12.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    Spacer(modifier = Modifier.width(8.dp))
                    Box(
                        modifier = Modifier
                            .size(9.dp)
                            .clip(CircleShape)
                            .background(if (transferEnabled && listening.active) MobilePalette.Accent else MobilePalette.DotOff)
                    )
                }
            }
        }
        item {
            SectionTitle(
                left = Localization.t("Paired computers"),
                right = Localization.format("{0} computers", pairedDevices.size)
            )
        }
        if (pairedDevices.isEmpty()) {
            item {
                MCard(padding = 16.dp) {
                    Text(
                        Localization.t("No paired computers yet. Tap Pair a computer to link this phone with a computer on the same Wi-Fi."),
                        color = MobilePalette.Ink2,
                        fontSize = 13.sp
                    )
                }
            }
        } else {
            items(pairedDevices, key = { it.deviceId }) { device ->
                val online = onlineIds.contains(device.deviceId)
                val preferred = device.deviceId == preferredPeerId
                MCard(padding = 14.dp) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(
                            modifier = Modifier
                                .size(42.dp)
                                .clip(RoundedCornerShape(13.dp))
                                .background(if (online) MobilePalette.AccentSoft else MobilePalette.Surface2),
                            contentAlignment = Alignment.Center
                        ) {
                            Text("PC", color = if (online) MobilePalette.AccentStrong else MobilePalette.Ink3, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                        }
                        Spacer(modifier = Modifier.width(12.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    device.name,
                                    color = MobilePalette.Ink,
                                    fontSize = 15.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false)
                                )
                                if (preferred) {
                                    Spacer(modifier = Modifier.width(6.dp))
                                    Pill(Localization.t("Preferred"), MobilePalette.AccentStrong, MobilePalette.AccentSoft)
                                }
                            }
                            Spacer(modifier = Modifier.height(3.dp))
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Box(
                                    modifier = Modifier
                                        .size(7.dp)
                                        .clip(CircleShape)
                                        .background(if (online) MobilePalette.Accent else MobilePalette.DotOff)
                                )
                                Spacer(modifier = Modifier.width(5.dp))
                                Text(
                                    if (online) Localization.t("Online") else Localization.t("Offline"),
                                    color = MobilePalette.Ink2,
                                    fontSize = 12.sp
                                )
                                if (device.address.isNotEmpty()) {
                                    Spacer(modifier = Modifier.width(8.dp))
                                    Text(
                                        "${device.address}:${device.port}",
                                        color = MobilePalette.Ink3,
                                        fontSize = 11.5.sp,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            }
                        }
                    }
                    Spacer(modifier = Modifier.height(12.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        if (online && transferEnabled) {
                            MButton(
                                text = Localization.t("Send file"),
                                onClick = { onSendFile(device.deviceId) },
                                kind = MButtonKind.Soft
                            )
                        }
                        if (online && !preferred && transferEnabled) {
                            MButton(
                                text = Localization.t("Set as preferred"),
                                onClick = { onSetPreferred(device.deviceId) },
                                kind = MButtonKind.Ghost
                            )
                        }
                        Spacer(modifier = Modifier.weight(1f))
                        MButton(
                            text = Localization.t("Unpair"),
                            onClick = { onUnpair(device) },
                            kind = MButtonKind.Ghost,
                            danger = true
                        )
                    }
                }
            }
        }
        item {
            MButton(
                text = Localization.t("Pair a computer"),
                onClick = onOpenPairing,
                kind = MButtonKind.Ghost,
                compact = false,
                modifier = Modifier.fillMaxWidth()
            )
        }
        item {
            MCard(padding = 14.dp) {
                Text(
                    Localization.t("Both devices need to be on the same Wi-Fi. Files travel directly between them, never through a cloud service or relay server."),
                    color = MobilePalette.Ink2,
                    fontSize = 12.5.sp
                )
            }
        }
    }
}

@Composable
private fun SettingsPage(
    transferEnabled: Boolean,
    backgroundReceive: Boolean,
    cacheUsedBytes: Long,
    listening: FileTransferRuntime.ListeningState,
    onTransferChanged: (Boolean) -> Unit,
    onBackgroundChanged: (Boolean) -> Unit,
    onOpenStorage: () -> Unit,
    onOpenAdvanced: () -> Unit,
    onOpenLegacy: () -> Unit
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 16.dp, bottom = 22.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        item {
            MobilePageHeader(
                title = Localization.t("Settings"),
                subtitle = Localization.t("Only the choices you use day to day; everything else lives under Advanced settings")
            )
        }
        item { GroupLabel(Localization.t("Receiving")) }
        item {
            MCard(padding = 4.dp) {
                SettingsSwitchRow(
                    title = Localization.t("Cross-device transfer"),
                    description = Localization.t("Master switch. When off, this phone sends and receives nothing and is not discoverable."),
                    checked = transferEnabled,
                    enabled = true,
                    onCheckedChange = onTransferChanged
                )
                RowDivider()
                SettingsSwitchRow(
                    title = Localization.t("Keep receiving in the background"),
                    description = Localization.t("Keep receiving after leaving Paxclip. A persistent notification is shown. Some phones' battery savers may stop it, so allow Paxclip to run in the background."),
                    checked = backgroundReceive && transferEnabled,
                    enabled = transferEnabled,
                    onCheckedChange = onBackgroundChanged
                )
                RowDivider()
                MCardInfoRow(
                    title = Localization.t("Receiver status"),
                    value = when {
                        !transferEnabled -> Localization.t("Off")
                        listening.active -> Localization.format("Active · port {0}", listening.port)
                        else -> Localization.t("Starting…")
                    }
                )
            }
        }
        item { GroupLabel(Localization.t("Storage")) }
        item {
            MCard(padding = 4.dp) {
                SettingsLinkRow(
                    title = Localization.t("Inbox and cache"),
                    description = Localization.t("Kept for up to 7 days, then cleaned up automatically"),
                    value = Localization.format("Used {0}", mobileBytes(cacheUsedBytes)),
                    onClick = onOpenStorage
                )
            }
        }
        item { GroupLabel(Localization.t("More")) }
        item {
            MCard(padding = 4.dp) {
                SettingsLinkRow(
                    title = Localization.t("Advanced settings"),
                    description = Localization.t("Receive range, retention, filters, discovery and port"),
                    onClick = onOpenAdvanced
                )
                RowDivider()
                SettingsLinkRow(
                    title = Localization.t("Clipboard history and more"),
                    description = Localization.t("The existing clipboard history, shared folder sync and full settings"),
                    onClick = onOpenLegacy
                )
            }
        }
        item {
            Text(
                text = Localization.format("Paxclip for Android · {0}", BuildConfig.VERSION_NAME),
                color = MobilePalette.Ink3,
                fontSize = 11.5.sp,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 8.dp),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center
            )
        }
    }
}

@Composable
private fun MobilePageHeader(title: String, subtitle: String, dotColor: Color? = null) {
    Column(modifier = Modifier.padding(bottom = 2.dp)) {
        Text(
            text = title,
            color = MobilePalette.Ink,
            fontSize = 25.sp,
            fontWeight = FontWeight.Bold
        )
        Spacer(modifier = Modifier.height(5.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (dotColor != null) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(dotColor)
                )
                Spacer(modifier = Modifier.width(6.dp))
            }
            Text(text = subtitle, color = MobilePalette.Ink2, fontSize = 13.sp)
        }
    }
}

private enum class BannerTone { Info, Warn }

@Composable
private fun InfoBanner(
    text: String,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
    onDismiss: (() -> Unit)? = null,
    tone: BannerTone = BannerTone.Info
) {
    val bg = if (tone == BannerTone.Warn) MobilePalette.WarnSoft else MobilePalette.AccentSoft
    val fg = if (tone == BannerTone.Warn) MobilePalette.Warn else MobilePalette.AccentStrong
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(bg)
            .padding(horizontal = 13.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = text,
            color = fg,
            fontSize = 12.5.sp,
            modifier = Modifier.weight(1f)
        )
        if (actionLabel != null && onAction != null) {
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = actionLabel,
                color = fg,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Button, onClick = onAction)
                    .padding(horizontal = 6.dp, vertical = 3.dp)
            )
        }
        if (onDismiss != null) {
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = Localization.t("Got it"),
                color = fg,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Button, onClick = onDismiss)
                    .padding(horizontal = 6.dp, vertical = 3.dp)
            )
        }
    }
}

@Composable
private fun EmptyState(glyph: String, title: String, body: String, buttonLabel: String, onButton: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 34.dp, bottom = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Box(
            modifier = Modifier
                .size(64.dp)
                .clip(CircleShape)
                .background(MobilePalette.AccentSoft),
            contentAlignment = Alignment.Center
        ) {
            Text(glyph, color = MobilePalette.AccentStrong, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        }
        Spacer(modifier = Modifier.height(14.dp))
        Text(title, color = MobilePalette.Ink, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        Spacer(modifier = Modifier.height(6.dp))
        Text(body, color = MobilePalette.Ink2, fontSize = 13.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        Spacer(modifier = Modifier.height(16.dp))
        MButton(text = buttonLabel, onClick = onButton, kind = MButtonKind.Soft)
    }
}

@Composable
private fun SectionTitle(left: String, right: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 6.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = left,
            color = MobilePalette.Ink,
            fontSize = 13.5.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.weight(1f)
        )
        Text(text = right, color = MobilePalette.Ink3, fontSize = 12.sp)
    }
}

@Composable
private fun GroupLabel(text: String) {
    Text(
        text = text,
        color = MobilePalette.Ink2,
        fontSize = 12.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = Modifier.padding(start = 4.dp, top = 8.dp, bottom = 0.dp)
    )
}

@Composable
private fun MCard(modifier: Modifier = Modifier, padding: Dp = 14.dp, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(MobilePalette.Surface)
            .border(1.dp, MobilePalette.Line, RoundedCornerShape(18.dp))
            .padding(padding),
        content = content
    )
}

@Composable
private fun FileExtBadge(label: String, size: Dp = 44.dp) {
    Box(
        modifier = Modifier
            .size(size)
            .clip(RoundedCornerShape(12.dp))
            .background(MobilePalette.AccentSoft),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = label,
            color = MobilePalette.AccentStrong,
            fontSize = if (size < 40.dp) 9.sp else 10.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1
        )
    }
}

@Composable
private fun Pill(text: String, fg: Color, bg: Color) {
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(50))
            .background(bg)
            .padding(horizontal = 8.dp, vertical = 4.dp)
    ) {
        Text(text = text, color = fg, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

@Composable
private fun MButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    kind: MButtonKind = MButtonKind.Primary,
    danger: Boolean = false,
    enabled: Boolean = true,
    compact: Boolean = true
) {
    val bg = when (kind) {
        MButtonKind.Primary -> MobilePalette.Accent
        MButtonKind.Soft -> MobilePalette.AccentSoft
        MButtonKind.Ghost -> Color.Transparent
    }
    val fg = when {
        !enabled -> MobilePalette.Ink3.copy(alpha = 0.55f)
        kind == MButtonKind.Primary -> Color.White
        danger -> MobilePalette.Danger
        kind == MButtonKind.Soft -> MobilePalette.AccentStrong
        else -> MobilePalette.Ink
    }
    val shape = RoundedCornerShape(12.dp)
    val base = modifier
        .alpha(if (enabled) 1f else 0.55f)
        .clip(shape)
        .background(bg)
        .let { if (kind == MButtonKind.Ghost || kind == MButtonKind.Soft) it.border(1.dp, if (kind == MButtonKind.Ghost) MobilePalette.Line else Color.Transparent, shape) else it }
        .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
    Box(
        modifier = if (compact) base.padding(horizontal = 13.dp, vertical = 8.dp) else base.padding(horizontal = 16.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = text,
            color = fg,
            fontSize = if (compact) 13.sp else 14.5.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun SettingsSwitchRow(
    title: String,
    description: String,
    checked: Boolean,
    enabled: Boolean,
    onCheckedChange: (Boolean) -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (enabled) 1f else 0.55f)
            .padding(horizontal = 12.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f).padding(end = 10.dp)) {
            Text(text = title, color = MobilePalette.Ink, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
            Spacer(modifier = Modifier.height(3.dp))
            Text(text = description, color = MobilePalette.Ink2, fontSize = 12.sp)
        }
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            enabled = enabled,
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = MobilePalette.Accent,
                uncheckedThumbColor = Color.White,
                uncheckedTrackColor = Color(0xFFD9DFDA),
                uncheckedBorderColor = Color(0xFFC9D1CA)
            )
        )
    }
}

@Composable
private fun SettingsLinkRow(
    title: String,
    description: String,
    value: String? = null,
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
            Text(text = title, color = MobilePalette.Ink, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
            Spacer(modifier = Modifier.height(3.dp))
            Text(text = description, color = MobilePalette.Ink2, fontSize = 12.sp)
        }
        if (value != null) {
            Text(text = value, color = MobilePalette.Ink2, fontSize = 12.sp, fontWeight = FontWeight.Medium)
            Spacer(modifier = Modifier.width(4.dp))
        }
        Text("›", color = MobilePalette.Ink3, fontSize = 20.sp)
    }
}

@Composable
private fun MCardInfoRow(title: String, value: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(title, color = MobilePalette.Ink2, fontSize = 13.sp, modifier = Modifier.weight(1f))
        Text(value, color = MobilePalette.Ink, fontSize = 13.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun RowDivider() {
    Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(MobilePalette.Line))
}

@Composable
private fun SheetHeader(title: String, onClose: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 20.dp, end = 16.dp, top = 6.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = title,
            color = MobilePalette.Ink,
            fontSize = 19.sp,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.weight(1f)
        )
        SheetCloseButton(onClick = onClose)
    }
}

@Composable
private fun SheetCloseButton(onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .size(32.dp)
            .clip(CircleShape)
            .background(MobilePalette.Surface2)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = Localization.t("Close") },
        contentAlignment = Alignment.Center
    ) {
        Text("×", color = MobilePalette.Ink2, fontSize = 18.sp)
    }
}

@Composable
private fun SheetInfoRow(title: String, value: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(MobilePalette.Surface2)
            .padding(horizontal = 13.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(title, color = MobilePalette.Ink2, fontSize = 13.sp, modifier = Modifier.weight(1f))
        Spacer(modifier = Modifier.width(10.dp))
        Text(
            text = value,
            color = MobilePalette.Ink,
            fontSize = 13.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun SheetActionRow(
    title: String,
    subtitle: String,
    danger: Boolean = false,
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(if (danger) MobilePalette.DangerSoft else MobilePalette.Surface2)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                color = if (danger) MobilePalette.Danger else MobilePalette.Ink,
                fontSize = 14.5.sp,
                fontWeight = FontWeight.SemiBold
            )
            Spacer(modifier = Modifier.height(2.dp))
            Text(
                text = subtitle,
                color = if (danger) MobilePalette.Danger.copy(alpha = 0.8f) else MobilePalette.Ink2,
                fontSize = 12.sp
            )
        }
    }
}