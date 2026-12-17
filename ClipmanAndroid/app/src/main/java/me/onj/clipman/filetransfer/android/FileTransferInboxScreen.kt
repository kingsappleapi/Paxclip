package me.onj.clipman.filetransfer

import android.app.Activity
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import me.onj.clipman.Localization

/**
 * The cross-device file list on Android: what other devices announced, what is cached, and which
 * devices are on this Wi-Fi right now.
 *
 * It reads its own small activity so the existing history screen stays untouched; Settings has one
 * button that opens it. Every row shows the state the contract defines in words as well as colour and
 * only offers the actions that state allows.
 */
class FileTransferInboxActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val store = FileTransferInboxStore(File(filesDir, "file-transfer/inbox.json"))
        val cache = FileTransferCache(File(cacheDir, "file-clipboard-cache"))
        val trust = FileTransferTrustStore(File(filesDir, "file-transfer/paired-devices.json"))
        val adapter = FileClipboardAdapter(this)
        val discovery = FileTransferDiscovery(this, trust)

        setContent {
            MaterialTheme {
                LaunchedEffect(Unit) {
                    withContext(Dispatchers.IO) {
                        runCatching {
                            val identity = FileTransferIdentity.load(this@FileTransferInboxActivity)
                            discovery.setOwnDeviceId(identity.deviceId)
                        }
                        val expired = store.expire()
                        cache.sweep()
                        runCatching { FileTransferOutbox.sweep(this@FileTransferInboxActivity) }
                        if (expired > 0) {
                            FileTransferRuntime.notifyInboxChanged()
                        }
                    }
                }

                val onDownload: (FileTransferInboxStore.Record, FileTransferDiscovery.Peer?) -> Unit = { record, peer ->
                    if (peer != null) {
                        // A discovered device is graded in, so a changed DHCP address can be retried.
                        record.sourceAddress = peer.address
                        record.sourcePort = peer.port
                        record.sourcePin = peer.certificatePin
                        store.upsert(record)
                    }
                    if (record.sourceAddress.isNotEmpty() && record.sourcePort > 0) {
                        FileTransferForegroundService.start(
                            this,
                            record.clipId,
                            record.sourceAddress,
                            record.sourcePort,
                            record.sourcePin
                        )
                    }
                }
                FileTransferInboxScreen(store, cache, adapter, discovery, onDownload, trust)
            }
        }
    }
}

/** The seven states, in the order the contract lists them. */
enum class FileTransferInboxState(val wire: String, private val labelKey: String) {
    WAITING_TRANSFER(FileTransferInboxStore.STATE_WAITING_TRANSFER, "Waiting to transfer"),
    TRANSFERRING(FileTransferInboxStore.STATE_TRANSFERRING, "Transferring"),
    WAITING_DOWNLOAD(FileTransferInboxStore.STATE_WAITING_DOWNLOAD, "Waiting for download"),
    CACHED(FileTransferInboxStore.STATE_CACHED, "Cached"),
    FAILED(FileTransferInboxStore.STATE_FAILED, "Failed"),
    EXPIRED(FileTransferInboxStore.STATE_EXPIRED, "Expired"),
    CLEANED(FileTransferInboxStore.STATE_CLEANED, "Cleaned");

    val label: String
        get() = Localization.t(labelKey)

    companion object {
        fun of(wire: String): FileTransferInboxState = values().firstOrNull { it.wire == wire } ?: WAITING_DOWNLOAD
    }
}

/** Which actions a state allows; a disabled button is never offered. */
object FileTransferInboxActions {
    fun canDownload(state: FileTransferInboxState): Boolean =
        state == FileTransferInboxState.WAITING_DOWNLOAD || state == FileTransferInboxState.FAILED

    fun canUseFiles(state: FileTransferInboxState): Boolean = state == FileTransferInboxState.CACHED

    fun canRemove(state: FileTransferInboxState): Boolean = state != FileTransferInboxState.TRANSFERRING
}

