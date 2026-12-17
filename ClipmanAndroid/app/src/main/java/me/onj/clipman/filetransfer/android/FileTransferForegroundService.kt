package me.onj.clipman.filetransfer

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import me.onj.clipman.Localization
import java.io.File

/**
 * Runs active LAN file transfers and, when switched on by the user, hosts the TLS receiver and
 * mDNS advertisement while a foreground notification keeps the service alive.
 */
class FileTransferForegroundService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val receiverSync = Any()
    private var pullJob: Job? = null
    private var startReceivingJob: Job? = null
    private var listener: FileTransferListener? = null
    private var advertiser: FileTransferDiscovery? = null

    @Volatile
    private var receivingActive = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_PULL
        when (action) {
            ACTION_START_RECEIVING -> return handleStartReceiving()
            ACTION_STOP_RECEIVING -> return handleStopReceiving()
            ACTION_CANCEL -> {
                pullJob?.cancel()
                pullJob = null
                if (receivingActive) {
                    updateForegroundNotification(receivingText(), 0, showStopAction = true)
                } else {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
                return START_NOT_STICKY
            }
        }

        startInForeground(Localization.t("Downloading files…"), 0, showStopAction = receivingActive)
        val clipId = intent?.getStringExtra(EXTRA_CLIP_ID).orEmpty()
        val host = intent?.getStringExtra(EXTRA_HOST).orEmpty()
        val port = intent?.getIntExtra(EXTRA_PORT, 0) ?: 0
        val pin = intent?.getStringExtra(EXTRA_PIN).orEmpty()
        if (clipId.isEmpty() || host.isEmpty() || port <= 0) {
            if (receivingActive) {
                updateForegroundNotification(receivingText(), 0, showStopAction = true)
            } else {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
            return START_NOT_STICKY
        }

        pullJob?.cancel()
        lateinit var launched: Job
        launched = scope.launch {
            try {
                val identity = FileTransferIdentity.load(this@FileTransferForegroundService)
                val store = FileTransferInboxStore(File(filesDir, "file-transfer/inbox.json"))
                val cache = FileTransferCache(File(cacheDir, "file-clipboard-cache"))
                val record = store.find(clipId)
                val meta = record?.meta()
                if (meta == null) {
                    FileTransferNotifications.notifyText(
                        this@FileTransferForegroundService,
                        Localization.t("This clip is no longer in the list.")
                    )
                    return@launch
                }
                store.markState(clipId, FileTransferInboxStore.STATE_TRANSFERRING)
                FileTransferRuntime.notifyInboxChanged()
                val result = try {
                    val puller = FileTransferPuller(cache)
                    puller.pull(
                        socketFactory = FileTransferTls.clientFactory(this@FileTransferForegroundService, pin),
                        host = host,
                        port = port,
                        deviceId = identity.deviceId,
                        deviceName = localDeviceName(),
                        meta = meta
                    ) { received, total ->
                        val percent = if (total <= 0) 0 else ((received * 100) / total).toInt()
                        progress(percent)
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (ex: Exception) {
                    FileTransferPuller.Result(
                        succeeded = false,
                        reason = "pull_failed",
                        message = ex.message ?: Localization.t("The download could not start."),
                        cachedPaths = emptyList()
                    )
                }
                if (result.succeeded) {
                    store.markState(clipId, FileTransferInboxStore.STATE_CACHED, cachedPaths = result.cachedPaths)
                    FileTransferRuntime.notifyInboxChanged()
                    FileTransferNotifications.notifyCached(
                        this@FileTransferForegroundService,
                        clipId,
                        result.cachedPaths.size
                    )
                } else {
                    store.markState(clipId, FileTransferInboxStore.STATE_FAILED, result.message)
                    FileTransferRuntime.notifyInboxChanged()
                    FileTransferNotifications.notifyFailed(
                        this@FileTransferForegroundService,
                        clipId,
                        result.message
                    )
                }
            } finally {
                if (pullJob === launched) {
                    pullJob = null
                    if (receivingActive) {
                        updateForegroundNotification(receivingText(), 0, showStopAction = true)
                    } else {
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                }
            }
        }
        pullJob = launched
        return START_NOT_STICKY
    }

    private fun handleStartReceiving(): Int {
        val alreadyPort = synchronized(receiverSync) {
            if (receivingActive && listener?.isRunning == true) listener?.port ?: 0 else -1
        }
        if (alreadyPort >= 0) {
            startInForeground(receivingText(alreadyPort), 0, showStopAction = true)
            return START_NOT_STICKY
        }

        startInForeground(Localization.t("Starting file receiver…"), 0, showStopAction = true)
        if (startReceivingJob?.isActive == true) {
            return START_NOT_STICKY
        }

        startReceivingJob = scope.launch {
            var createdListener: FileTransferListener? = null
            var createdAdvertiser: FileTransferDiscovery? = null
            try {
                val context = this@FileTransferForegroundService
                val deviceName = localDeviceName()
                val identity = FileTransferIdentity.load(context)
                val trustStore = FileTransferTrustStore(File(filesDir, "file-transfer/paired-devices.json"))
                val inboxStore = FileTransferInboxStore(File(filesDir, "file-transfer/inbox.json"))
                val cache = FileTransferCache(File(cacheDir, "file-clipboard-cache"))
                val outboxStore = FileTransferOutbox.store(context)
                runCatching { outboxStore.sweep() }
                val localIdentity = FileTransferLocalIdentity(
                    deviceId = identity.deviceId,
                    deviceName = deviceName,
                    certificatePin = identity.certificatePin
                )
                val newListener = FileTransferListener(
                    serverSocketFactory = FileTransferTls.serverFactory(context),
                    identity = localIdentity,
                    trustStore = trustStore,
                    inboxStore = inboxStore,
                    cache = cache,
                    outboxStore = outboxStore,
                    approvePairing = { req ->
                        FileTransferNotifications.notifyPairingRequest(context, req.deviceName, req.fingerprint)
                        FileTransferRuntime.awaitPairingApproval(req)
                    },
                    onPaired = {
                        FileTransferRuntime.notifyTrustChanged()
                    },
                    onInboxChanged = {
                        FileTransferRuntime.notifyInboxChanged()
                    },
                    onCached = { clipId, count ->
                        FileTransferRuntime.notifyInboxChanged()
                        FileTransferNotifications.notifyCached(context, clipId, count)
                    },
                    onError = { msg, err ->
                        android.util.Log.w("PaxclipFileTransfer", msg, err)
                    },
                    onTextReceived = { _, sourceName, text ->
                        runCatching { FileClipboardAdapter(this@FileTransferForegroundService).copyText(text) }
                        FileTransferRuntime.notifyInboxChanged()
                        FileTransferNotifications.notifyTextReceived(
                            this@FileTransferForegroundService,
                            sourceName,
                            text
                        )
                    },
                    onClipServed = { served ->
                        if (served.clipId.isNotEmpty()) {
                            when {
                                served.succeeded -> outboxStore.markState(
                                    served.clipId,
                                    FileTransferOutboxStore.STATE_SERVED,
                                    servedDeviceName = served.peerName
                                )

                                served.cancelled -> outboxStore.markState(
                                    served.clipId,
                                    FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                                    served.message
                                )

                                served.reason == "peer_closed" -> outboxStore.markState(
                                    served.clipId,
                                    FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                                    served.message
                                )

                                served.state == FileTransferPullServer.STATE_EXPIRED -> outboxStore.markState(
                                    served.clipId,
                                    FileTransferOutboxStore.STATE_EXPIRED,
                                    served.message
                                )

                                else -> outboxStore.markState(
                                    served.clipId,
                                    FileTransferOutboxStore.STATE_FAILED,
                                    served.message
                                )
                            }
                            FileTransferRuntime.notifyInboxChanged()
                        }
                    }
                )
                createdListener = newListener
                newListener.start()

                if (!isActive) {
                    runCatching { newListener.close() }
                    return@launch
                }

                val newAdvertiser = FileTransferDiscovery(context, trustStore).apply {
                    setOwnDeviceId(identity.deviceId)
                    registerService(newListener.port, identity.deviceId, deviceName, identity.certificatePin)
                }
                createdAdvertiser = newAdvertiser

                synchronized(receiverSync) {
                    if (!isActive) {
                        runCatching { newAdvertiser.unregisterService() }
                        runCatching { newAdvertiser.close() }
                        runCatching { newListener.close() }
                        return@launch
                    }
                    listener = newListener
                    advertiser = newAdvertiser
                    receivingActive = true
                }
                val localAddress = FileTransferDiscovery.localIpv4Address()
                FileTransferRuntime.updateListening(
                    FileTransferRuntime.ListeningState(
                        active = true,
                        port = newListener.port,
                        deviceName = deviceName,
                        address = localAddress
                    )
                )
                updateForegroundNotification(receivingText(newListener.port, localAddress), 0, showStopAction = true)
            } catch (cancelled: CancellationException) {
                runCatching { createdAdvertiser?.unregisterService() }
                runCatching { createdAdvertiser?.close() }
                runCatching { createdListener?.close() }
                throw cancelled
            } catch (ex: Exception) {
                runCatching { createdAdvertiser?.unregisterService() }
                runCatching { createdAdvertiser?.close() }
                runCatching { createdListener?.close() }
                synchronized(receiverSync) {
                    receivingActive = false
                    listener = null
                    advertiser = null
                }
                FileTransferRuntime.updateListening(
                    FileTransferRuntime.ListeningState(
                        active = false,
                        error = ex.message ?: Localization.t("Could not start receiver")
                    )
                )
                if (pullJob?.isActive != true) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun handleStopReceiving(): Int {
        startReceivingJob?.cancel()
        startReceivingJob = null
        stopReceivingInternal()
        if (pullJob?.isActive != true) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        } else {
            updateForegroundNotification(Localization.t("Downloading files…"), 0, showStopAction = false)
        }
        return START_NOT_STICKY
    }

    private fun stopReceivingInternal() {
        val oldListener: FileTransferListener?
        val oldAdvertiser: FileTransferDiscovery?
        synchronized(receiverSync) {
            receivingActive = false
            oldListener = listener
            oldAdvertiser = advertiser
            listener = null
            advertiser = null
        }
        runCatching { oldAdvertiser?.unregisterService() }
        runCatching { oldAdvertiser?.close() }
        runCatching { oldListener?.close() }
        FileTransferRuntime.updateListening(FileTransferRuntime.ListeningState(active = false))
    }

    private fun receivingText(
        port: Int = synchronized(receiverSync) { listener?.port ?: 0 },
        address: String = FileTransferRuntime.listeningState.value.address.ifEmpty {
            FileTransferDiscovery.localIpv4Address()
        }
    ): String {
        return if (address.isNotEmpty() && port > 0) {
            Localization.format("Receiving on {0}:{1}", address, port)
        } else {
            Localization.format("Receiving on port {0}", port)
        }
    }

    override fun onDestroy() {
        startReceivingJob?.cancel()
        pullJob?.cancel()
        stopReceivingInternal()
        scope.cancel()
        super.onDestroy()
    }

    private fun startInForeground(text: String, percent: Int = 0, showStopAction: Boolean = false) {
        ensureChannel()
        val notification = buildNotification(text, percent, showStopAction)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun updateForegroundNotification(text: String, percent: Int = 0, showStopAction: Boolean = false) {
        ensureChannel()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(NOTIFICATION_ID, buildNotification(text, percent, showStopAction))
    }

    private fun progress(percent: Int) {
        updateForegroundNotification(Localization.format("Downloading files… {0}%", percent), percent, showStopAction = receivingActive)
    }

    private fun buildNotification(text: String, percent: Int, showStopAction: Boolean): Notification {
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Paxclip")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentIntent(FileTransferNotifications.inboxPendingIntent(this))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
        if (percent in 1..99) builder.setProgress(100, percent, false)
        if (showStopAction) {
            val stopIntent = Intent(this, FileTransferForegroundService::class.java).apply {
                action = ACTION_STOP_RECEIVING
            }
            val stopPending = PendingIntent.getService(
                this,
                REQUEST_CODE_STOP,
                stopIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(Notification.Action.Builder(null, Localization.t("Stop"), stopPending).build())
        }
        return builder.build()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, Localization.t("File transfers"), NotificationManager.IMPORTANCE_LOW).apply {
                description = Localization.t("Active file transfers and receiver status.")
                setShowBadge(false)
            }
        )
    }

    private fun localDeviceName(): String =
        Build.MODEL?.takeIf { it.isNotBlank() } ?: Localization.t("Android device")

    companion object {
        const val ACTION_PULL = "me.onj.clipman.filetransfer.PULL"
        const val ACTION_CANCEL = "me.onj.clipman.filetransfer.CANCEL"
        const val ACTION_START_RECEIVING = "me.onj.clipman.filetransfer.START_RECEIVING"
        const val ACTION_STOP_RECEIVING = "me.onj.clipman.filetransfer.STOP_RECEIVING"
        const val EXTRA_CLIP_ID = "clip_id"
        const val EXTRA_HOST = "host"
        const val EXTRA_PORT = "port"
        const val EXTRA_PIN = "pin"
        const val CHANNEL_ID = "paxclip-file-transfer"
        const val NOTIFICATION_ID = 4201
        private const val REQUEST_CODE_STOP = 42010

        fun start(context: Context, clipId: String, host: String, port: Int, pin: String) {
            val intent = Intent(context, FileTransferForegroundService::class.java).apply {
                action = ACTION_PULL
                putExtra(EXTRA_CLIP_ID, clipId)
                putExtra(EXTRA_HOST, host)
                putExtra(EXTRA_PORT, port)
                putExtra(EXTRA_PIN, pin)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun startReceiving(context: Context) {
            val intent = Intent(context, FileTransferForegroundService::class.java).apply {
                action = ACTION_START_RECEIVING
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stopReceiving(context: Context) {
            val intent = Intent(context, FileTransferForegroundService::class.java).apply {
                action = ACTION_STOP_RECEIVING
            }
            runCatching { context.startService(intent) }
        }
    }
}

/** One place for the notification wording, so the inbox and the service never disagree. */
object FileTransferNotifications {
    const val RESULT_CHANNEL_ID = "paxclip-file-results"
    private const val PAIRING_CHANNEL_ID = "paxclip-pairing-requests"
    private const val PAIRING_NOTIFICATION_ID = 4202

    fun inboxPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, FileTransferInboxActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            context,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun notifyCached(context: Context, clipId: String, count: Int) {
        post(context, Localization.t("Files ready"), Localization.format("{0} file(s) are cached and ready to copy, share or open.", count))
    }

    fun notifyFailed(context: Context, clipId: String, message: String) {
        post(context, Localization.t("Download stopped"), message)
    }

    fun notifyText(context: Context, text: String) {
        post(context, "Paxclip", text)
    }

    fun notifyTextReceived(context: Context, sourceDeviceName: String, text: String) {
        val preview = text.trim().replace('\n', ' ').take(120)
        post(context, Localization.format("Text from {0}", sourceDeviceName), preview)
    }

    fun notifyPairingRequest(context: Context, deviceName: String, fingerprint: String) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && manager.getNotificationChannel(PAIRING_CHANNEL_ID) == null) {
            manager.createNotificationChannel(
                NotificationChannel(PAIRING_CHANNEL_ID, Localization.t("Pairing requests"), NotificationManager.IMPORTANCE_HIGH).apply {
                    description = Localization.t("Prompts when another Paxclip device asks to pair.")
                    setShowBadge(true)
                }
            )
        }
        @Suppress("DEPRECATION")
        val notification = Notification.Builder(context, PAIRING_CHANNEL_ID)
            .setContentTitle(Localization.t("Pairing request"))
            .setContentText("$deviceName ($fingerprint)")
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setPriority(Notification.PRIORITY_HIGH)
            .setContentIntent(inboxPendingIntent(context))
            .setAutoCancel(true)
            .build()
        manager.notify(PAIRING_NOTIFICATION_ID, notification)
    }

    private fun post(context: Context, title: String, text: String) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && manager.getNotificationChannel(RESULT_CHANNEL_ID) == null) {
            manager.createNotificationChannel(
                NotificationChannel(RESULT_CHANNEL_ID, Localization.t("File results"), NotificationManager.IMPORTANCE_DEFAULT).apply {
                    description = Localization.t("A cached file, or a download that stopped.")
                    setShowBadge(true)
                }
            )
        }
        val notification = Notification.Builder(context, RESULT_CHANNEL_ID)
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentIntent(inboxPendingIntent(context))
            .setAutoCancel(true)
            .build()
        manager.notify(title.hashCode(), notification)
    }
}