@Composable
fun FileTransferInboxScreen(
    store: FileTransferInboxStore,
    cache: FileTransferCache,
    adapter: FileClipboardAdapter,
    discovery: FileTransferDiscovery,
    onDownload: (FileTransferInboxStore.Record, FileTransferDiscovery.Peer?) -> Unit,
    trust: FileTransferTrustStore? = null
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var records by remember { mutableStateOf(store.all()) }
    var peers by remember { mutableStateOf(emptyList<FileTransferDiscovery.Peer>()) }
    var message by remember { mutableStateOf("") }
    var pairingDeviceId by remember { mutableStateOf<String?>(null) }
    var sendingDeviceId by remember { mutableStateOf<String?>(null) }
    var pendingSaveFile by remember { mutableStateOf<File?>(null) }
    var pendingSendPeer by remember { mutableStateOf<FileTransferDiscovery.Peer?>(null) }
    val outbox = remember(context) { FileTransferOutbox.store(context) }
    var offers by remember { mutableStateOf(emptyList<FileTransferOutboxStore.Record>()) }
    val currentStore = rememberUpdatedState(store)
    val activeTrustStore = trust ?: remember(context) {
        FileTransferTrustStore(File(context.filesDir, "file-transfer/paired-devices.json"))
    }

    val listening by FileTransferRuntime.listeningState.collectAsState()
    val pendingPairPrompt by FileTransferRuntime.pendingPairPrompt.collectAsState()
    val inboxRevision by FileTransferRuntime.inboxRevision.collectAsState()
    val trustRevision by FileTransferRuntime.trustRevision.collectAsState()

    val openFilePicker = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        val targetPeer = pendingSendPeer
        pendingSendPeer = null
        if (!uris.isNullOrEmpty() && targetPeer != null && sendingDeviceId == null) {
            sendingDeviceId = targetPeer.deviceId
            message = Localization.format("Sending {0} file(s) to {1}…", uris.size, targetPeer.name)
            scope.launch {
                val outcome = try {
                    withContext(Dispatchers.IO) {
                        runCatching {
                            FileTransferSender.sendSelection(
                                context = context,
                                peer = targetPeer,
                                listenPort = listening.port,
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
                } finally {
                    sendingDeviceId = null
                }
                records = currentStore.value.all()
                offers = outbox.all()
                message = when {
                    !outcome.succeeded -> outcome.message.ifEmpty { Localization.t("Could not send file.") }
                    outcome.announced -> outcome.message
                    else -> Localization.format("Sent {0} file(s) to {1}.", outcome.fileCount, targetPeer.name)
                }
            }
        }
    }

    val saveLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        val targetFile = pendingSaveFile
        pendingSaveFile = null
        val uri = result.data?.data
        if (result.resultCode == Activity.RESULT_OK && targetFile != null && uri != null) {
            scope.launch {
                val saved = withContext(Dispatchers.IO) {
                    runCatching {
                        context.contentResolver.openOutputStream(uri)?.use { output ->
                            targetFile.inputStream().use { input ->
                                input.copyTo(output)
                            }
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

    // Discovery only runs while this screen is visible: it costs Wi-Fi wakeups and needs no background.
    DisposableEffect(Unit) {
        discovery.start { found -> peers = found }
        onDispose { discovery.stop() }
    }

    LaunchedEffect(inboxRevision) {
        records = withContext(Dispatchers.IO) {
            currentStore.value.load()
            currentStore.value.all()
        }
        offers = withContext(Dispatchers.IO) { outbox.all() }
    }

    LaunchedEffect(trustRevision) {
        if (trust != null) {
            withContext(Dispatchers.IO) {
                trust.load()
            }
        }
        discovery.refreshTrust()
    }

    fun refresh() {
        records = currentStore.value.all()
        offers = outbox.all()
    }

    val prompt = pendingPairPrompt
    if (prompt != null) {
        var remainingSeconds by remember(prompt) {
            mutableStateOf(
                maxOf(0L, (prompt.request.expiresAtMs - System.currentTimeMillis() + 999L) / 1000L)
            )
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
                Button(onClick = { prompt.approve() }) {
                    Text(Localization.t("Approve"))
                }
            },
            dismissButton = {
                TextButton(onClick = { prompt.decline() }) {
                    Text(Localization.t("Decline"))
                }
            }
        )
    }

    Scaffold { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .padding(16.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = Localization.t("Cross-device files"),
                    style = MaterialTheme.typography.headlineSmall,
                    modifier = Modifier.semantics { heading() }
                )
                if (context is Activity) {
                    TextButton(onClick = { context.finish() }) {
                        Text(Localization.t("Back"))
                    }
                }
            }
            Text(
                text = Localization.t("Files another Paxclip device announced. Nothing is pasted until you ask for it."),
                style = MaterialTheme.typography.bodySmall
            )
            ReceiverStatusCard(
                listening = listening,
                onToggle = { enabled ->
                    if (enabled) {
                        FileTransferForegroundService.startReceiving(context)
                    } else {
                        FileTransferForegroundService.stopReceiving(context)
                    }
                }
            )
            if (message.isNotEmpty()) {
                Text(
                    text = message,
                    style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier
                        .padding(vertical = 8.dp)
                        .semantics { liveRegion = LiveRegionMode.Polite }
                        .testTag("file-transfer-message")
                )
            }
            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                item {
                    PeersSection(
                        peers = peers,
                        lastError = discovery.lastError,
                        pairingDeviceId = pairingDeviceId,
                        sendingDeviceId = sendingDeviceId,
                        onPair = { peer ->
                            if (pairingDeviceId != null) return@PeersSection
                            pairingDeviceId = peer.deviceId
                            scope.launch {
                                val outcome = withContext(Dispatchers.IO) {
                                    runCatching {
                                        val identity = FileTransferIdentity.load(context)
                                        val deviceName = Build.MODEL?.takeIf { it.isNotBlank() } ?: Localization.t("Android device")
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
                                            listenPort = listening.port,
                                            trustStore = activeTrustStore,
                                            onStatus = { status ->
                                                scope.launch(Dispatchers.Main) {
                                                    if (pairingDeviceId == peer.deviceId) {
                                                        message = status
                                                    }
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
                                pairingDeviceId = null
                                if (outcome.succeeded) {
                                    FileTransferRuntime.notifyTrustChanged()
                                    message = if (outcome.alreadyPaired) {
                                        Localization.format("{0} is already paired.", peer.name)
                                    } else {
                                        Localization.format("Paired with {0}.", peer.name)
                                    }
                                } else {
                                    message = outcome.message.ifEmpty { Localization.t("Pairing failed.") }
                                }
                            }
                        },
                        onSendClipboard = { peer ->
                            val text = adapter.readClipboardText()
                            if (text.isNullOrEmpty()) {
                                message = Localization.t("Clipboard has no text to send.")
                            } else if (sendingDeviceId == null) {
                                sendingDeviceId = peer.deviceId
                                message = Localization.format("Sending clipboard text to {0}…", peer.name)
                                scope.launch {
                                    val outcome = try {
                                        withContext(Dispatchers.IO) {
                                            runCatching {
                                                val identity = FileTransferIdentity.load(context)
                                                val deviceName = Build.MODEL?.takeIf { it.isNotBlank() } ?: Localization.t("Android device")
                                                FileTransferPushSender.sendText(
                                                    socketFactory = FileTransferTls.clientFactory(context, peer.certificatePin),
                                                    host = peer.address,
                                                    port = peer.port,
                                                    expectedDeviceId = peer.deviceId,
                                                    identity = FileTransferLocalIdentity(
                                                        identity.deviceId,
                                                        deviceName,
                                                        identity.certificatePin
                                                    ),
                                                    listenPort = listening.port,
                                                    text = text
                                                )
                                            }.getOrElse { error ->
                                                FileTransferPushSender.Result(
                                                    succeeded = false,
                                                    reason = "send_failed",
                                                    message = error.message ?: Localization.t("Could not send clipboard text.")
                                                )
                                            }
                                        }
                                    } finally {
                                        sendingDeviceId = null
                                    }
                                    message = if (outcome.succeeded) {
                                        Localization.format("Sent clipboard text to {0}.", peer.name)
                                    } else {
                                        outcome.message.ifEmpty { Localization.t("Could not send clipboard text.") }
                                    }
                                }
                            }
                        },
                        onSendFile = { peer ->
                            if (sendingDeviceId == null) {
                                pendingSendPeer = peer
                                runCatching {
                                    openFilePicker.launch(arrayOf("*/*"))
                                }.onFailure {
                                    pendingSendPeer = null
                                    message = Localization.t("No document picker is available on this device.")
                                }
                            }
                        },
                        onRescan = {
                            discovery.stop()
                            discovery.start { found -> peers = found }
                        }
                    )
                }
                if (offers.isNotEmpty()) {
                    item {
                        OffersSection(
                            offers = offers,
                            onWithdraw = { record ->
                                scope.launch {
                                    withContext(Dispatchers.IO) {
                                        FileTransferSender.withdraw(context, record.clipId)
                                    }
                                    refresh()
                                    message = Localization.t("Paxclip no longer offers those files.")
                                }
                            }
                        )
                    }
                }
                if (records.isEmpty()) {
                    item {
                        Text(
                            text = Localization.t("No received files yet. Turn on receiving and copy files on a paired computer."),
                            style = MaterialTheme.typography.bodyMedium,
                            modifier = Modifier.padding(top = 8.dp)
                        )
                    }
                } else {
                    items(records, key = { it.clipId }) { record ->
                        InboxRow(
                            record = record,
                            store = store,
                            cache = cache,
                            adapter = adapter,
                            peers = peers,
                            setMessage = { message = it },
                            onDownload = { peer -> onDownload(record, peer) },
                            onSave = { file, mime ->
                                pendingSaveFile = file
                                runCatching {
                                    saveLauncher.launch(adapter.saveIntent(file, mime))
                                }.onFailure {
                                    pendingSaveFile = null
                                    message = Localization.t("No document picker is available on this device.")
                                }
                            },
                            onChanged = { refresh() }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ReceiverStatusCard(
    listening: FileTransferRuntime.ListeningState,
    onToggle: (Boolean) -> Unit
) {
    Card(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 12.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(
                modifier = Modifier
                    .weight(1f)
                    .padding(end = 12.dp)
            ) {
                Text(
                    text = if (listening.active) {
                        if (listening.address.isNotEmpty()) {
                            Localization.format("Receiving on {0}:{1}", listening.address, listening.port)
                        } else {
                            Localization.format("Receiving on port {0}", listening.port)
                        }
                    } else {
                        Localization.t("Not receiving")
                    },
                    style = MaterialTheme.typography.titleSmall
                )
                if (listening.active && listening.deviceName.isNotEmpty()) {
                    Text(
                        text = Localization.format("Visible as {0}", listening.deviceName),
                        style = MaterialTheme.typography.bodySmall
                    )
                }
                if (listening.error.isNotEmpty()) {
                    Text(
                        text = listening.error,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error
                    )
                }
            }
            Switch(
                checked = listening.active,
                onCheckedChange = onToggle,
                modifier = Modifier.semantics {
                    contentDescription = Localization.t("Receive files on this Wi-Fi")
                }
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PeersSection(
    peers: List<FileTransferDiscovery.Peer>,
    lastError: String,
    pairingDeviceId: String?,
    sendingDeviceId: String?,
    onPair: (FileTransferDiscovery.Peer) -> Unit,
    onSendClipboard: (FileTransferDiscovery.Peer) -> Unit,
    onSendFile: (FileTransferDiscovery.Peer) -> Unit,
    onRescan: () -> Unit
) {
    Text(
        text = Localization.t("Devices on this Wi-Fi"),
        style = MaterialTheme.typography.titleMedium,
        modifier = Modifier.padding(top = 12.dp).semantics { heading() }
    )
    if (peers.isEmpty()) {
        Text(
            text = if (lastError.isEmpty()) {
                Localization.t("Looking for other Paxclip devices…")
            } else {
                lastError
            },
            style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
        )
    }
    for (peer in peers) {
        val status = if (peer.isPaired) Localization.t("Paired") else peer.reason
        val canPair = !peer.isPaired &&
            peer.supportsMetadataFirst &&
            peer.address.isNotEmpty() &&
            peer.port > 0 &&
            peer.certificatePin.length == 64
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .padding(end = if (canPair) 12.dp else 0.dp)
                            .semantics {
                                stateDescription = if (peer.usable) Localization.t("Paired and available") else status
                            }
                    ) {
                        Text(
                            text = peer.name,
                            style = MaterialTheme.typography.titleSmall
                        )
                        Text(
                            text = "${peer.address}:${peer.port}",
                            style = MaterialTheme.typography.bodySmall
                        )
                        if (status.isNotEmpty()) {
                            Text(
                                text = status,
                                style = MaterialTheme.typography.bodySmall
                            )
                        }
                    }
                    if (canPair) {
                        val isThisPairing = pairingDeviceId == peer.deviceId
                        Button(
                            onClick = { onPair(peer) },
                            enabled = pairingDeviceId == null && sendingDeviceId == null
                        ) {
                            Text(if (isThisPairing) Localization.t("Pairing…") else Localization.t("Pair"))
                        }
                    }
                }
                if (peer.usable) {
                    val controlsEnabled = pairingDeviceId == null && sendingDeviceId == null
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Button(
                            onClick = { onSendClipboard(peer) },
                            enabled = controlsEnabled
                        ) {
                            Text(Localization.t("Send clipboard"))
                        }
                        Button(
                            onClick = { onSendFile(peer) },
                            enabled = controlsEnabled
                        ) {
                            Text(Localization.t("Send file"))
                        }
                    }
                }
            }
        }
    }
    TextButton(onClick = onRescan) {
        Text(Localization.t("Search again"))
    }
}

/**
 * What this phone offered to the other devices. A file is only readable here for as long as the
 * offer stands, so the list also carries the state of every offer and a way to withdraw it.
 */
@Composable
private fun OffersSection(
    offers: List<FileTransferOutboxStore.Record>,
    onWithdraw: (FileTransferOutboxStore.Record) -> Unit
) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = Localization.t("Offered by this phone"),
                style = MaterialTheme.typography.titleSmall,
                modifier = Modifier.semantics { heading() }
            )
            Text(
                text = Localization.t("A paired computer can download these files until the offer expires. Nothing leaves the phone until it asks."),
                style = MaterialTheme.typography.bodySmall
            )
            offers.forEach { record ->
                val meta = remember(record.clipId, record.metaJson) { record.meta() }
                val stateLabel = offerStateLabel(record)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics { stateDescription = stateLabel },
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(
                        text = meta?.files?.joinToString(", ") { it.relativeName }
                            ?: Localization.t("Unreadable clip"),
                        style = MaterialTheme.typography.bodyMedium
                    )
                    Text(
                        text = Localization.format(
                            "{0} file(s) · {1}",
                            meta?.files?.size ?: 0,
                            humanBytes(meta?.totalBytes ?: 0L)
                        ),
                        style = MaterialTheme.typography.bodySmall
                    )
                    Text(text = stateLabel, style = MaterialTheme.typography.labelLarge)
                    if (FileTransferOutboxStore.isActive(record.state)) {
                        TextButton(onClick = { onWithdraw(record) }) {
                            Text(Localization.t("Stop offering"))
                        }
                    }
                }
            }
        }
    }
}

private fun offerStateLabel(record: FileTransferOutboxStore.Record): String = when (record.state) {
    FileTransferOutboxStore.STATE_WAITING_DOWNLOAD -> Localization.t("Waiting for the other device to download")
    FileTransferOutboxStore.STATE_TRANSFERRING -> Localization.t("Downloading")
    FileTransferOutboxStore.STATE_SERVED -> Localization.format(
        "Downloaded by {0}",
        record.servedDeviceName.ifEmpty { Localization.t("the other device") }
    )

    FileTransferOutboxStore.STATE_FAILED -> record.errorMessage.ifEmpty { Localization.t("Failed") }
    FileTransferOutboxStore.STATE_EXPIRED -> Localization.t("Expired")
    FileTransferOutboxStore.STATE_CLEANED -> Localization.t("Cleaned")
    else -> record.state
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun InboxRow(
    record: FileTransferInboxStore.Record,
    store: FileTransferInboxStore,
    cache: FileTransferCache,
    adapter: FileClipboardAdapter,
    peers: List<FileTransferDiscovery.Peer>,
    setMessage: (String) -> Unit,
    onDownload: (FileTransferDiscovery.Peer?) -> Unit,
    onSave: (File, String) -> Unit,
    onChanged: () -> Unit
) {
    val meta = remember(record.metaJson) { record.meta() }
    val state = FileTransferInboxState.of(record.state)
    val files = remember(record.cachedPaths) { record.cachedPaths.map { File(it) } }
    val peerForRecord = peers.firstOrNull { it.usable && it.deviceId == record.sourceDeviceId }

    Card(modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            if (record.isText) {
                val preview = remember(record.textContent) {
                    if (record.textContent.length > 300) {
                        record.textContent.take(300) + "…"
                    } else {
                        record.textContent
                    }
                }
                Text(
                    text = Localization.t("Clipboard text"),
                    style = MaterialTheme.typography.titleSmall
                )
                Text(
                    text = Localization.format("{0} chars · from {1}", record.textContent.length, record.sourceDeviceName),
                    style = MaterialTheme.typography.bodySmall
                )
                Text(
                    text = state.label,
                    style = MaterialTheme.typography.labelLarge,
                    modifier = Modifier.semantics { stateDescription = state.label }
                )
                Surface(
                    tonalElevation = 2.dp,
                    shape = MaterialTheme.shapes.small,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = preview,
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.padding(8.dp)
                    )
                }
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Button(onClick = {
                        val copied = adapter.copyText(record.textContent)
                        setMessage(
                            if (copied) {
                                Localization.t("Copied text. Paste it anywhere.")
                            } else {
                                Localization.t("Android only allows copying while Paxclip is in front.")
                            }
                        )
                    }) {
                        Text(Localization.t("Copy text"))
                    }
                    Button(onClick = {
                        val shared = adapter.shareText(record.textContent)
                        if (!shared) setMessage(Localization.t("No app accepted a share for this text."))
                    }) {
                        Text(Localization.t("Share"))
                    }
                    Button(onClick = {
                        store.remove(record.clipId)
                        onChanged()
                    }) {
                        Text(Localization.t("Remove"))
                    }
                }
            } else {
                Text(
                    text = meta?.files?.joinToString(", ") { it.relativeName } ?: Localization.t("Unreadable clip"),
                    style = MaterialTheme.typography.titleSmall
                )
                Text(
                    text = Localization.format("{0} file(s) · {1} · from {2}", meta?.files?.size ?: 0, humanBytes(meta?.totalBytes ?: 0), record.sourceDeviceName),
                    style = MaterialTheme.typography.bodySmall
                )
                Text(
                    text = state.label,
                    style = MaterialTheme.typography.labelLarge,
                    modifier = Modifier.semantics { stateDescription = state.label }
                )
                if (record.errorMessage.isNotEmpty()) {
                    Text(text = record.errorMessage, style = MaterialTheme.typography.bodySmall)
                }
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    if (FileTransferInboxActions.canDownload(state)) {
                        Button(
                            onClick = {
                                val address = peerForRecord?.address?.ifEmpty { record.sourceAddress } ?: record.sourceAddress
                                val port = peerForRecord?.port?.takeIf { it > 0 } ?: record.sourcePort
                                if (address.isEmpty() || port <= 0) {
                                    setMessage(Localization.t("The sending device is not currently reachable on this Wi-Fi."))
                                } else {
                                    onDownload(peerForRecord)
                                }
                            },
                            modifier = Modifier.semantics {
                                contentDescription = Localization.format("Download {0} file(s)", meta?.files?.size ?: 0)
                            }
                        ) {
                            Text(if (state == FileTransferInboxState.FAILED) Localization.t("Retry") else Localization.t("Download"))
                        }
                    }
                    if (FileTransferInboxActions.canUseFiles(state) && files.isNotEmpty()) {
                        Button(onClick = {
                            val copied = adapter.copyFiles(files)
                            setMessage(
                                if (copied) {
                                    Localization.t("Copied. Paste it in another app.")
                                } else {
                                    Localization.t("Android only allows copying while Paxclip is in front.")
                                }
                            )
                        }) {
                            Text(Localization.t("Copy as file"))
                        }
                        Button(onClick = {
                            val shared = adapter.shareFiles(files)
                            if (!shared) setMessage(Localization.t("No app accepted a share for this file."))
                        }) {
                            Text(Localization.t("Share"))
                        }
                        Button(onClick = {
                            val target = files.first()
                            val mime = FileTransferMime.typeOf(FileTransferFilter.extensionOf(target.name))
                            val opened = adapter.openFile(target, mime)
                            if (!opened) setMessage(Localization.t("No app can open this file type."))
                        }) {
                            Text(Localization.t("Open"))
                        }
                        Button(onClick = {
                            val target = files.first()
                            val mime = FileTransferMime.typeOf(FileTransferFilter.extensionOf(target.name))
                            onSave(target, mime)
                        }) {
                            Text(Localization.t("Save"))
                        }
                    }
                    if (FileTransferInboxActions.canUseFiles(state)) {
                        Button(onClick = {
                            // The files go, the entry stays as CLEANED: the list must never claim a file
                            // that is no longer on disk.
                            cache.removeClip(record.clipId)
                            store.markState(record.clipId, FileTransferInboxStore.STATE_CLEANED)
                            onChanged()
                            setMessage(Localization.t("The cached files were deleted. The entry shows they are gone."))
                        }) {
                            Text(Localization.t("Delete files"))
                        }
                    }
                    if (FileTransferInboxActions.canRemove(state)) {
                        Button(onClick = {
                            cache.removeClip(record.clipId)
                            store.remove(record.clipId)
                            onChanged()
                        }) {
                            Text(Localization.t("Remove entry"))
                        }
                    }
                }
            }
        }
    }
}

private fun humanBytes(bytes: Long): String = when {
    bytes >= 1024L * 1024L -> String.format("%.1f MB", bytes / (1024.0 * 1024.0))
    bytes >= 1024L -> String.format("%.1f KB", bytes / 1024.0)
    else -> "$bytes B"
}