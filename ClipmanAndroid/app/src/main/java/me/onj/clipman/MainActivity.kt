package me.onj.clipman

import android.Manifest
import android.content.Context
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.View
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.text.DateFormat
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import me.onj.clipman.filetransfer.FileTransferInboxActivity

class MainActivity : FragmentActivity() {
    private companion object {
        const val ACTION_QUICK_CLIP = "app.clipvault.action.QUICK_CLIP"
    }

    private var isUnlocked by mutableStateOf(false)
    private var appIsForeground by mutableStateOf(false)
    private var unlockMessage by mutableStateOf(Localization.t("Paxclip is locked."))
    private var unlockPromptShowing = false
    private var trustedExternalActivityPending = false
    private var externalConnectionImport by mutableStateOf<ExternalServerConnectionImport?>(null)
    private var nextExternalConnectionImportId = 0L
    private var externalImageImports by mutableStateOf<List<ExternalSharedImageImport>>(emptyList())
    private var nextExternalImageImportId = 0L
    private var externalTextImports by mutableStateOf<List<ExternalSharedTextImport>>(emptyList())
    private var nextExternalTextImportId = 0L
    private var externalQuickClipRequestId by mutableStateOf(0L)
    private var quickClipDraft: ClipEntry? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Android 15 forces edge-to-edge for targetSdk 35; opt in on older versions too so insets
        // behave the same everywhere. Light bars because the app theme is always light.
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
        )
        super.onCreate(savedInstanceState)
        val settings = AndroidSettings(this)
        quickClipDraft = QuickClipDraftCodec.decode(settings.quickClipDraftPayload)
        handleIncomingIntent(intent)
        setContent {
            MaterialTheme {
                Surface(modifier = Modifier.fillMaxSize()) {
                    // Without this, the settings header drew under the status bar, where TalkBack
                    // touch exploration reaches System UI instead of the Save button.
                    Box(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
                        if (isUnlocked) {
                            ClipmanApp(
                                appIsForeground = appIsForeground,
                                externalConnectionImport = externalConnectionImport,
                                onExternalConnectionImportConsumed = { id ->
                                    if (externalConnectionImport?.id == id) externalConnectionImport = null
                                },
                                externalImageImport = externalImageImports.firstOrNull(),
                                onExternalImageImportConsumed = { id ->
                                    externalImageImports = externalImageImports.filterNot { it.id == id }
                                },
                                externalTextImport = externalTextImports.firstOrNull(),
                                onExternalTextImportConsumed = { id ->
                                    externalTextImports = externalTextImports.filterNot { it.id == id }
                                },
                                externalQuickClipRequestId = externalQuickClipRequestId,
                                onExternalQuickClipConsumed = { id ->
                                    if (externalQuickClipRequestId == id) externalQuickClipRequestId = 0
                                },
                                quickClipDraft = quickClipDraft,
                                onQuickClipDraftChanged = { quickClipDraft = it },
                                onQuickClipDraftDiscarded = {
                                    quickClipDraft = null
                                    AndroidSettings(this@MainActivity).quickClipDraftPayload = ""
                                }
                            )
                        } else {
                            LockedScreen(
                                message = unlockMessage
                            )
                        }
                    }
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        appIsForeground = true
        if (trustedExternalActivityPending) {
            trustedExternalActivityPending = false
            unlockPromptShowing = false
            isUnlocked = true
            unlockMessage = Localization.t("Paxclip is unlocked.")
            return
        }
        if (AndroidSettings(this).requireAuthentication) {
            requestUnlock()
        } else {
            unlockPromptShowing = false
            isUnlocked = true
            unlockMessage = Localization.t("Paxclip is unlocked.")
        }
    }

    override fun onStop() {
        appIsForeground = false
        quickClipDraft?.let { draft ->
            AndroidSettings(this).quickClipDraftPayload = QuickClipDraftCodec.encode(draft)
        }
        super.onStop()
        if (!trustedExternalActivityPending && !isChangingConfigurations && AndroidSettings(this).requireAuthentication) {
            isUnlocked = false
            unlockMessage = Localization.t("Paxclip is locked.")
        }
    }

    fun beginTrustedExternalActivity() {
        trustedExternalActivityPending = true
    }

    fun cancelTrustedExternalActivity() {
        trustedExternalActivityPending = false
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        when {
            intent.action == ACTION_QUICK_CLIP -> enqueueQuickClip()
            intent.action == Intent.ACTION_SEND && intent.type?.startsWith("text/", ignoreCase = true) == true ->
                enqueueSharedText(intent)
            intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE ->
                enqueueSharedImage(intent)
            else -> handleConfigurationIntent(intent)
        }
    }

    private fun enqueueQuickClip() {
        externalQuickClipRequestId += 1
        if (AndroidSettings(this).requireAuthentication) {
            unlockMessage = Localization.t("Unlock Paxclip to create a Quick Clip.")
        }
    }

    private fun enqueueSharedText(intent: Intent) {
        val requestId = ++nextExternalTextImportId
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty()
        val html = intent.getStringExtra(Intent.EXTRA_HTML_TEXT).orEmpty()
        val rejection = AndroidTextSharePolicy.rejectionMessage(intent.action, intent.type, text)
        externalTextImports = externalTextImports + if (rejection == null) {
            ExternalSharedTextImport(requestId, text = text, html = html)
        } else {
            ExternalSharedTextImport(requestId, errorMessage = rejection)
        }
        if (AndroidSettings(this).requireAuthentication) {
            unlockMessage = Localization.t("Unlock Paxclip to add the shared text.")
        }
    }

    private fun enqueueSharedImage(intent: Intent) {
        val requestId = ++nextExternalImageImportId
        val sharedStreams = runCatching { sharedImageStreams(intent) }.getOrElse {
            externalImageImports = externalImageImports + ExternalSharedImageImport(
                requestId,
                errorMessage = Localization.t("The shared photo details could not be read safely.")
            )
            return
        }
        val rejection = AndroidImageSharePolicy.rejectionMessage(intent.action, intent.type, sharedStreams.itemCount)
        if (rejection != null) {
            externalImageImports = externalImageImports + ExternalSharedImageImport(requestId, errorMessage = rejection)
            return
        }
        val uri = sharedStreams.uris.singleOrNull()
        if (uri == null) {
            externalImageImports = externalImageImports + ExternalSharedImageImport(
                requestId,
                errorMessage = Localization.t("The shared photo does not contain readable image data.")
            )
            return
        }
        externalImageImports = externalImageImports + ExternalSharedImageImport(requestId, isReading = true)
        if (AndroidSettings(this).requireAuthentication) {
            unlockMessage = Localization.t("Unlock Paxclip to add the shared photo.")
        }
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { AndroidImageClipboard.readSharedImage(this@MainActivity, uri) }
            }
            val completed = result.fold(
                onSuccess = { ExternalSharedImageImport(requestId, image = it) },
                onFailure = {
                    ExternalSharedImageImport(
                        requestId,
                        errorMessage = it.message ?: Localization.t("The shared photo could not be added.")
                    )
                }
            )
            externalImageImports = externalImageImports.map { if (it.id == requestId) completed else it }
        }
    }

    @Suppress("DEPRECATION")
    private fun sharedImageStreams(intent: Intent): SharedImageStreams {
        val candidates = mutableListOf<Uri>()
        var extraItemCount = 0
        when (val stream = intent.extras?.get(Intent.EXTRA_STREAM)) {
            is Uri -> {
                candidates += stream
                extraItemCount = 1
            }
            is List<*> -> {
                candidates += stream.filterIsInstance<Uri>()
                extraItemCount = stream.size
            }
        }
        val clipItemCount = intent.clipData?.itemCount ?: 0
        intent.clipData?.let { clip ->
            repeat(clip.itemCount) { index -> clip.getItemAt(index).uri?.let(candidates::add) }
        }
        intent.data?.let(candidates::add)
        val distinctUris = candidates.distinctBy(Uri::toString)
        return SharedImageStreams(
            uris = distinctUris,
            itemCount = maxOf(extraItemCount, clipItemCount, if (intent.data != null) 1 else 0, distinctUris.size)
        )
    }

    private data class SharedImageStreams(val uris: List<Uri>, val itemCount: Int)

    private fun handleConfigurationIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.action == Intent.ACTION_VIEW && intent.data != null) {
            importServerConnection(intent.data!!)
            return
        }
        val serverUrl = intent.getStringExtra("serverUrl") ?: intent.getStringExtra("clipmanServerUrl")
        val serverToken = intent.getStringExtra("serverToken") ?: intent.getStringExtra("clipmanServerToken")
        if (serverUrl.isNullOrBlank() && serverToken.isNullOrBlank()) return
        val settings = AndroidSettings(this)
        if (!serverUrl.isNullOrBlank()) settings.serverUrl = serverUrl
        if (!serverToken.isNullOrBlank()) settings.serverToken = serverToken
    }

    private fun importServerConnection(uri: Uri) {
        val requestId = ++nextExternalConnectionImportId
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readLimitedText(65_536) }
                        ?: error(Localization.t("The selected file could not be read."))
                }.mapCatching(ServerConnectionConfig::parse)
            }
            externalConnectionImport = result.fold(
                onSuccess = { ExternalServerConnectionImport(requestId, details = it) },
                onFailure = {
                    ExternalServerConnectionImport(
                        requestId,
                        errorMessage = it.message ?: it::class.java.simpleName
                    )
                }
            )
        }
    }

    private fun requestUnlock() {
        if (isUnlocked || unlockPromptShowing) return
        if (!AndroidSettings(this).requireAuthentication) {
            isUnlocked = true
            unlockMessage = Localization.t("Paxclip is unlocked.")
            return
        }
        val authenticators = BiometricManager.Authenticators.BIOMETRIC_STRONG or
            BiometricManager.Authenticators.DEVICE_CREDENTIAL
        val manager = BiometricManager.from(this)
        when (manager.canAuthenticate(authenticators)) {
            BiometricManager.BIOMETRIC_SUCCESS -> showUnlockPrompt(authenticators)
            BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> {
                unlockMessage = Localization.t("Paxclip is locked. Set up fingerprint, face unlock, PIN, pattern, or password on this phone to unlock Paxclip.")
            }
            BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE,
            BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE -> {
                unlockMessage = Localization.t("Paxclip cannot use biometric or device unlock on this phone.")
            }
            else -> {
                unlockMessage = Localization.t("Paxclip cannot unlock right now. Try again.")
            }
        }
    }

    private fun showUnlockPrompt(authenticators: Int) {
        unlockPromptShowing = true
        val prompt = BiometricPrompt(
            this,
            ContextCompat.getMainExecutor(this),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    unlockPromptShowing = false
                    isUnlocked = true
                    unlockMessage = Localization.t("Paxclip is unlocked.")
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    unlockPromptShowing = false
                    unlockMessage = Localization.format("Paxclip is locked. {0}", errString)
                }

                override fun onAuthenticationFailed() {
                    unlockMessage = Localization.t("Unlock failed. Try again.")
                }
            }
        )
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(Localization.t("Unlock Paxclip"))
            .setSubtitle(Localization.t("Unlock clipboard history"))
            .setAllowedAuthenticators(authenticators)
            .build()
        prompt.authenticate(info)
    }
}

@Composable
private fun LockedScreen(
    message: String
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(
            text = Localization.t("Paxclip Locked"),
            style = MaterialTheme.typography.headlineMedium,
            modifier = Modifier.semantics { heading() }
        )
        Text(message)
    }
}

private enum class HistorySection(private val labelKey: String) {
    Text("Text"),
    RichText("Rich Text"),
    Links("Links");

    val label: String
        get() = Localization.t(labelKey)
}

private enum class HistoryFilterKind { Group, Device }

private data class MobileSettingsSnapshot(
    val storageMode: MobileStorageMode,
    val serverUrl: String,
    val token: String,
    val serverCaCertPem: String,
    val serverCaHost: String,
    val password: String,
    val deviceName: String,
    val copyRemoteToClipboard: Boolean,
    val addClipboardOnLaunch: Boolean,
    val copyLinkNamesByDefault: Boolean,
    val historySort: HistorySort,
    val richTextEnabled: Boolean,
    val richTextImagesEnabled: Boolean,
    val confirmDeletions: Boolean,
    val requireAuthentication: Boolean,
    val checkForUpdatesAutomatically: Boolean,
    val playSounds: Boolean,
    val useHaptics: Boolean,
    val cloudBackupEnabled: Boolean,
    val cloudBackupTreeUri: String,
    val cloudBackupLocationName: String,
    val sharedFolderTreeUri: String,
    val sharedFolderLocationName: String
)

private data class ExternalServerConnectionImport(
    val id: Long,
    val details: ServerConnectionDetails? = null,
    val errorMessage: String = ""
)

private class LocalHistoryWriteException(
    cause: Throwable,
    val reloadedDatabase: ClipDatabase?
) : Exception(cause.message, cause)

internal fun recoverHistoryAfterLocalWriteFailure(
    previousDatabase: ClipDatabase,
    reloadedDatabase: ClipDatabase?
): ClipDatabase = reloadedDatabase ?: previousDatabase

internal fun localHistoryWriteFailureStatus(actionText: String, error: Throwable): String =
    Localization.format(
        "{0} could not be saved. History was restored: {1}",
        actionText,
        error.message ?: error::class.java.simpleName
    )

internal fun remoteHistoryWriteFailureStatus(
    actionText: String,
    error: Throwable,
    storageName: String = "server"
): String =
    Localization.format(
        "{0} saved locally; {1} sync is pending: {2}",
        actionText,
        storageName,
        error.message ?: error::class.java.simpleName
    )

private fun MobileStorageMode.isSynchronized(): Boolean = this != MobileStorageMode.Local

private fun MobileStorageMode.storageDisplayName(): String = when (this) {
    MobileStorageMode.Local -> Localization.t("local history")
    MobileStorageMode.Server -> Localization.t("Paxclip Server")
    MobileStorageMode.SharedFolder -> Localization.t("the shared folder")
}

private fun MobileStorageMode.syncStatusName(): String = when (this) {
    MobileStorageMode.Local -> Localization.t("Local")
    MobileStorageMode.Server -> Localization.t("Server")
    MobileStorageMode.SharedFolder -> Localization.t("Shared-folder")
}

private fun createHistoryStorageClient(
    context: Context,
    mode: MobileStorageMode,
    serverUrl: String,
    token: String,
    password: String,
    serverCaCertPem: String,
    serverCaHost: String,
    sharedFolderTreeUri: String
): HistoryStorageClient = when (mode) {
    MobileStorageMode.Server -> ServerStorageClient(
        serverUrl,
        token,
        password,
        serverCaCertPem,
        serverCaHost
    )
    MobileStorageMode.SharedFolder -> SharedFolderStorageClient(
        context,
        sharedFolderTreeUri,
        password
    )
    MobileStorageMode.Local -> error(Localization.t("Local history does not use a synchronized storage client."))
}

@Composable
@OptIn(ExperimentalFoundationApi::class)
private fun ClipmanApp(
    appIsForeground: Boolean,
    externalConnectionImport: ExternalServerConnectionImport?,
    onExternalConnectionImportConsumed: (Long) -> Unit,
    externalImageImport: ExternalSharedImageImport?,
    onExternalImageImportConsumed: (Long) -> Unit,
    externalTextImport: ExternalSharedTextImport?,
    onExternalTextImportConsumed: (Long) -> Unit,
    externalQuickClipRequestId: Long,
    onExternalQuickClipConsumed: (Long) -> Unit,
    quickClipDraft: ClipEntry?,
    onQuickClipDraftChanged: (ClipEntry) -> Unit,
    onQuickClipDraftDiscarded: () -> Unit
) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val activity = context as? MainActivity
    val view = androidx.compose.ui.platform.LocalView.current
    val settings = remember { AndroidSettings(context) }
    val historyRepository = remember { MobileHistoryRepository(context) }
    val storageMutex = remember { Mutex() }
    val scope = rememberCoroutineScope()
    val textListState = rememberLazyListState()
    val richTextListState = rememberLazyListState()
    val linksListState = rememberLazyListState()
    var serverUrl by remember { mutableStateOf(settings.serverUrl) }
    var storageMode by remember { mutableStateOf(settings.storageMode) }
    var token by remember { mutableStateOf(settings.serverToken) }
    var serverCaCertPem by remember { mutableStateOf(settings.serverCaCertPem) }
    var serverCaHost by remember { mutableStateOf(settings.serverCaHost) }
    var password by remember { mutableStateOf(settings.historyPassword) }
    var deviceName by remember { mutableStateOf(settings.deviceName) }
    var showPassword by remember { mutableStateOf(false) }
    var showConnectionSettings by remember {
        mutableStateOf(
            when (storageMode) {
                MobileStorageMode.Local -> false
                MobileStorageMode.Server -> serverUrl.isBlank() || token.isBlank()
                MobileStorageMode.SharedFolder ->
                    settings.sharedFolderTreeUri.isBlank() && settings.cloudBackupTreeUri.isBlank()
            }
        )
    }
    var copyRemoteToClipboard by remember { mutableStateOf(settings.copyRemoteToClipboard) }
    var addClipboardOnLaunch by remember { mutableStateOf(settings.addClipboardOnLaunch) }
    var copyLinkNamesByDefault by remember { mutableStateOf(settings.copyLinkNamesByDefault) }
    var richTextEnabled by remember { mutableStateOf(settings.richTextEnabled) }
    var richTextImagesEnabled by remember { mutableStateOf(settings.richTextImagesEnabled) }
    var confirmDeletions by remember { mutableStateOf(settings.confirmDeletions) }
    var requireAuthentication by remember { mutableStateOf(settings.requireAuthentication) }
    var checkForUpdatesAutomatically by remember { mutableStateOf(settings.checkForUpdatesAutomatically) }
    var playSounds by remember { mutableStateOf(settings.playSounds) }
    var useHaptics by remember { mutableStateOf(settings.useHaptics) }
    var cloudBackupEnabled by remember { mutableStateOf(settings.cloudBackupEnabled) }
    var cloudBackupTreeUri by remember { mutableStateOf(settings.cloudBackupTreeUri) }
    var cloudBackupLocationName by remember { mutableStateOf(settings.cloudBackupLocationName) }
    val initialSharedFolder = remember {
        initialSharedFolderSelection(
            settings.sharedFolderTreeUri,
            settings.sharedFolderLocationName,
            settings.cloudBackupTreeUri,
            settings.cloudBackupLocationName
        )
    }
    var sharedFolderTreeUri by remember { mutableStateOf(initialSharedFolder.treeUri) }
    var sharedFolderLocationName by remember { mutableStateOf(initialSharedFolder.locationName) }
    var status by remember { mutableStateOf(Localization.t("Not loaded.")) }
    var steadyStatus by remember { mutableStateOf(Localization.t("Ready.")) }
    var transientStatusActive by remember { mutableStateOf(false) }
    var statusSequence by remember { mutableStateOf(0L) }
    var search by remember { mutableStateOf("") }
    var section by remember { mutableStateOf(HistorySection.Text) }
    val visibleSections = remember(richTextEnabled) { visibleHistorySections(richTextEnabled) }
    val pagerState = rememberPagerState(pageCount = { visibleSections.size })
    var sortMode by remember { mutableStateOf(settings.historySort) }
    var groupFilter by remember { mutableStateOf("") }
    var deviceFilter by remember { mutableStateOf("") }
    var historyFilterKind by remember { mutableStateOf(HistoryFilterKind.Group) }
    var entries by remember { mutableStateOf<List<ClipEntry>>(emptyList()) }
    var database by remember { mutableStateOf(ClipDatabase()) }
    var viewingEntry by remember { mutableStateOf<ClipEntry?>(null) }
    var editingEntry by remember { mutableStateOf<ClipEntry?>(null) }
    var showingQuickClip by remember { mutableStateOf(quickClipDraft != null) }
    var activeQuickClipDraft by remember { mutableStateOf(quickClipDraft) }
    var showingHistoryMoreActions by remember { mutableStateOf(false) }
    var historyMoreSections by remember { mutableStateOf<List<HistorySection>>(emptyList()) }
    var deleteCandidate by remember { mutableStateOf<ClipEntry?>(null) }
    var showGroupPicker by remember { mutableStateOf(false) }
    var attemptedInitialLoad by remember { mutableStateOf(false) }
    var currentRevision by remember { mutableStateOf("") }
    var isLoadingHistory by remember { mutableStateOf(false) }
    var isSavingHistory by remember { mutableStateOf(false) }
    var announcedFirstPage by remember { mutableStateOf(false) }
    var launchClipboardHandled by remember { mutableStateOf(false) }
    var addClipboardAfterLoad by remember { mutableStateOf(false) }
    var hasLoadedHistory by remember { mutableStateOf(false) }
    var hasPendingLocalChanges by remember { mutableStateOf(false) }
    var pollingFailureCount by remember { mutableStateOf(0) }
    var loadGeneration by remember { mutableStateOf(0L) }
    var changeGeneration by remember { mutableStateOf(0L) }
    var isSavingSettings by remember { mutableStateOf(false) }
    var isCheckingForUpdate by remember { mutableStateOf(false) }
    var isDownloadingUpdate by remember { mutableStateOf(false) }
    var updateStatus by remember { mutableStateOf("") }
    var updateCandidate by remember { mutableStateOf<AndroidUpdateCandidate?>(null) }
    var pendingUpdateApk by remember { mutableStateOf<File?>(null) }
    var pendingConnectionExport by remember { mutableStateOf<String?>(null) }
    var showConnectionExportWarning by remember { mutableStateOf(false) }
    var pendingServerAuthority by remember { mutableStateOf<ServerCertificateAuthority?>(null) }
    var enableBackupAfterFolderChoice by remember { mutableStateOf(false) }
    var websiteTitleCandidate by remember { mutableStateOf<ClipEntry?>(null) }
    var isFetchingWebsiteTitle by remember { mutableStateOf(false) }
    var approvedPhotoSave by remember { mutableStateOf<Pair<ClipEntry, EmbeddedImageData>?>(null) }
    var pendingLegacyPhotoSave by remember { mutableStateOf<Pair<ClipEntry, EmbeddedImageData>?>(null) }
    var showSyncRules by remember { mutableStateOf(false) }
    var syncRules by remember { mutableStateOf<MobileSyncRulesSnapshot?>(null) }
    var syncRulesSubscribeToAll by remember { mutableStateOf(true) }
    var syncRulesSelection by remember { mutableStateOf<Set<String>>(emptySet()) }
    var isSavingSyncRules by remember { mutableStateOf(false) }
    var syncRulesStatus by remember { mutableStateOf("") }

    fun beginQuickClip() {
        val draft = activeQuickClipDraft ?: ClipEntry()
        activeQuickClipDraft = draft
        onQuickClipDraftChanged(draft)
        showingQuickClip = true
    }

    fun discardQuickClip() {
        showingQuickClip = false
        activeQuickClipDraft = null
        onQuickClipDraftDiscarded()
    }

    LaunchedEffect(externalQuickClipRequestId, hasLoadedHistory, isLoadingHistory, showConnectionSettings) {
        if (externalQuickClipRequestId == 0L || !hasLoadedHistory || isLoadingHistory || showConnectionSettings) {
            return@LaunchedEffect
        }
        beginQuickClip()
        onExternalQuickClipConsumed(externalQuickClipRequestId)
    }

    fun setTransientStatus(message: String) {
        statusSequence += 1
        val sequence = statusSequence
        transientStatusActive = true
        status = message
        scope.launch {
            delay(10_000)
            if (statusSequence == sequence) {
                transientStatusActive = false
                status = steadyStatus
            }
        }
    }

    fun setSteadyStatus(message: String, revealImmediately: Boolean = true) {
        steadyStatus = message
        if (revealImmediately || !transientStatusActive) {
            statusSequence += 1
            transientStatusActive = false
            status = message
        }
    }

    fun copyEntryToClipboard(entry: ClipEntry, includeLinkName: Boolean? = null) {
        val isStandaloneLink = LinkPresentation.standaloneUrlText(entry.Text) != null
        if (isStandaloneLink) {
            val includeName = includeLinkName ?: copyLinkNamesByDefault
            RichTextClipboard.writePlainText(context, LinkClipboardText.make(entry, includeName))
        } else {
            RichTextClipboard.write(context, entry, richTextEnabled)
        }
        playFeedback(context, ClipmanSound.Copy, playSounds, useHaptics)
        val copiedName = isStandaloneLink
            && (includeLinkName ?: copyLinkNamesByDefault)
            && entry.Name.isNotBlank()
        setTransientStatus(
            if (copiedName) Localization.t("Copied name and link to Android clipboard.")
            else Localization.t("Copied selected entry to Android clipboard.")
        )
    }

    fun reportImageAction(message: String, succeeded: Boolean) {
        setTransientStatus(message)
        announce(view, message)
        playFeedback(
            context,
            if (succeeded) ClipmanSound.Copy else ClipmanSound.Skip,
            playSounds,
            useHaptics
        )
    }

    val legacyPhotoPermission = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        val pending = pendingLegacyPhotoSave
        pendingLegacyPhotoSave = null
        if (granted && pending != null) {
            approvedPhotoSave = pending
        } else if (!granted) {
            reportImageAction(Localization.t("Paxclip needs photo storage permission to save this image."), false)
        }
    }

    LaunchedEffect(approvedPhotoSave) {
        val request = approvedPhotoSave ?: return@LaunchedEffect
        val (entry, image) = request
        runCatching {
            withContext(Dispatchers.IO) {
                AndroidImageEntryActions.saveToPhotos(
                    context.applicationContext,
                    image,
                    entry.SourceMachine,
                    entry.CreatedUnixMs
                )
            }
        }.onSuccess { saved ->
            reportImageAction(Localization.format("Saved image to Photos as {0}.", saved.displayName), true)
        }.onFailure { error ->
            reportImageAction(Localization.format("Could not save image to Photos: {0}", error.message ?: error::class.java.simpleName), false)
        }
        if (approvedPhotoSave == request) approvedPhotoSave = null
    }

    fun applyHistorySort(value: HistorySort) {
        sortMode = value
        settings.historySort = value
        setTransientStatus(Localization.format("Sort set to {0}.", value.label))
    }

    fun launchTrustedExternalActivity(action: () -> Unit) {
        activity?.beginTrustedExternalActivity()
        try {
            action()
        } catch (error: Throwable) {
            activity?.cancelTrustedExternalActivity()
            throw error
        }
    }

    val unknownSourcesLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        val apk = pendingUpdateApk
        if (apk != null && AndroidUpdateService.canInstallPackages(context)) {
            pendingUpdateApk = null
            runCatching { AndroidUpdateService.openInstaller(context, apk) }
                .onFailure { updateStatus = Localization.format("Could not open the Android installer: {0}", it.message ?: it::class.java.simpleName) }
        } else if (apk != null) {
            updateStatus = Localization.t("Allow Paxclip to install unknown apps, then choose Check Now again.")
        }
    }
    val importServerConnection = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) {
            runCatching {
                context.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readLimitedText(65_536) }
                    ?: error(Localization.t("The selected file could not be read."))
            }.mapCatching(ServerConnectionConfig::parse)
                .onSuccess { details ->
                    storageMode = MobileStorageMode.Server
                    serverUrl = details.address
                    token = details.token
                    if (details.authority != null) {
                        serverCaCertPem = details.authority.pem
                        serverCaHost = details.authority.host
                    } else if (runCatching { ServerConnectionConfig.parseAuthority(serverCaCertPem, details.address) }.getOrNull() == null) {
                        serverCaCertPem = ""
                        serverCaHost = ""
                    }
                    status = Localization.t("Server connection imported. Review it, then choose Save.")
                    announce(view, status)
                }
                .onFailure { error ->
                    status = Localization.format("Could not import server connection: {0}", error.message ?: error::class.java.simpleName)
                    announce(view, status)
                }
        }
    }
    val importServerAuthority = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) {
            runCatching {
                val pem = context.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readLimitedText(32 * 1024) }
                    ?: error(Localization.t("The selected certificate could not be read."))
                ServerConnectionConfig.parseAuthority(pem, serverUrl)
                    ?: error(Localization.t("The selected file does not contain a certificate authority."))
            }.onSuccess { authority ->
                pendingServerAuthority = authority
            }.onFailure { error ->
                status = Localization.format("Could not import private authority: {0}", error.message ?: error::class.java.simpleName)
                announce(view, status)
            }
        }
    }
    val exportServerConnection = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/json")
    ) { uri ->
        val content = pendingConnectionExport
        pendingConnectionExport = null
        if (uri != null && content != null) {
            runCatching {
                context.contentResolver.openOutputStream(uri, "wt")?.bufferedWriter()?.use { it.write(content) }
                    ?: error(Localization.t("The selected file could not be written."))
            }.onSuccess {
                status = Localization.t("Server connection file exported.")
                announce(view, status)
            }.onFailure { error ->
                status = Localization.format("Could not export server connection: {0}", error.message ?: error::class.java.simpleName)
                announce(view, status)
            }
        }
    }
    val chooseBackupFolder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        val shouldEnable = enableBackupAfterFolderChoice
        enableBackupAfterFolderChoice = false
        if (uri != null) {
            runCatching {
                context.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
                cloudBackupTreeUri = uri.toString()
                cloudBackupLocationName = CloudHistoryBackup.locationName(context, uri)
                if (shouldEnable) cloudBackupEnabled = true
                status = Localization.t("History backup folder selected. Choose Save to apply it.")
                announce(view, status)
            }.onFailure { error ->
                status = Localization.format("Could not use the selected backup folder: {0}", error.message ?: error::class.java.simpleName)
                announce(view, status)
            }
        }
    }
    val chooseSharedFolder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) {
            runCatching {
                context.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
                sharedFolderTreeUri = uri.toString()
                sharedFolderLocationName = CloudHistoryBackup.locationName(context, uri)
                status = Localization.t("Shared folder selected. Choose Save to apply it.")
                announce(view, status)
            }.onFailure { error ->
                status = Localization.format("Could not use the selected shared folder: {0}", error.message ?: error::class.java.simpleName)
                announce(view, status)
            }
        }
    }
    LaunchedEffect(externalConnectionImport?.id) {
        val request = externalConnectionImport ?: return@LaunchedEffect
        val details = request.details
        if (details != null) {
            storageMode = MobileStorageMode.Server
            serverUrl = details.address
            token = details.token
            if (details.authority != null) {
                serverCaCertPem = details.authority.pem
                serverCaHost = details.authority.host
            } else if (runCatching { ServerConnectionConfig.parseAuthority(serverCaCertPem, details.address) }.getOrNull() == null) {
                serverCaCertPem = ""
                serverCaHost = ""
            }
            showConnectionSettings = true
            status = Localization.t("Server connection imported. Review it, then choose Save.")
        } else {
            status = Localization.format("Could not import server connection: {0}", request.errorMessage)
        }
        announce(view, status)
        onExternalConnectionImportConsumed(request.id)
    }

    fun releaseFolderPermission(uriValue: String) {
        if (uriValue.isBlank()) return
        runCatching {
            context.contentResolver.releasePersistableUriPermission(
                Uri.parse(uriValue),
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        }
    }

    fun releaseFolderPermissionIfUnused(uriValue: String, retainedUris: Set<String>) {
        if (uriValue.isNotBlank() && uriValue !in retainedUris) releaseFolderPermission(uriValue)
    }

    fun discardSettingsChanges() {
        if (cloudBackupTreeUri.isNotBlank() && cloudBackupTreeUri != settings.cloudBackupTreeUri) {
            releaseFolderPermissionIfUnused(
                cloudBackupTreeUri,
                setOf(settings.cloudBackupTreeUri, settings.sharedFolderTreeUri)
            )
        }
        if (sharedFolderTreeUri.isNotBlank() && sharedFolderTreeUri != settings.sharedFolderTreeUri) {
            releaseFolderPermissionIfUnused(
                sharedFolderTreeUri,
                setOf(settings.cloudBackupTreeUri, settings.sharedFolderTreeUri)
            )
        }
        serverUrl = settings.serverUrl
        storageMode = settings.storageMode
        token = settings.serverToken
        serverCaCertPem = settings.serverCaCertPem
        serverCaHost = settings.serverCaHost
        password = settings.historyPassword
        deviceName = settings.deviceName
        copyRemoteToClipboard = settings.copyRemoteToClipboard
        addClipboardOnLaunch = settings.addClipboardOnLaunch
        copyLinkNamesByDefault = settings.copyLinkNamesByDefault
        sortMode = settings.historySort
        richTextEnabled = settings.richTextEnabled
        richTextImagesEnabled = settings.richTextImagesEnabled
        confirmDeletions = settings.confirmDeletions
        requireAuthentication = settings.requireAuthentication
        checkForUpdatesAutomatically = settings.checkForUpdatesAutomatically
        playSounds = settings.playSounds
        useHaptics = settings.useHaptics
        cloudBackupEnabled = settings.cloudBackupEnabled
        cloudBackupTreeUri = settings.cloudBackupTreeUri
        cloudBackupLocationName = settings.cloudBackupLocationName
        val shared = initialSharedFolderSelection(
            settings.sharedFolderTreeUri,
            settings.sharedFolderLocationName,
            settings.cloudBackupTreeUri,
            settings.cloudBackupLocationName
        )
        sharedFolderTreeUri = shared.treeUri
        sharedFolderLocationName = shared.locationName
        showConnectionSettings = false
    }

    BackHandler(enabled = showConnectionSettings && !showSyncRules && !isSavingSettings) {
        discardSettingsChanges()
    }

    BackHandler(enabled = showSyncRules && !isSavingSyncRules) {
        showSyncRules = false
    }

    LaunchedEffect(showSyncRules) {
        if (!showSyncRules) return@LaunchedEffect
        val effectiveDeviceName = deviceName.ifBlank { AndroidSettings.defaultDeviceName() }
        val snapshot = withContext(Dispatchers.IO) {
            runCatching { historyRepository.syncRulesSnapshot(effectiveDeviceName) }.getOrNull()
        } ?: MobileSyncRulesSnapshot(null, false, true, emptyList(), false, emptyList())
        syncRules = snapshot
        syncRulesSubscribeToAll = snapshot.subscribesToAll
        syncRulesSelection = snapshot.subscribedKeys.toSet()
        syncRulesStatus = ""
    }

    fun saveSettings(snapshot: MobileSettingsSnapshot) {
        settings.serverUrl = snapshot.serverUrl
        settings.storageMode = snapshot.storageMode
        settings.serverToken = snapshot.token
        settings.serverCaCertPem = snapshot.serverCaCertPem
        settings.serverCaHost = snapshot.serverCaHost
        settings.historyPassword = snapshot.password
        settings.deviceName = snapshot.deviceName
        settings.copyRemoteToClipboard = snapshot.copyRemoteToClipboard
        settings.addClipboardOnLaunch = snapshot.addClipboardOnLaunch
        settings.copyLinkNamesByDefault = snapshot.copyLinkNamesByDefault
        settings.historySort = snapshot.historySort
        settings.richTextEnabled = snapshot.richTextEnabled
        settings.richTextImagesEnabled = snapshot.richTextImagesEnabled
        settings.confirmDeletions = snapshot.confirmDeletions
        settings.requireAuthentication = snapshot.requireAuthentication
        settings.checkForUpdatesAutomatically = snapshot.checkForUpdatesAutomatically
        settings.playSounds = snapshot.playSounds
        settings.useHaptics = snapshot.useHaptics
        settings.cloudBackupEnabled = snapshot.cloudBackupEnabled
        settings.cloudBackupTreeUri = snapshot.cloudBackupTreeUri
        settings.cloudBackupLocationName = snapshot.cloudBackupLocationName
        settings.sharedFolderTreeUri = snapshot.sharedFolderTreeUri
        settings.sharedFolderLocationName = snapshot.sharedFolderLocationName
    }

    fun backupOptions(enabled: Boolean = cloudBackupEnabled, treeUri: String = cloudBackupTreeUri) =
        CloudBackupOptions(enabled = enabled, treeUri = treeUri)

    fun loadHistory(
        announceResult: Boolean = true,
        checkRevisionFirst: Boolean = false
    ) {
        if (storageMode == MobileStorageMode.Server && (serverUrl.isBlank() || token.isBlank())) {
            status = Localization.t("Server address and token are required before loading history.")
            showConnectionSettings = true
            return
        }
        if (storageMode == MobileStorageMode.SharedFolder && sharedFolderTreeUri.isBlank()) {
            status = Localization.t("Choose a shared folder before loading history.")
            showConnectionSettings = true
            return
        }
        if (storageMode.isSynchronized() && password.isBlank()) {
            status = Localization.t("Synchronized history requires a nonblank history password.")
            showConnectionSettings = true
            return
        }
        if (isLoadingHistory || isSavingHistory) return
        val generation = loadGeneration + 1
        loadGeneration = generation
        val requestedMode = storageMode
        val requestedServerUrl = serverUrl
        val requestedToken = token
        val requestedCaCertPem = serverCaCertPem
        val requestedCaHost = serverCaHost
        val requestedPassword = password
        val requestedDeviceName = deviceName.ifBlank { AndroidSettings.defaultDeviceName() }
        val requestedSharedFolderTreeUri = sharedFolderTreeUri
        val databaseSnapshot = database
        val requestedRevision = currentRevision
        val requestedPendingChanges = hasPendingLocalChanges
        val requestedBackup = backupOptions()
        val preserveClipboardDuringInitialLoad = !launchClipboardHandled && addClipboardOnLaunch
        isLoadingHistory = true
        if (announceResult) {
            status = Localization.t("Loading history...")
            announce(view, Localization.t("Loading history"))
        }
        scope.launch {
            val oldEntries = entries
            var currentForSync = databaseSnapshot
            var localCacheIsCurrent = false
            val storageClient = if (requestedMode.isSynchronized()) {
                createHistoryStorageClient(
                    context.applicationContext,
                    requestedMode,
                    requestedServerUrl,
                    requestedToken,
                    requestedPassword,
                    requestedCaCertPem,
                    requestedCaHost,
                    requestedSharedFolderTreeUri
                )
            } else null
            if (requestedMode.isSynchronized() && !hasLoadedHistory) {
                val cachedPreview = withContext(Dispatchers.IO) {
                    storageMutex.withLock {
                        runCatching {
                            historyRepository.prepareStorage(requireNotNull(storageClient))
                            historyRepository.loadCachedView(requestedPassword, requestedDeviceName)
                        }.getOrNull()
                    }
                }
                if (generation != loadGeneration) {
                    isLoadingHistory = false
                    return@launch
                }
                if (cachedPreview != null) {
                    currentForSync = cachedPreview
                    localCacheIsCurrent = true
                    database = cachedPreview
                    entries = cachedPreview.Entries
                    hasLoadedHistory = true
                    status = Localization.format("Cached history loaded; refreshing {0}.", requestedMode.storageDisplayName())
                }
            }
            val result = withContext(Dispatchers.IO) {
                storageMutex.withLock {
                    runCatching {
                        if (requestedMode == MobileStorageMode.Local) {
                            MobileSyncResult(historyRepository.loadLocal(requestedPassword), "", false)
                        } else {
                            try {
                                val client = requireNotNull(storageClient)
                                if (checkRevisionFirst && requestedRevision.isNotBlank() && !requestedPendingChanges) {
                                    // The rules bucket and every subscribed channel are
                                    // checked, not just the main history bucket.
                                    val unchanged = historyRepository.storageUnchanged(
                                        client,
                                        requestedDeviceName,
                                        requestedRevision
                                    )
                                    if (unchanged) {
                                        return@runCatching MobileSyncResult(databaseSnapshot, requestedRevision, false)
                                    }
                                }
                                historyRepository.synchronize(
                                    client = client,
                                    password = requestedPassword,
                                    current = currentForSync,
                                    backupOptions = requestedBackup,
                                    localAlreadySaved = localCacheIsCurrent,
                                    deviceName = requestedDeviceName
                                )
                            } catch (error: Throwable) {
                                val cached = historyRepository.loadCachedView(requestedPassword, requestedDeviceName)
                                    ?: throw error
                                MobileSyncResult(
                                    database = cached,
                                    revision = requestedRevision,
                                    uploaded = false,
                                    pendingError = error.message ?: error::class.java.simpleName
                                )
                            }
                        }
                    }
                }
            }
            if (generation != loadGeneration) return@launch
            isLoadingHistory = false
            result.onSuccess { sync ->
                if (sync.pendingError == null) {
                    pollingFailureCount = 0
                    hasPendingLocalChanges = false
                    setSteadyStatus(
                        if (storageMode == MobileStorageMode.Local) Localization.t("Ready. Using local history.")
                        else Localization.format("Ready. {0} sync connected.", storageMode.syncStatusName()),
                        revealImmediately = false
                    )
                } else {
                    pollingFailureCount = minOf(pollingFailureCount + 1, 4)
                    setSteadyStatus(
                        Localization.format("Using local history; {0} sync is pending: {1}", storageMode.syncStatusName(), sync.pendingError)
                    )
                }
                val loadedDatabase = sync.database
                if (storageMode == MobileStorageMode.Local || sync.revision != currentRevision || entries.isEmpty() || !SyncConflictResolver.hasSameContent(database, loadedDatabase)) {
                    currentRevision = sync.revision
                    database = loadedDatabase
                    entries = loadedDatabase.Entries
                    hasLoadedHistory = true
                    val remoteSource = handleRemoteAdditions(
                        context = context,
                        oldEntries = oldEntries,
                        newEntries = loadedDatabase.Entries,
                        enabled = storageMode.isSynchronized() && !announceResult,
                        localMachine = deviceName.ifBlank { AndroidSettings.defaultDeviceName() },
                        shouldCopyToClipboard = copyRemoteToClipboard && !preserveClipboardDuringInitialLoad,
                        richTextEnabled = richTextEnabled,
                        playSounds = playSounds,
                        useHaptics = useHaptics
                    )
                    if (remoteSource != null) {
                        setTransientStatus(Localization.format("Clipboard updated by {0}.", remoteSource))
                    }
                }
                if (sync.backupError != null) {
                    setSteadyStatus(Localization.format("History loaded, but cloud backup failed: {0}", sync.backupError))
                }
                sync.writeThroughMessage?.let { message ->
                    setTransientStatus(message)
                    announce(view, message)
                }
                if (announceResult) announce(view, Localization.t("History refreshed"))
                if (preserveClipboardDuringInitialLoad) {
                    launchClipboardHandled = true
                    addClipboardAfterLoad = true
                } else if (!launchClipboardHandled) {
                    launchClipboardHandled = true
                }
            }.onFailure { error ->
                pollingFailureCount = minOf(pollingFailureCount + 1, 4)
                setSteadyStatus(Localization.format("Could not load history: {0}", error.message ?: error::class.java.simpleName))
                if (announceResult && storageMode.isSynchronized() && !hasLoadedHistory) showConnectionSettings = true
                if (announceResult) announce(view, Localization.t("Could not load history"))
            }
        }
    }

    fun saveDatabaseChange(
        actionText: String,
        completionStatus: String = Localization.format("{0} complete.", actionText),
        playCopyFeedback: Boolean = actionText == Localization.t("Adding Android clipboard image") ||
            actionText == Localization.t("Adding Android clipboard text"),
        mutation: (ClipDatabase) -> ClipDatabase
    ) {
        loadGeneration += 1
        isLoadingHistory = false
        val generation = changeGeneration + 1
        changeGeneration = generation
        isSavingHistory = true
        val previousDatabase = database
        val previousPendingLocalChanges = hasPendingLocalChanges
        val requestedMode = storageMode
        val requestedServerUrl = serverUrl
        val requestedToken = token
        val requestedCaCertPem = serverCaCertPem
        val requestedCaHost = serverCaHost
        val requestedPassword = password
        val requestedDeviceName = deviceName.ifBlank { AndroidSettings.defaultDeviceName() }
        val requestedSharedFolderTreeUri = sharedFolderTreeUri
        val requestedBackup = backupOptions()
        val requestedRevision = currentRevision
        val updatedLocal = mutation(database)
        database = updatedLocal
        entries = updatedLocal.Entries
        hasLoadedHistory = true
        if (requestedMode.isSynchronized()) hasPendingLocalChanges = true
        setSteadyStatus(
            if (requestedMode.isSynchronized()) {
                Localization.format("{0}; {1} sync in progress.", actionText, requestedMode.syncStatusName())
            }
            else Localization.t("Saving change.")
        )
        if (playCopyFeedback) {
            playFeedback(context, ClipmanSound.Copy, playSounds, useHaptics)
        }
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                storageMutex.withLock {
                    runCatching {
                        if (requestedMode == MobileStorageMode.Local) {
                            val backupError = try {
                                historyRepository.saveLocal(updatedLocal, requestedPassword, requestedBackup)
                            } catch (error: Exception) {
                                val reloaded = try {
                                    historyRepository.loadLocalOrNull(requestedPassword)
                                } catch (_: Exception) {
                                    null
                                }
                                throw LocalHistoryWriteException(error, reloaded)
                            }
                            MobileSyncResult(updatedLocal, "", false, backupError = backupError)
                        } else {
                            val storageClient = createHistoryStorageClient(
                                context.applicationContext,
                                requestedMode,
                                requestedServerUrl,
                                requestedToken,
                                requestedPassword,
                                requestedCaCertPem,
                                requestedCaHost,
                                requestedSharedFolderTreeUri
                            )
                            historyRepository.persistMutation(
                                client = storageClient,
                                password = requestedPassword,
                                current = updatedLocal,
                                expectedRevision = requestedRevision,
                                backupOptions = requestedBackup,
                                deviceName = requestedDeviceName
                            )
                        }
                    }
                }
            }
            if (generation != changeGeneration) return@launch
            isSavingHistory = false
            result.onSuccess { sync ->
                database = sync.database
                entries = sync.database.Entries
                currentRevision = sync.revision
                hasPendingLocalChanges = false
                pollingFailureCount = 0
                val completed = if (requestedMode.isSynchronized()) {
                    Localization.format("{0} and synced with {1}.", completionStatus.trim().trimEnd('.', '。'), requestedMode.storageDisplayName())
                } else {
                    completionStatus
                }
                if (sync.backupError != null) {
                    setSteadyStatus(Localization.format("{0} but cloud backup failed: {1}", completed.trimEnd('.', '。'), sync.backupError))
                } else {
                    setTransientStatus(sync.writeThroughMessage?.let { Localization.format("{0} {1}", completed, it) } ?: completed)
                    setSteadyStatus(
                        if (requestedMode.isSynchronized()) {
                            Localization.format("Ready. {0} sync connected.", requestedMode.syncStatusName())
                        }
                        else Localization.t("Ready. Using local history."),
                        revealImmediately = false
                    )
                }
                sync.writeThroughMessage?.let { announce(view, it) }
            }.onFailure { error ->
                if (error is LocalHistoryWriteException) {
                    val restored = recoverHistoryAfterLocalWriteFailure(previousDatabase, error.reloadedDatabase)
                    database = restored
                    entries = restored.Entries
                    hasLoadedHistory = true
                    hasPendingLocalChanges = previousPendingLocalChanges
                    setSteadyStatus(localHistoryWriteFailureStatus(actionText, error.cause ?: error))
                } else if (error is MobileMutationException && !error.localSaved) {
                    val reloaded = withContext(Dispatchers.IO) {
                        runCatching {
                            historyRepository.loadCachedView(requestedPassword, requestedDeviceName)
                        }.getOrNull()
                    }
                    val restored = recoverHistoryAfterLocalWriteFailure(previousDatabase, reloaded)
                    database = restored
                    entries = restored.Entries
                    hasLoadedHistory = true
                    hasPendingLocalChanges = previousPendingLocalChanges
                    setSteadyStatus(localHistoryWriteFailureStatus(actionText, error.cause ?: error))
                } else {
                    pollingFailureCount = minOf(pollingFailureCount + 1, 4)
                    val failure = if (requestedMode.isSynchronized()) {
                        remoteHistoryWriteFailureStatus(
                            actionText,
                            error,
                            requestedMode.syncStatusName()
                        )
                    } else {
                        Localization.format("{0} failed: {1}", actionText, error.message ?: error::class.java.simpleName)
                    }
                    setSteadyStatus(failure)
                }
            }
        }
    }

    val restoreHistoryBackup = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) {
            if (password.isBlank()) {
                status = Localization.t("Set and save a history password before restoring a cloud backup.")
                announce(view, status)
            } else {
                status = Localization.t("Reading encrypted history backup...")
                announce(view, status)
                scope.launch {
                    val result = withContext(Dispatchers.IO) {
                        runCatching { CloudHistoryBackup.read(context, uri, password) }
                    }
                    result.onSuccess { imported ->
                        saveDatabaseChange(Localization.t("Restoring history backup")) { current ->
                            SyncConflictResolver.merge(target = current, source = imported)
                        }
                    }.onFailure { error ->
                        status = Localization.format("Could not restore history backup: {0}", error.message ?: error::class.java.simpleName)
                        announce(view, status)
                    }
                }
            }
        }
    }

    fun addCurrentClipboardText(preserveExistingMetadata: Boolean = false) {
        val entrySnapshot = database.Entries
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    RichTextClipboard.read(
                        context = context,
                        includeRichText = richTextEnabled,
                        includeImages = richTextImagesEnabled,
                        existingEntries = entrySnapshot,
                        forHistoryCapture = true
                    )
                }
            }
            result.onSuccess { clipboardContent ->
                val clipboardText = clipboardContent.text.trim()
                if (clipboardText.isEmpty()) {
                    setTransientStatus(Localization.t("The Android clipboard does not contain text or an image to add."))
                    return@onSuccess
                }
                if (preserveExistingMetadata && database.Entries.any { it.Text == clipboardText }) {
                    return@onSuccess
                }
                val image = EmbeddedImageRichText.parse(clipboardContent.richText)
                if (image != null && EmbeddedImageRichText.exceedsTotalBudget(database.Entries, clipboardText, image.bytes.size)) {
                    setTransientStatus(Localization.t("Paxclip's 8 MiB embedded-image history limit has been reached. Delete an image entry before adding another."))
                    return@onSuccess
                }
                val isImage = image != null
                saveDatabaseChange(if (isImage) Localization.t("Adding Android clipboard image") else Localization.t("Adding Android clipboard text")) { current ->
                    SyncConflictResolver.addText(
                        current,
                        clipboardText,
                        deviceName.ifBlank { AndroidSettings.defaultDeviceName() },
                        clipboardContent.richText,
                        preserveExistingMetadata
                    )
                }
            }.onFailure { error ->
                setTransientStatus(error.message ?: Localization.t("The Android clipboard could not be added."))
            }
        }
    }

    LaunchedEffect(
        externalImageImport?.id,
        externalImageImport?.isReading,
        externalImageImport?.image,
        externalImageImport?.errorMessage,
        hasLoadedHistory,
        isLoadingHistory,
        showConnectionSettings
    ) {
        val request = externalImageImport ?: return@LaunchedEffect
        if (request.isReading) {
            setTransientStatus(Localization.t("Reading shared photo..."))
            return@LaunchedEffect
        }
        request.errorMessage?.let { message ->
            setTransientStatus(message)
            announce(view, message)
            onExternalImageImportConsumed(request.id)
            return@LaunchedEffect
        }
        if (!hasLoadedHistory || isLoadingHistory || showConnectionSettings) return@LaunchedEffect
        if (!richTextEnabled) {
            val message = Localization.t("Enable Rich Text history before sharing photos to Paxclip.")
            setTransientStatus(message)
            announce(view, message)
            onExternalImageImportConsumed(request.id)
            return@LaunchedEffect
        }
        if (!richTextImagesEnabled) {
            val message = Localization.t("Enable Include images in Rich Text history before sharing photos to Paxclip.")
            setTransientStatus(message)
            announce(view, message)
            onExternalImageImportConsumed(request.id)
            return@LaunchedEffect
        }
        val result = runCatching {
            AndroidImageClipboard.contentForPreparedImage(request.image ?: error(Localization.t("The shared photo could not be read.")), database.Entries)
        }
        result.onSuccess { sharedContent ->
            saveDatabaseChange(
                actionText = Localization.t("Adding shared photo"),
                completionStatus = Localization.t("Shared photo added to Rich Text history."),
                playCopyFeedback = true
            ) { current ->
                SyncConflictResolver.addText(
                    current,
                    sharedContent.text,
                    deviceName.ifBlank { AndroidSettings.defaultDeviceName() },
                    sharedContent.richText
                )
            }
        }.onFailure { error ->
            val message = error.message ?: Localization.t("The shared photo could not be added.")
            setTransientStatus(message)
            announce(view, message)
        }
        onExternalImageImportConsumed(request.id)
    }

    LaunchedEffect(
        externalTextImport?.id,
        hasLoadedHistory,
        isLoadingHistory,
        showConnectionSettings
    ) {
        val request = externalTextImport ?: return@LaunchedEffect
        request.errorMessage?.let { message ->
            setTransientStatus(message)
            announce(view, message)
            onExternalTextImportConsumed(request.id)
            return@LaunchedEffect
        }
        if (!hasLoadedHistory || isLoadingHistory || showConnectionSettings) return@LaunchedEffect
        val richText = if (richTextEnabled && request.html.isNotBlank()) {
            RichTextClipboard.normalize(
                RichTextPayload(HtmlFragment = request.html, PreferredFormat = "Html")
            )
        } else {
            null
        }
        saveDatabaseChange(
            actionText = Localization.t("Adding shared text"),
            completionStatus = Localization.t("Shared text added to Paxclip history."),
            playCopyFeedback = true
        ) { current ->
            SyncConflictResolver.addText(
                current,
                request.text,
                deviceName.ifBlank { AndroidSettings.defaultDeviceName() },
                richText
            )
        }
        onExternalTextImportConsumed(request.id)
    }

    fun offerWebsiteTitle(entry: ClipEntry) {
        if (entry.Name.isNotBlank() || !LinkPresentation.isFetchableHttpUrl(entry.Text)) return
        websiteTitleCandidate = entry
    }

    fun fetchWebsiteTitle(entry: ClipEntry) {
        if (isFetchingWebsiteTitle) return
        websiteTitleCandidate = null
        isFetchingWebsiteTitle = true
        setTransientStatus(Localization.t("Retrieving website title..."))
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { WebsiteTitleFetcher.fetch(entry.Text) }
            }
            isFetchingWebsiteTitle = false
            result.onSuccess { title ->
                val currentEntry = database.Entries.firstOrNull { it.Id == entry.Id }
                if (currentEntry == null || currentEntry.Text != entry.Text || currentEntry.Name.isNotBlank()) {
                    playFeedback(context, ClipmanSound.Skip, playSounds, useHaptics)
                    setTransientStatus(Localization.t("The entry changed before its website title was applied."))
                    return@onSuccess
                }
                saveDatabaseChange(Localization.t("Using website title as entry name")) { current ->
                    val latest = current.Entries.firstOrNull { it.Id == entry.Id }
                    if (latest == null || latest.Text != entry.Text || latest.Name.isNotBlank()) {
                        current
                    } else {
                        SyncConflictResolver.updateEntry(current, latest.copy(Name = title))
                    }
                }
            }.onFailure { error ->
                playFeedback(context, ClipmanSound.Skip, playSounds, useHaptics)
                setTransientStatus(error.message ?: Localization.t("The website title could not be retrieved."))
            }
        }
    }

    fun installDownloadedUpdate(apk: File) {
        if (AndroidUpdateService.canInstallPackages(context)) {
            runCatching { AndroidUpdateService.openInstaller(context, apk) }
                .onFailure { updateStatus = Localization.format("Could not open the Android installer: {0}", it.message ?: it::class.java.simpleName) }
        } else {
            pendingUpdateApk = apk
            updateStatus = Localization.t("Allow Paxclip to install updates, then return to continue.")
            launchTrustedExternalActivity {
                unknownSourcesLauncher.launch(AndroidUpdateService.unknownSourcesSettingsIntent(context))
            }
        }
    }

    fun checkForUpdates(userInitiated: Boolean) {
        if (isCheckingForUpdate || isDownloadingUpdate) return
        isCheckingForUpdate = true
        if (userInitiated) updateStatus = Localization.t("Checking for updates...")
        scope.launch {
            runCatching { AndroidUpdateService.check(BuildConfig.VERSION_NAME) }
                .onSuccess { candidate ->
                    settings.lastUpdateCheckUnixMs = System.currentTimeMillis()
                    if (candidate == null) {
                        if (userInitiated) updateStatus = Localization.t("Paxclip is up to date.")
                    } else {
                        updateCandidate = candidate
                        updateStatus = Localization.format("Paxclip {0} is available.", candidate.version)
                    }
                }
                .onFailure { error ->
                    if (userInitiated) {
                        updateStatus = Localization.format("Could not check for updates: {0}", error.message ?: error::class.java.simpleName)
                    }
                }
            isCheckingForUpdate = false
        }
    }

    fun downloadUpdate(candidate: AndroidUpdateCandidate) {
        if (isDownloadingUpdate) return
        updateCandidate = null
        isDownloadingUpdate = true
        updateStatus = Localization.format("Downloading Paxclip {0}...", candidate.version)
        scope.launch {
            runCatching { AndroidUpdateService.downloadAndVerify(context, candidate) }
                .onSuccess { apk ->
                    updateStatus = Localization.format("Paxclip {0} is ready to install.", candidate.version)
                    installDownloadedUpdate(apk)
                }
                .onFailure { error ->
                    updateStatus = Localization.format("Could not prepare the update: {0}", error.message ?: error::class.java.simpleName)
                }
            isDownloadingUpdate = false
        }
    }

    LaunchedEffect(Unit) {
        val day = 24L * 60L * 60L * 1000L
        if (checkForUpdatesAutomatically && System.currentTimeMillis() - settings.lastUpdateCheckUnixMs >= day) {
            delay(3_000)
            checkForUpdates(userInitiated = false)
        }
    }

    LaunchedEffect(addClipboardAfterLoad) {
        if (addClipboardAfterLoad) {
            addClipboardAfterLoad = false
            addCurrentClipboardText(preserveExistingMetadata = true)
        }
    }

    if (storageMode == MobileStorageMode.Server && serverUrl.isNotBlank() && token.isNotBlank() && entries.isEmpty() && status == Localization.t("Not loaded.")) {
        status = Localization.t("Server details loaded. Enter the history password, then choose Load History.")
    }

    LaunchedEffect(storageMode, serverUrl, token, password, sharedFolderTreeUri, showConnectionSettings, appIsForeground) {
        val ready = when (storageMode) {
            MobileStorageMode.Local -> true
            MobileStorageMode.Server -> serverUrl.isNotBlank() && token.isNotBlank() && password.isNotBlank()
            MobileStorageMode.SharedFolder -> sharedFolderTreeUri.isNotBlank() && password.isNotBlank()
        }
        if (appIsForeground && !showConnectionSettings && ready) {
            if (!attemptedInitialLoad) {
                attemptedInitialLoad = true
                loadHistory()
            } else {
                loadHistory(announceResult = false, checkRevisionFirst = true)
            }
        }
    }

    LaunchedEffect(storageMode, serverUrl, token, password, sharedFolderTreeUri, showConnectionSettings, appIsForeground, pollingFailureCount) {
        fun synchronizedStorageReady(): Boolean = when (storageMode) {
            MobileStorageMode.Local -> false
            MobileStorageMode.Server -> serverUrl.isNotBlank() && token.isNotBlank() && password.isNotBlank()
            MobileStorageMode.SharedFolder -> sharedFolderTreeUri.isNotBlank() && password.isNotBlank()
        }
        while (appIsForeground && synchronizedStorageReady() && !showConnectionSettings) {
            val delaySeconds = minOf(60L, 5L * (1L shl pollingFailureCount.coerceIn(0, 3)))
            delay(delaySeconds * 1_000L)
            loadHistory(announceResult = false, checkRevisionFirst = true)
        }
    }

    val sectionEntries = remember(entries, section, richTextEnabled) {
        entries.filter { entryBelongsToSection(it, section, richTextEnabled) }
    }
    val groups = remember(entries) {
        canonicalLabels(entries) { it.Group }
    }
    val devices = remember(entries) {
        canonicalLabels(entries) { it.SourceMachine }
    }
    val visibleEntries = remember(sectionEntries, search, sortMode, historyFilterKind, groupFilter, deviceFilter) {
        filteredAndSortedEntries(sectionEntries, search, sortMode, historyFilterKind, groupFilter, deviceFilter)
    }
    val selectedListState = when (section) {
        HistorySection.Text -> textListState
        HistorySection.RichText -> richTextListState
        HistorySection.Links -> linksListState
    }

    LaunchedEffect(section, historyFilterKind, groupFilter, deviceFilter, search, sortMode) {
        if (visibleEntries.isNotEmpty()) selectedListState.scrollToItem(0)
    }

    LaunchedEffect(richTextEnabled) {
        if (section !in visibleSections) section = HistorySection.Text
    }

    LaunchedEffect(section, visibleSections) {
        val page = visibleSections.indexOf(section).coerceAtLeast(0)
        if (pagerState.currentPage != page) {
            pagerState.animateScrollToPage(page)
        }
    }

    LaunchedEffect(pagerState.currentPage, visibleSections) {
        val newSection = visibleSections.getOrNull(pagerState.currentPage) ?: HistorySection.Text
        if (section != newSection) {
            section = newSection
            if (announcedFirstPage) {
                setTransientStatus(
                    Localization.format("{0} clipboard history. Page {1} of {2}.", newSection.label, pagerState.currentPage + 1, visibleSections.size)
                )
            }
        } else {
            announcedFirstPage = true
        }
    }

    websiteTitleCandidate?.let { entry ->
        AlertDialog(
            onDismissRequest = { websiteTitleCandidate = null },
            title = { Text(Localization.t("Use Website Title as Name?")) },
            text = {
                Text(
                    Localization.format(
                        "Paxclip will contact {0} once to read the page title. The website can see that it was contacted. Paxclip sends the selected link request, but no cookies, credentials or other clipboard content.\n\nDestination: {1}",
                        LinkPresentation.disclosureHost(entry.Text) ?: Localization.t("the selected website"),
                        LinkPresentation.shortenedDestination(entry.Text) ?: entry.Text
                    )
                )
            },
            confirmButton = {
                TextButton(onClick = { fetchWebsiteTitle(entry) }) { Text(Localization.t("Retrieve Title")) }
            },
            dismissButton = {
                TextButton(onClick = { websiteTitleCandidate = null }) { Text(Localization.t("Cancel")) }
            }
        )
    }
    editingEntry?.let { entry ->
        EntryPropertiesDialog(
            entry = entry,
            onDismiss = { editingEntry = null },
            onSave = { updated ->
                editingEntry = null
                saveDatabaseChange(Localization.t("Saving entry")) { database ->
                    SyncConflictResolver.updateEntry(database, updated)
                }
            },
            onDelete = {
                editingEntry = null
                if (confirmDeletions) {
                    deleteCandidate = entry
                } else {
                    saveDatabaseChange(Localization.t("Deleting entry")) { database ->
                        SyncConflictResolver.deleteEntry(database, entry.Id)
                    }
                }
            }
        )
    }
    viewingEntry?.let { entry ->
        val links = extractLinks(entry.Text)
        ViewEntryDialog(
            entry = entry,
            links = links,
            onDismiss = { viewingEntry = null },
            onCopy = { copyEntryToClipboard(entry) },
            onCopyLink = { copyEntryToClipboard(entry, includeLinkName = false) },
            onCopyNameAndLink = { copyEntryToClipboard(entry, includeLinkName = true) },
            copyLinkNamesByDefault = copyLinkNamesByDefault,
            onOpenLink = { link ->
                openLink(context, link)
            },
            onEdit = {
                viewingEntry = null
                editingEntry = entry
            },
            onUseWebsiteTitle = {
                viewingEntry = null
                offerWebsiteTitle(entry)
            }
        )
    }
    deleteCandidate?.let { entry ->
        ConfirmDeleteDialog(
            entry = entry,
            onDismiss = { deleteCandidate = null },
            onDelete = {
                deleteCandidate = null
                saveDatabaseChange(Localization.t("Deleting entry")) { database ->
                    SyncConflictResolver.deleteEntry(database, entry.Id)
                }
            }
        )
    }
    if (showingHistoryMoreActions) {
        HistoryMoreActionsDialog(
            sections = historyMoreSections,
            onSectionChanged = { selected ->
                section = selected
                showingHistoryMoreActions = false
            },
            onOpenSettings = {
                showingHistoryMoreActions = false
                showConnectionSettings = true
            },
            onDismiss = { showingHistoryMoreActions = false }
        )
    }
    if (showingQuickClip) {
        EntryPropertiesDialog(
            entry = activeQuickClipDraft ?: ClipEntry(),
            isNew = true,
            onDraftChanged = { updated ->
                activeQuickClipDraft = updated
                onQuickClipDraftChanged(updated)
            },
            onDismiss = { discardQuickClip() },
            onSave = { entry ->
                discardQuickClip()
                saveDatabaseChange(Localization.t("Saving Quick Clip"), Localization.t("Quick Clip saved.")) { current ->
                    SyncConflictResolver.addManualEntry(
                        current,
                        entry,
                        deviceName.ifBlank { AndroidSettings.defaultDeviceName() }
                    )
                }
            },
            onDelete = null
        )
    }
    updateCandidate?.let { candidate ->
        AlertDialog(
            onDismissRequest = { updateCandidate = null },
            title = { Text(Localization.t("Paxclip update available")) },
            text = { Text(Localization.format("Paxclip {0} is available. Android will ask you to approve the installation.", candidate.version)) },
            confirmButton = {
                TextButton(onClick = { downloadUpdate(candidate) }) { Text(Localization.t("Download")) }
            },
            dismissButton = {
                TextButton(onClick = { updateCandidate = null }) { Text(Localization.t("Not now")) }
            }
        )
    }
    if (showGroupPicker) {
        GroupPickerDialog(
            groups = groups,
            devices = devices,
            selectedKind = historyFilterKind,
            selectedGroup = groupFilter,
            selectedDevice = deviceFilter,
            onDismiss = { showGroupPicker = false },
            onSelect = { kind, value ->
                historyFilterKind = kind
                if (kind == HistoryFilterKind.Device) {
                    deviceFilter = value
                } else {
                    groupFilter = value
                }
                showGroupPicker = false
            }
        )
    }
    if (showConnectionExportWarning) {
        AlertDialog(
            onDismissRequest = { showConnectionExportWarning = false },
            title = { Text(Localization.t("Export private server connection?")) },
            text = { Text(Localization.t("This file contains the private server token. Store and share it securely, and never place it beside an exported clipboard history.")) },
            confirmButton = {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = {
                        showConnectionExportWarning = false
                        runCatching { ServerConnectionConfig.create(serverUrl, token, serverCaCertPem, serverCaHost) }
                            .onSuccess { content ->
                                pendingConnectionExport = content
                                launchTrustedExternalActivity {
                                    exportServerConnection.launch("Paxclip Server.clpconf")
                                }
                            }
                            .onFailure { error ->
                                status = error.message ?: Localization.t("Could not prepare the server connection file.")
                                announce(view, status)
                            }
                    }) { Text(Localization.t("Save to Files")) }
                    TextButton(onClick = {
                        showConnectionExportWarning = false
                        runCatching { ServerConnectionConfig.create(serverUrl, token, serverCaCertPem, serverCaHost) }
                            .onSuccess { content ->
                                launchTrustedExternalActivity {
                                    shareServerConnection(context, content)
                                }
                            }
                            .onFailure { error ->
                                status = error.message ?: Localization.t("Could not prepare the server connection file.")
                                announce(view, status)
                            }
                    }) { Text(Localization.t("Share")) }
                }
            },
            dismissButton = {
                TextButton(onClick = { showConnectionExportWarning = false }) { Text(Localization.t("Cancel")) }
            }
        )
    }
    pendingServerAuthority?.let { authority ->
        AlertDialog(
            onDismissRequest = { pendingServerAuthority = null },
            title = { Text(Localization.t("Import private authority for this server?")) },
            text = {
                Text(
                    Localization.format(
                        "Host: {0}\nSubject: {1}\nExpires: {2}\nSHA-256 fingerprint: {3}\n\nPaxclip will trust this authority only for the displayed server host.",
                        authority.host,
                        authority.subject,
                        DateFormat.getDateInstance(DateFormat.LONG).format(java.util.Date(authority.expiresUnixMs)),
                        authority.fingerprint
                    )
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    serverCaCertPem = authority.pem
                    serverCaHost = authority.host
                    pendingServerAuthority = null
                    status = Localization.format("Private certificate authority imported for {0}. Choose Save to apply it.", authority.host)
                    announce(view, status)
                }) { Text(Localization.t("Import")) }
            },
            dismissButton = {
                TextButton(onClick = { pendingServerAuthority = null }) { Text(Localization.t("Cancel")) }
            }
        )
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        if (showSyncRules) {
            SyncRulesScreen(
                deviceName = deviceName.ifBlank { AndroidSettings.defaultDeviceName() },
                snapshot = syncRules,
                isSaving = isSavingSyncRules,
                status = syncRulesStatus,
                subscribeToAll = syncRulesSubscribeToAll,
                selectedChannelKeys = syncRulesSelection,
                onSubscribeToAllChanged = { syncRulesSubscribeToAll = it },
                onChannelSubscriptionChanged = { key, subscribed ->
                    syncRulesSelection = if (subscribed) {
                        syncRulesSelection + key
                    } else {
                        syncRulesSelection - key
                    }
                },
                onClose = { if (!isSavingSyncRules) showSyncRules = false },
                onSave = saveSyncRules@{
                    if (isSavingSyncRules) return@saveSyncRules
                    val snapshot = syncRules ?: return@saveSyncRules
                    if (snapshot.document == null || snapshot.readOnly) return@saveSyncRules
                    val effectiveDeviceName = deviceName.ifBlank { AndroidSettings.defaultDeviceName() }
                    val requestedChannels = if (syncRulesSubscribeToAll) {
                        null
                    } else {
                        SyncRuleEngine.allChannelKeys(snapshot.document)
                            .filter { syncRulesSelection.contains(it) }
                    }
                    isSavingSyncRules = true
                    syncRulesStatus = Localization.t("Saving sync rules...")
                    announce(view, syncRulesStatus)
                    scope.launch {
                        val result = withContext(Dispatchers.IO) {
                            storageMutex.withLock {
                                runCatching {
                                    val storageClient = createHistoryStorageClient(
                                        context.applicationContext,
                                        storageMode,
                                        serverUrl,
                                        token,
                                        password,
                                        serverCaCertPem,
                                        serverCaHost,
                                        sharedFolderTreeUri
                                    )
                                    historyRepository.saveDeviceSubscription(
                                        client = storageClient,
                                        password = password,
                                        deviceName = effectiveDeviceName,
                                        channels = requestedChannels
                                    )
                                }
                            }
                        }
                        isSavingSyncRules = false
                        result.onSuccess {
                            syncRules = withContext(Dispatchers.IO) {
                                runCatching { historyRepository.syncRulesSnapshot(effectiveDeviceName) }.getOrNull()
                            } ?: syncRules
                            syncRulesStatus = Localization.format("Sync rules saved for {0}.", effectiveDeviceName)
                            announce(view, syncRulesStatus)
                            currentRevision = ""
                            loadHistory(announceResult = false)
                        }.onFailure { error ->
                            syncRulesStatus =
                                Localization.format("Could not save sync rules: {0}", error.message ?: error::class.java.simpleName)
                            announce(view, syncRulesStatus)
                        }
                    }
                }
            )
            return@Column
        }
        if (showConnectionSettings) {
            ConnectionSettingsScreen(
                isSaving = isSavingSettings,
                storageMode = storageMode,
                onStorageModeChanged = { storageMode = it },
                serverUrl = serverUrl,
                onServerUrlChanged = { serverUrl = it },
                token = token,
                onTokenChanged = { token = it },
                serverCaCertPem = serverCaCertPem,
                serverCaHost = serverCaHost,
                onRemoveServerAuthority = {
                    serverCaCertPem = ""
                    serverCaHost = ""
                },
                onPasteToken = {
                    val pasted = cleanServerToken(readClipboardText(context))
                    if (pasted.isNotBlank()) {
                        token = pasted
                        status = Localization.t("Server token pasted.")
                        announce(view, status)
                    } else {
                        status = Localization.t("Clipboard does not contain a server token.")
                        announce(view, status)
                    }
                },
                onImportServerFile = {
                    launchTrustedExternalActivity {
                        importServerConnection.launch(arrayOf("*/*"))
                    }
                },
                onExportServerFile = { showConnectionExportWarning = true },
                onImportServerAuthority = {
                    launchTrustedExternalActivity { importServerAuthority.launch(arrayOf("application/x-x509-ca-cert", "application/pkix-cert", "*/*")) }
                },
                password = password,
                onPasswordChanged = { password = it },
                deviceName = deviceName,
                onDeviceNameChanged = { deviceName = it },
                showPassword = showPassword,
                onShowPasswordChanged = { showPassword = it },
                copyRemoteToClipboard = copyRemoteToClipboard,
                onCopyRemoteToClipboardChanged = { copyRemoteToClipboard = it },
                addClipboardOnLaunch = addClipboardOnLaunch,
                onAddClipboardOnLaunchChanged = { addClipboardOnLaunch = it },
                copyLinkNamesByDefault = copyLinkNamesByDefault,
                onCopyLinkNamesByDefaultChanged = { copyLinkNamesByDefault = it },
                historySort = sortMode,
                onHistorySortChanged = { sortMode = it },
                richTextEnabled = richTextEnabled,
                onRichTextEnabledChanged = {
                    richTextEnabled = it
                    if (!it) richTextImagesEnabled = false
                },
                richTextImagesEnabled = richTextImagesEnabled,
                onRichTextImagesEnabledChanged = { richTextImagesEnabled = it },
                confirmDeletions = confirmDeletions,
                onConfirmDeletionsChanged = { confirmDeletions = it },
                requireAuthentication = requireAuthentication,
                onRequireAuthenticationChanged = { requireAuthentication = it },
                checkForUpdatesAutomatically = checkForUpdatesAutomatically,
                onCheckForUpdatesAutomaticallyChanged = { checkForUpdatesAutomatically = it },
                isCheckingForUpdate = isCheckingForUpdate || isDownloadingUpdate,
                updateStatus = updateStatus,
                onCheckForUpdates = { checkForUpdates(userInitiated = true) },
                playSounds = playSounds,
                onPlaySoundsChanged = { playSounds = it },
                useHaptics = useHaptics,
                onUseHapticsChanged = { useHaptics = it },
                cloudBackupEnabled = cloudBackupEnabled,
                onCloudBackupEnabledChanged = { enabled ->
                    when {
                        !enabled -> cloudBackupEnabled = false
                        password.isBlank() -> {
                            status = Localization.t("Set and save a nonblank history password before enabling cloud backup.")
                            announce(view, status)
                        }
                        cloudBackupTreeUri.isBlank() -> {
                            enableBackupAfterFolderChoice = true
                            launchTrustedExternalActivity {
                                chooseBackupFolder.launch(null)
                            }
                        }
                        else -> cloudBackupEnabled = true
                    }
                },
                cloudBackupLocationName = cloudBackupLocationName,
                onChooseBackupFolder = {
                    enableBackupAfterFolderChoice = false
                    launchTrustedExternalActivity {
                        chooseBackupFolder.launch(null)
                    }
                },
                onRestoreHistoryBackup = {
                    launchTrustedExternalActivity {
                        restoreHistoryBackup.launch(arrayOf("application/octet-stream", "application/gzip", "*/*"))
                    }
                },
                sharedFolderLocationName = sharedFolderLocationName,
                onChooseSharedFolder = {
                    launchTrustedExternalActivity {
                        chooseSharedFolder.launch(null)
                    }
                },
                onOpenSyncRules = { showSyncRules = true },
                onOpenCrossDeviceFiles = {
                    runCatching {
                        launchTrustedExternalActivity {
                            context.startActivity(
                                Intent(context, FileTransferInboxActivity::class.java)
                            )
                        }
                    }.onFailure {
                        status = Localization.t("Could not open cross-device files.")
                        announce(view, status)
                    }
                },
                onOpenTipJar = {
                    runCatching {
                        launchTrustedExternalActivity {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://onj.me/donate")))
                        }
                    }.onFailure {
                        status = Localization.t("Could not open the tip jar.")
                        announce(view, status)
                    }
                },
                onOpenManual = {
                    runCatching {
                        launchTrustedExternalActivity {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://onjlouis.github.io/clipman/manual.html")))
                        }
                    }.onFailure {
                        status = Localization.t("Could not open the Paxclip manual.")
                        announce(view, status)
                    }
                },
                onCancel = { if (!isSavingSettings) discardSettingsChanges() },
                onSave = saveSettings@{
                    if (isSavingSettings) return@saveSettings
                    if (storageMode.isSynchronized() && password.isBlank()) {
                        status = Localization.t("Synchronized history requires a unique history password. Enter one before saving.")
                        announce(view, status)
                        return@saveSettings
                    }
                    if (storageMode == MobileStorageMode.SharedFolder && sharedFolderTreeUri.isBlank()) {
                        status = Localization.t("Choose a shared folder before saving.")
                        announce(view, status)
                        return@saveSettings
                    }
                    if (serverCaCertPem.isNotBlank()) {
                        val authority = runCatching { ServerConnectionConfig.parseAuthority(serverCaCertPem, serverUrl) }.getOrElse { error ->
                            status = Localization.format("The server address does not match the private certificate authority: {0}", error.message ?: error::class.java.simpleName)
                            announce(view, status)
                            return@saveSettings
                        }
                        if (authority == null || (serverCaHost.isNotBlank() && !authority.host.equals(serverCaHost, ignoreCase = true))) {
                            status = Localization.t("The server address does not match the private certificate authority. Remove the authority or restore the matching HTTPS address before saving.")
                            announce(view, status)
                            return@saveSettings
                        }
                        serverCaCertPem = authority.pem
                        serverCaHost = authority.host
                    }
                    if (cloudBackupEnabled && (password.isBlank() || cloudBackupTreeUri.isBlank())) {
                        status = Localization.t("Cloud backup requires a nonblank history password and a selected backup folder.")
                        announce(view, status)
                        return@saveSettings
                    }
                    val savedSettings = MobileSettingsSnapshot(
                        storageMode = storageMode,
                        serverUrl = serverUrl,
                        token = token,
                        serverCaCertPem = serverCaCertPem,
                        serverCaHost = serverCaHost,
                        password = password,
                        deviceName = deviceName,
                        copyRemoteToClipboard = copyRemoteToClipboard,
                        addClipboardOnLaunch = addClipboardOnLaunch,
                        copyLinkNamesByDefault = copyLinkNamesByDefault,
                        historySort = sortMode,
                        richTextEnabled = richTextEnabled,
                        richTextImagesEnabled = richTextEnabled && richTextImagesEnabled,
                        confirmDeletions = confirmDeletions,
                        requireAuthentication = requireAuthentication,
                        checkForUpdatesAutomatically = checkForUpdatesAutomatically,
                        playSounds = playSounds,
                        useHaptics = useHaptics,
                        cloudBackupEnabled = cloudBackupEnabled,
                        cloudBackupTreeUri = cloudBackupTreeUri,
                        cloudBackupLocationName = cloudBackupLocationName,
                        sharedFolderTreeUri = sharedFolderTreeUri,
                        sharedFolderLocationName = sharedFolderLocationName
                    )
                    isSavingSettings = true
                    loadGeneration += 1
                    changeGeneration += 1
                    isLoadingHistory = false
                    val oldPassword = settings.historyPassword
                    val oldBackupTreeUri = settings.cloudBackupTreeUri
                    val oldSharedFolderTreeUri = settings.sharedFolderTreeUri
                    val newPassword = savedSettings.password
                    val databaseSnapshot = database
                    val historyWasLoaded = hasLoadedHistory
                    scope.launch {
                        val cacheResult = withContext(Dispatchers.IO) {
                            storageMutex.withLock {
                                runCatching {
                                    val toSave = if (historyWasLoaded) {
                                        databaseSnapshot
                                    } else {
                                        historyRepository.loadCachedView(
                                            oldPassword,
                                            savedSettings.deviceName.ifBlank { AndroidSettings.defaultDeviceName() }
                                        )
                                    }
                                    if (toSave != null) {
                                        historyRepository.saveLocal(
                                            toSave,
                                            newPassword,
                                            backupOptions(savedSettings.cloudBackupEnabled, savedSettings.cloudBackupTreeUri)
                                        )
                                    } else null
                                }
                            }
                        }
                        cacheResult.onSuccess { backupError ->
                            storageMode = savedSettings.storageMode
                            serverUrl = savedSettings.serverUrl
                            token = savedSettings.token
                            serverCaCertPem = savedSettings.serverCaCertPem
                            serverCaHost = savedSettings.serverCaHost
                            password = savedSettings.password
                            deviceName = savedSettings.deviceName
                            copyRemoteToClipboard = savedSettings.copyRemoteToClipboard
                            addClipboardOnLaunch = savedSettings.addClipboardOnLaunch
                            copyLinkNamesByDefault = savedSettings.copyLinkNamesByDefault
                            sortMode = savedSettings.historySort
                            richTextEnabled = savedSettings.richTextEnabled
                            richTextImagesEnabled = savedSettings.richTextImagesEnabled
                            requireAuthentication = savedSettings.requireAuthentication
                            checkForUpdatesAutomatically = savedSettings.checkForUpdatesAutomatically
                            playSounds = savedSettings.playSounds
                            useHaptics = savedSettings.useHaptics
                            cloudBackupEnabled = savedSettings.cloudBackupEnabled
                            cloudBackupTreeUri = savedSettings.cloudBackupTreeUri
                            cloudBackupLocationName = savedSettings.cloudBackupLocationName
                            sharedFolderTreeUri = savedSettings.sharedFolderTreeUri
                            sharedFolderLocationName = savedSettings.sharedFolderLocationName
                            saveSettings(savedSettings)
                            val retainedUris = setOf(
                                savedSettings.cloudBackupTreeUri,
                                savedSettings.sharedFolderTreeUri
                            )
                            releaseFolderPermissionIfUnused(oldBackupTreeUri, retainedUris)
                            releaseFolderPermissionIfUnused(oldSharedFolderTreeUri, retainedUris)
                            isSavingSettings = false
                            showConnectionSettings = false
                            currentRevision = ""
                            loadHistory()
                            if (backupError != null) {
                                status = Localization.format("Settings saved, but cloud backup failed: {0}", backupError)
                                announce(view, status)
                            }
                        }
                        cacheResult.onFailure { error ->
                            isSavingSettings = false
                            status = Localization.format("Could not save settings: {0}", error.message ?: error::class.java.simpleName)
                            announce(view, status)
                        }
                    }
                }
            )
            return@Column
        }
        Text(
            text = "Paxclip",
            style = MaterialTheme.typography.headlineMedium,
            modifier = Modifier.semantics { heading() }
        )
        HistoryToolbar(
            entriesShown = visibleEntries.size,
            filterLabel = if (historyFilterKind == HistoryFilterKind.Device) {
                Localization.format("Device {0}", deviceFilter.ifBlank { Localization.t("All") })
            } else {
                groupFilter.ifBlank { Localization.t("All") }
            },
            onAddClipboard = { addCurrentClipboardText() },
            onQuickClip = { beginQuickClip() },
            onMore = {
                historyMoreSections = visibleSections.filter { it != section }
                showingHistoryMoreActions = true
            },
            onGroup = { showGroupPicker = true },
            onTop = { scope.launch { selectedListState.animateScrollToItem(0) } }
        )
        OutlinedTextField(
            value = search,
            onValueChange = { search = it },
            label = { Text(Localization.t("Search history")) },
            singleLine = true,
            modifier = Modifier.fillMaxWidth()
        )
        HorizontalPager(
            state = pagerState,
            modifier = Modifier.weight(1f)
        ) { page ->
            val pageSection = visibleSections[page]
            val pageEntries = filteredAndSortedEntries(
                entries = entries.filter { entryBelongsToSection(it, pageSection, richTextEnabled) },
                search = search,
                sortMode = sortMode,
                filterKind = historyFilterKind,
                groupFilter = groupFilter,
                deviceFilter = deviceFilter
            )
            LazyColumn(
                state = when (pageSection) {
                    HistorySection.Text -> textListState
                    HistorySection.RichText -> richTextListState
                    HistorySection.Links -> linksListState
                },
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxSize()
                    .semantics {
                        paneTitle = Localization.format("{0} clipboard history", pageSection.label)
                    }
            ) {
                items(
                    count = pageEntries.size,
                    key = { index -> pageEntries[index].Id.ifBlank { pageEntries[index].Text.hashCode().toString() } }
                ) { index ->
                    val entry = pageEntries[index]
                    ClipEntryCard(
                        entry = entry,
                        index = index,
                        total = pageEntries.size,
                        copyLinkNamesByDefault = copyLinkNamesByDefault,
                        onCopy = {
                            copyEntryToClipboard(entry)
                        },
                        onCopyLink = { copyEntryToClipboard(entry, includeLinkName = false) },
                        onCopyNameAndLink = { copyEntryToClipboard(entry, includeLinkName = true) },
                        onView = { viewingEntry = entry },
                        onOpenLink = { link -> openLink(context, link) },
                        onEdit = { editingEntry = entry },
                        onUseWebsiteTitle = { offerWebsiteTitle(entry) },
                        onSaveImageToPhotos = { image ->
                            val request = entry to image
                            val needsPermission = Build.VERSION.SDK_INT <= Build.VERSION_CODES.P &&
                                ContextCompat.checkSelfPermission(context, Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                                PackageManager.PERMISSION_GRANTED
                            if (needsPermission) {
                                pendingLegacyPhotoSave = request
                                legacyPhotoPermission.launch(Manifest.permission.WRITE_EXTERNAL_STORAGE)
                            } else {
                                approvedPhotoSave = request
                            }
                        },
                        onShareImage = { image ->
                            scope.launch {
                                runCatching {
                                    withContext(Dispatchers.IO) {
                                        AndroidImageEntryActions.createShareChooser(
                                            context.applicationContext,
                                            image,
                                            entry.SourceMachine,
                                            entry.CreatedUnixMs
                                        )
                                    }
                                }.onSuccess { chooser ->
                                    runCatching {
                                        launchTrustedExternalActivity { context.startActivity(chooser) }
                                    }.onSuccess {
                                        reportImageAction(Localization.t("Image share sheet opened."), true)
                                    }.onFailure { error ->
                                        reportImageAction(Localization.format("Could not open the image share sheet: {0}", error.message ?: error::class.java.simpleName), false)
                                    }
                                }.onFailure { error ->
                                    reportImageAction(Localization.format("Could not share image: {0}", error.message ?: error::class.java.simpleName), false)
                                }
                            }
                        },
                        onTogglePinned = {
                            saveDatabaseChange(if (entry.Pinned) Localization.t("Unpinning entry") else Localization.t("Pinning entry")) { database ->
                                SyncConflictResolver.togglePinned(database, entry.Id)
                            }
                        },
                        onDelete = {
                            if (confirmDeletions) {
                                deleteCandidate = entry
                            } else {
                                saveDatabaseChange(Localization.t("Deleting entry")) { database ->
                                    SyncConflictResolver.deleteEntry(database, entry.Id)
                                }
                            }
                        }
                    )
                }
            }
        }
        HistoryStatusBar(
            status = historyStatusText(visibleEntries.size, section.label, status),
            onGoToBottom = {
                scope.launch {
                    if (visibleEntries.isNotEmpty()) {
                        selectedListState.animateScrollToItem(visibleEntries.lastIndex)
                    }
                }
            },
            onNextSort = { applyHistorySort(nextSortMode(sortMode)) },
            onSetSort = ::applyHistorySort
        )
    }
}

@Composable
@OptIn(ExperimentalFoundationApi::class)
private fun HistoryStatusBar(
    status: String,
    onGoToBottom: () -> Unit,
    onNextSort: () -> Unit,
    onSetSort: (HistorySort) -> Unit
) {
    val sortActions = HistorySort.entries.map { mode ->
        CustomAccessibilityAction(mode.accessibilityActionLabel) {
            onSetSort(mode)
            true
        }
    }
    Text(
        text = status,
        style = MaterialTheme.typography.bodySmall,
        textAlign = TextAlign.Start,
        modifier = Modifier
            .fillMaxWidth()
            .combinedClickable(
                role = Role.Button,
                onClickLabel = Localization.t("Go to bottom of history"),
                onLongClickLabel = Localization.t("Use next sort order"),
                onClick = onGoToBottom,
                onLongClick = onNextSort
            )
            .semantics {
                liveRegion = LiveRegionMode.Polite
                customActions = sortActions
            }
            .padding(vertical = 12.dp)
    )
}

@Composable
private fun ViewEntryDialog(
    entry: ClipEntry,
    links: List<String>,
    onDismiss: () -> Unit,
    onCopy: () -> Unit,
    onCopyLink: () -> Unit,
    onCopyNameAndLink: () -> Unit,
    copyLinkNamesByDefault: Boolean,
    onOpenLink: (String) -> Unit,
    onEdit: () -> Unit,
    onUseWebsiteTitle: () -> Unit
) {
    val linkActions = links.mapIndexed { index, link ->
        CustomAccessibilityAction(Localization.format("Open {0}", link)) {
            onOpenLink(link)
            true
        }
    }
    val embeddedImage = remember(entry.RichText) { EmbeddedImageRichText.parse(entry.RichText) }
    val previewBitmap = remember(embeddedImage) { embeddedImage?.let(AndroidImageClipboard::decodePreview) }
    var showingLargeImage by remember(entry.Id) { mutableStateOf(false) }
    if (showingLargeImage && embeddedImage != null && previewBitmap != null) {
        Dialog(
            onDismissRequest = { showingLargeImage = false },
            properties = DialogProperties(usePlatformDefaultWidth = false)
        ) {
            Surface(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
                Column {
                    TextButton(onClick = { showingLargeImage = false }) { Text(Localization.t("Close image preview")) }
                    Image(
                        bitmap = previewBitmap.asImageBitmap(),
                        contentDescription = embeddedImage.altText,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxWidth().weight(1f)
                    )
                }
            }
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(Localization.t("View Entry")) },
        text = {
            Column(
                modifier = Modifier
                    .verticalScroll(rememberScrollState())
                    .semantics {
                        if (linkActions.isNotEmpty()) {
                            customActions = linkActions
                        }
                    },
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (embeddedImage != null && previewBitmap != null) {
                    Text(
                        text = Localization.t("Image preview"),
                        style = MaterialTheme.typography.titleSmall,
                        modifier = Modifier.semantics { heading() }
                    )
                    Image(
                        bitmap = previewBitmap.asImageBitmap(),
                        contentDescription = embeddedImage.altText,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(max = 320.dp)
                            .clickable(onClickLabel = Localization.t("View larger image")) { showingLargeImage = true }
                    )
                }
                Text(
                    text = Localization.t("Clipboard text"),
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.semantics { heading() }
                )
                textReviewLines(entry.Text).forEach { line ->
                    Text(line, modifier = Modifier.fillMaxWidth())
                }
                if (links.isNotEmpty()) {
                    Text(
                        text = if (links.size == 1) Localization.t("Link") else Localization.t("Links"),
                        style = MaterialTheme.typography.titleSmall,
                        modifier = Modifier.semantics { heading() }
                    )
                    links.forEachIndexed { index, link ->
                        TextButton(
                            modifier = Modifier.fillMaxWidth(),
                            onClick = { onOpenLink(link) }
                        ) {
                            Text(link)
                        }
                    }
                }
                Text(
                    text = Localization.t("Details"),
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.semantics { heading() }
                )
                entryMetadataLines(entry, links.size).forEach { line ->
                    Text(line, style = MaterialTheme.typography.bodySmall)
                }
            }
        },
        confirmButton = {
            Column(horizontalAlignment = Alignment.End) {
                val isStandaloneLink = LinkPresentation.isStandaloneLink(entry.Text)
                val hasNamedLink = isStandaloneLink && entry.Name.isNotBlank()
                if (!isStandaloneLink) {
                    TextButton(onClick = onCopy) { Text(Localization.t("Copy")) }
                }
                if (hasNamedLink && copyLinkNamesByDefault) {
                    TextButton(onClick = onCopyLink) { Text(Localization.t("Copy Link")) }
                }
                if (hasNamedLink && !copyLinkNamesByDefault) {
                    TextButton(onClick = onCopyNameAndLink) { Text(Localization.t("Copy Name and Link")) }
                }
                TextButton(onClick = onEdit) { Text(Localization.t("Edit")) }
                if (entry.Name.isBlank() && LinkPresentation.isFetchableHttpUrl(entry.Text)) {
                    TextButton(onClick = onUseWebsiteTitle) { Text(Localization.t("Use Website Title as Name")) }
                }
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(Localization.t("Close")) }
        }
    )
}

@Composable
private fun ConfirmDeleteDialog(
    entry: ClipEntry,
    onDismiss: () -> Unit,
    onDelete: () -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(Localization.t("Delete Entry")) },
        text = { Text(Localization.format("Delete this Paxclip entry?\n\n{0}", historyRowPreview(entry).text)) },
        confirmButton = {
            TextButton(onClick = onDelete) { Text(Localization.t("Delete")) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(Localization.t("Cancel")) }
        }
    )
}

@Composable
private fun GroupPickerDialog(
    groups: List<String>,
    devices: List<String>,
    selectedKind: HistoryFilterKind,
    selectedGroup: String,
    selectedDevice: String,
    onDismiss: () -> Unit,
    onSelect: (HistoryFilterKind, String) -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(Localization.t("Filter History")) },
        text = {
            LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                item {
                    Button(
                        modifier = Modifier.fillMaxWidth(),
                        onClick = { onSelect(HistoryFilterKind.Group, "") }
                    ) {
                        Text(if (selectedKind == HistoryFilterKind.Group && selectedGroup.isBlank()) Localization.t("All entries, selected") else Localization.t("All entries"))
                    }
                }
                if (groups.isNotEmpty()) {
                    item { Text(Localization.t("Groups"), style = MaterialTheme.typography.titleSmall) }
                }
                items(groups) { group ->
                    Button(
                        modifier = Modifier.fillMaxWidth(),
                        onClick = { onSelect(HistoryFilterKind.Group, group) }
                    ) {
                        Text(if (selectedKind == HistoryFilterKind.Group && group.equals(selectedGroup, ignoreCase = true)) Localization.format("{0}, selected", group) else group)
                    }
                }
                if (devices.isNotEmpty()) {
                    item { Text(Localization.t("Devices"), style = MaterialTheme.typography.titleSmall) }
                }
                items(devices) { device ->
                    Button(
                        modifier = Modifier.fillMaxWidth(),
                        onClick = { onSelect(HistoryFilterKind.Device, device) }
                    ) {
                        Text(if (selectedKind == HistoryFilterKind.Device && device.equals(selectedDevice, ignoreCase = true)) Localization.format("{0}, selected", device) else device)
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(Localization.t("Cancel")) }
        }
    )
}

@Composable
private fun HistoryToolbar(
    entriesShown: Int,
    filterLabel: String,
    onAddClipboard: () -> Unit,
    onQuickClip: () -> Unit,
    onMore: () -> Unit,
    onGroup: () -> Unit,
    onTop: () -> Unit
) {
    Column(modifier = Modifier.fillMaxWidth()) {
        Row(modifier = Modifier.fillMaxWidth()) {
            TextButton(
                modifier = Modifier.weight(1f),
                onClick = onAddClipboard
            ) {
                Text(Localization.t("Paste"))
            }
            TextButton(
                modifier = Modifier.weight(1f),
                onClick = onQuickClip
            ) {
                Text(Localization.t("Quick Clip"))
            }
            TextButton(
                modifier = Modifier.weight(1f),
                onClick = onMore
            ) {
                Text(Localization.t("More"))
            }
        }
        Row(modifier = Modifier.fillMaxWidth()) {
            TextButton(
                modifier = Modifier
                    .weight(1f)
                    .semantics { contentDescription = Localization.format("Filter history, current filter {0}", filterLabel) },
                onClick = onGroup
            ) {
                Text(Localization.format("Filter: {0}", filterLabel))
            }
            TextButton(
                modifier = Modifier.weight(1f),
                onClick = onTop,
                enabled = entriesShown > 0
            ) {
                Text(Localization.t("Top"))
            }
        }
    }
}

internal fun historyStatusText(entriesShown: Int, sectionLabel: String, status: String): String {
    val label = sectionLabel.trim()
    val normalized = label.lowercase()
    val count = when {
        normalized == "rich text" || label == Localization.t("Rich Text") ->
            Localization.format(if (entriesShown == 1) "{0} rich text entry." else "{0} rich text entries.", entriesShown)
        normalized == "links" || label == Localization.t("Links") ->
            Localization.format(if (entriesShown == 1) "{0} link entry." else "{0} links entries.", entriesShown)
        else ->
            Localization.format(if (entriesShown == 1) "{0} {1} entry." else "{0} {1} entries.", entriesShown, normalized)
    }
    val detail = status.trim()
    return if (detail.isEmpty()) count else Localization.format("{0} {1}", count, detail)
}

@Composable
private fun ConnectionSettingsScreen(
    isSaving: Boolean,
    storageMode: MobileStorageMode,
    onStorageModeChanged: (MobileStorageMode) -> Unit,
    serverUrl: String,
    onServerUrlChanged: (String) -> Unit,
    token: String,
    onTokenChanged: (String) -> Unit,
    serverCaCertPem: String,
    serverCaHost: String,
    onRemoveServerAuthority: () -> Unit,
    onPasteToken: () -> Unit,
    onImportServerFile: () -> Unit,
    onExportServerFile: () -> Unit,
    onImportServerAuthority: () -> Unit,
    password: String,
    onPasswordChanged: (String) -> Unit,
    deviceName: String,
    onDeviceNameChanged: (String) -> Unit,
    showPassword: Boolean,
    onShowPasswordChanged: (Boolean) -> Unit,
    copyRemoteToClipboard: Boolean,
    onCopyRemoteToClipboardChanged: (Boolean) -> Unit,
    addClipboardOnLaunch: Boolean,
    onAddClipboardOnLaunchChanged: (Boolean) -> Unit,
    copyLinkNamesByDefault: Boolean,
    onCopyLinkNamesByDefaultChanged: (Boolean) -> Unit,
    historySort: HistorySort,
    onHistorySortChanged: (HistorySort) -> Unit,
    richTextEnabled: Boolean,
    onRichTextEnabledChanged: (Boolean) -> Unit,
    richTextImagesEnabled: Boolean,
    onRichTextImagesEnabledChanged: (Boolean) -> Unit,
    confirmDeletions: Boolean,
    onConfirmDeletionsChanged: (Boolean) -> Unit,
    requireAuthentication: Boolean,
    onRequireAuthenticationChanged: (Boolean) -> Unit,
    checkForUpdatesAutomatically: Boolean,
    onCheckForUpdatesAutomaticallyChanged: (Boolean) -> Unit,
    isCheckingForUpdate: Boolean,
    updateStatus: String,
    onCheckForUpdates: () -> Unit,
    playSounds: Boolean,
    onPlaySoundsChanged: (Boolean) -> Unit,
    useHaptics: Boolean,
    onUseHapticsChanged: (Boolean) -> Unit,
    cloudBackupEnabled: Boolean,
    onCloudBackupEnabledChanged: (Boolean) -> Unit,
    cloudBackupLocationName: String,
    onChooseBackupFolder: () -> Unit,
    onRestoreHistoryBackup: () -> Unit,
    sharedFolderLocationName: String,
    onChooseSharedFolder: () -> Unit,
    onOpenSyncRules: () -> Unit,
    onOpenCrossDeviceFiles: () -> Unit,
    onOpenTipJar: () -> Unit,
    onOpenManual: () -> Unit,
    onCancel: () -> Unit,
    onSave: () -> Unit
) {
    var showServerConnection by remember {
        mutableStateOf(serverUrl.isBlank() || token.isBlank())
    }

    Column(
        modifier = Modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Kept outside the scrolling content so Save stays on screen and reachable while editing.
        SettingsHeader(isSaving = isSaving, onCancel = onCancel, onSave = onSave)
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = Localization.t("Device"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            OutlinedTextField(
                value = deviceName,
                onValueChange = onDeviceNameChanged,
                label = { Text(Localization.t("Device name")) },
                singleLine = true,
                enabled = !isSaving,
                modifier = Modifier.fillMaxWidth()
            )
            TextButton(
                onClick = { onHistorySortChanged(nextSortMode(historySort)) },
                enabled = !isSaving,
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(Localization.format("History sort order: {0}", historySort.label))
            }
            Text(
                text = Localization.t("History storage"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            StorageModeSelector(
                storageMode = storageMode,
                enabled = !isSaving,
                onStorageModeChanged = onStorageModeChanged,
            )
            Text(
                text = when (storageMode) {
                    MobileStorageMode.Local ->
                        Localization.t("History is stored privately on this phone. Your synchronized-storage details remain saved for later.")
                    MobileStorageMode.Server ->
                        Localization.t("History is cached on this phone and merged with Paxclip Server. Offline changes retry automatically.")
                    MobileStorageMode.SharedFolder ->
                        Localization.t("History is cached on this phone and merged through a folder provided by Android. Offline changes retry automatically.")
                },
                style = MaterialTheme.typography.bodySmall
            )
            if (storageMode == MobileStorageMode.SharedFolder) {
                Text(
                    text = Localization.t("Shared folder"),
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.semantics { heading() }
                )
                Text(
                    text = if (sharedFolderLocationName.isBlank()) {
                        Localization.t("Shared folder: Not selected")
                    } else {
                        Localization.format("Shared folder: {0}", sharedFolderLocationName)
                    },
                    style = MaterialTheme.typography.bodySmall
                )
                TextButton(onClick = onChooseSharedFolder, enabled = !isSaving) {
                    Text(if (sharedFolderLocationName.isBlank()) Localization.t("Choose shared folder") else Localization.t("Change shared folder"))
                }
                Text(
                    text = Localization.t("Paxclip uses Android's folder picker. A location can be on this device or in a storage provider that offers persistent read and write access. Use the same folder and history password on each device."),
                    style = MaterialTheme.typography.bodySmall
                )
            }
            Text(
                text = Localization.t("History password"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            OutlinedTextField(
                value = password,
                onValueChange = onPasswordChanged,
                label = { Text(Localization.t("History password")) },
                singleLine = true,
                enabled = !isSaving,
                visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                modifier = Modifier.fillMaxWidth()
            )
            SettingCheckboxRow(
                checked = showPassword,
                onCheckedChange = onShowPasswordChanged,
                label = Localization.t("Show password"),
                enabled = !isSaving
            )
            Text(
                text = Localization.t("Sync rules"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            TextButton(
                onClick = onOpenSyncRules,
                enabled = !isSaving && storageMode.isSynchronized(),
                modifier = Modifier.clearAndSetSemantics {
                    contentDescription = Localization.t("Open sync rules")
                    role = Role.Button
                    if (isSaving || !storageMode.isSynchronized()) {
                        disabled()
                    } else {
                        onClick(label = Localization.t("Open sync rules")) {
                            onOpenSyncRules()
                            true
                        }
                    }
                }
            ) {
                Text(Localization.t("Sync rules and channels"), modifier = Modifier.clearAndSetSemantics { })
            }
            Text(
                text = Localization.t("Sync rules split history into channels and decide which of them this device downloads."),
                style = MaterialTheme.typography.bodySmall
            )
            Text(
                text = Localization.t("Cross-device files"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            TextButton(
                onClick = onOpenCrossDeviceFiles,
                modifier = Modifier.clearAndSetSemantics {
                    contentDescription = Localization.t("Open cross-device files")
                    role = Role.Button
                    onClick(label = Localization.t("Open cross-device files")) {
                        onOpenCrossDeviceFiles()
                        true
                    }
                }
            ) {
                Text(Localization.t("Cross-device files"), modifier = Modifier.clearAndSetSemantics { })
            }
            Text(
                text = Localization.t("Files another Paxclip device announced on this Wi-Fi. Paxclip finds nearby devices itself; a download only starts when you tap it, and nothing is pasted until you ask."),
                style = MaterialTheme.typography.bodySmall
            )
            Text(
                text = Localization.t("History backup"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            SettingCheckboxRow(
                checked = cloudBackupEnabled,
                onCheckedChange = onCloudBackupEnabledChanged,
                label = Localization.t("Back up encrypted history automatically"),
                enabled = !isSaving
            )
            Text(
                text = if (cloudBackupLocationName.isBlank()) {
                    Localization.t("Backup folder: Not selected")
                } else {
                    Localization.format("Backup folder: {0}", cloudBackupLocationName)
                },
                style = MaterialTheme.typography.bodySmall
            )
            TextButton(onClick = onChooseBackupFolder, enabled = !isSaving) {
                Text(if (cloudBackupLocationName.isBlank()) Localization.t("Choose backup folder") else Localization.t("Change backup folder"))
            }
            TextButton(onClick = onRestoreHistoryBackup, enabled = !isSaving) {
                Text(Localization.t("Restore and merge history backup"))
            }
            Text(
                text = Localization.t("Paxclip writes clipvault-history.clipdb through Android's folder picker. A nonblank history password is required, and restore merges entries instead of replacing your current history. Server tokens and passwords are never included."),
                style = MaterialTheme.typography.bodySmall
            )
            SettingCheckboxRow(
                checked = playSounds,
                onCheckedChange = onPlaySoundsChanged,
                label = Localization.t("Play sounds"),
                enabled = !isSaving
            )
            SettingCheckboxRow(
                checked = useHaptics,
                onCheckedChange = onUseHapticsChanged,
                label = Localization.t("Use haptic feedback"),
                enabled = !isSaving
            )
            SettingCheckboxRow(
                checked = copyRemoteToClipboard,
                onCheckedChange = onCopyRemoteToClipboardChanged,
                label = Localization.t("Copy remote additions to Android clipboard"),
                enabled = !isSaving
            )
            SettingCheckboxRow(
                checked = addClipboardOnLaunch,
                onCheckedChange = onAddClipboardOnLaunchChanged,
                label = Localization.t("Add current clipboard to history on launch"),
                enabled = !isSaving
            )
            SettingCheckboxRow(
                checked = copyLinkNamesByDefault,
                onCheckedChange = onCopyLinkNamesByDefaultChanged,
                label = Localization.t("Copy link names by default"),
                enabled = !isSaving
            )
            Text(
                Localization.t("When a link has a name, ordinary copy puts the name on the first line and the link on the second. The opposite copy format remains available as a separate action."),
                style = MaterialTheme.typography.bodySmall
            )
            SettingCheckboxRow(
                checked = richTextEnabled,
                onCheckedChange = onRichTextEnabledChanged,
                label = Localization.t("Preserve copied formatting and show Rich Text history"),
                enabled = !isSaving
            )
            SettingCheckboxRow(
                checked = richTextImagesEnabled,
                onCheckedChange = onRichTextImagesEnabledChanged,
                label = Localization.t("Include images in Rich Text history"),
                enabled = !isSaving && richTextEnabled
            )
            Text(
                text = Localization.t("Retained image metadata may contain camera or location information and follows your clipboard history encryption and sync choices."),
                style = MaterialTheme.typography.bodySmall
            )
            SettingCheckboxRow(
                checked = confirmDeletions,
                onCheckedChange = onConfirmDeletionsChanged,
                label = Localization.t("Confirm before deleting entries"),
                enabled = !isSaving
            )
            SettingCheckboxRow(
                checked = requireAuthentication,
                onCheckedChange = onRequireAuthenticationChanged,
                label = Localization.t("Require biometric or device authentication"),
                enabled = !isSaving
            )
            Text(
                text = Localization.t("Updates"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            SettingCheckboxRow(
                checked = checkForUpdatesAutomatically,
                onCheckedChange = onCheckForUpdatesAutomaticallyChanged,
                label = Localization.t("Check for updates automatically"),
                enabled = !isSaving
            )
            TextButton(onClick = onCheckForUpdates, enabled = !isSaving && !isCheckingForUpdate) {
                Text(if (isCheckingForUpdate) Localization.t("Checking") else Localization.t("Check Now"))
            }
            if (updateStatus.isNotBlank()) {
                Text(updateStatus, style = MaterialTheme.typography.bodySmall)
            }
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text(
                        text = Localization.t("Server connection"),
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.semantics { heading() }
                    )
                    Text(
                        text = if (serverUrl.isBlank() || token.isBlank()) {
                            Localization.t("Server connection needs setup.")
                        } else {
                            Localization.t("Server connection is configured.")
                        },
                        style = MaterialTheme.typography.bodyMedium
                    )
                    TextButton(onClick = { showServerConnection = !showServerConnection }, enabled = !isSaving) {
                        Text(if (showServerConnection) Localization.t("Hide server connection") else Localization.t("Show server connection"))
                    }
                    TextButton(onClick = onImportServerFile, enabled = !isSaving) {
                        Text(Localization.t("Import server connection file"))
                    }
                    TextButton(onClick = onExportServerFile, enabled = !isSaving) {
                        Text(Localization.t("Export server connection file"))
                    }
                    TextButton(onClick = onImportServerAuthority, enabled = !isSaving) {
                        Text(Localization.t("Import private authority"))
                    }
                    val authority = remember(serverCaCertPem, serverUrl) {
                        runCatching { ServerConnectionConfig.parseAuthority(serverCaCertPem, serverUrl) }.getOrNull()
                    }
                    if (authority == null) {
                        Text(Localization.t("Private certificate authority: Not configured"), style = MaterialTheme.typography.bodySmall)
                    } else {
                        Text(
                            Localization.format("Private certificate authority for {0}. Subject: {1}. Expires: {2}.", authority.host, authority.subject, java.text.DateFormat.getDateInstance(java.text.DateFormat.LONG).format(java.util.Date(authority.expiresUnixMs))),
                            style = MaterialTheme.typography.bodySmall
                        )
                        Text(Localization.format("Authority SHA-256 fingerprint: {0}", authority.fingerprint), style = MaterialTheme.typography.bodySmall)
                        TextButton(onClick = onRemoveServerAuthority, enabled = !isSaving) {
                            Text(Localization.t("Remove private authority"))
                        }
                    }
                    if (showServerConnection) {
                        OutlinedTextField(
                            value = serverUrl,
                            onValueChange = onServerUrlChanged,
                            label = { Text(Localization.t("Server address")) },
                            singleLine = true,
                            enabled = !isSaving,
                            modifier = Modifier.fillMaxWidth()
                        )
                        OutlinedTextField(
                            value = token,
                            onValueChange = onTokenChanged,
                            label = { Text(Localization.t("Server token")) },
                            singleLine = true,
                            enabled = !isSaving && storageMode == MobileStorageMode.Server,
                            visualTransformation = PasswordVisualTransformation(),
                            modifier = Modifier.fillMaxWidth()
                        )
                        TextButton(
                            onClick = onPasteToken,
                            enabled = !isSaving && storageMode == MobileStorageMode.Server
                        ) {
                            Text(Localization.t("Paste token from clipboard"))
                        }
                    }
                }
            }
            Text(
                text = Localization.t("Help"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            TextButton(onClick = onOpenManual, enabled = !isSaving) { Text(Localization.t("Open Manual")) }
            Text(
                text = Localization.t("Build information"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            Text(Localization.format("Version: {0}", BuildConfig.VERSION_NAME))
            Text(Localization.format("Build: {0}", BuildConfig.CLIPMAN_BUILD_STAMP_UTC_MS))
            Text(Localization.format("Built: {0}", formatBuildStamp(BuildConfig.CLIPMAN_BUILD_STAMP_UTC_MS)))
            Text(
                text = Localization.t("Support Paxclip"),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            TextButton(onClick = onOpenTipJar, enabled = !isSaving) { Text(Localization.t("Open Tip Jar")) }
            Text(Localization.t("Tips are optional and do not unlock features."), style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
internal fun StorageModeSelector(
    storageMode: MobileStorageMode,
    enabled: Boolean,
    onStorageModeChanged: (MobileStorageMode) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .selectableGroup(),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        MobileStorageMode.entries.forEach { mode ->
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .selectable(
                        selected = storageMode == mode,
                        enabled = enabled,
                        role = Role.RadioButton,
                        onClick = { onStorageModeChanged(mode) },
                    ),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RadioButton(
                    selected = storageMode == mode,
                    onClick = null,
                    enabled = enabled,
                )
                Text(mode.label)
            }
        }
    }
}

private fun formatBuildStamp(value: String): String {
    val milliseconds = value.toLongOrNull() ?: return Localization.t("Unknown")
    return SimpleDateFormat("yyyy-MM-dd HH:mm:ss 'UTC'", Locale.US).apply {
        timeZone = TimeZone.getTimeZone("UTC")
    }.format(Date(milliseconds))
}

@Composable
internal fun SettingCheckboxRow(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    label: String,
    enabled: Boolean = true,
    accessibilityLabel: String = ""
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {
                if (accessibilityLabel.isNotBlank()) contentDescription = accessibilityLabel
                if (!enabled) disabled()
            }
            .toggleable(
                value = checked,
                enabled = enabled,
                role = Role.Checkbox,
                onValueChange = onCheckedChange
            )
            .padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Checkbox(
            checked = checked,
            onCheckedChange = null,
            enabled = enabled,
            modifier = Modifier.clearAndSetSemantics {}
        )
        // With an explicit accessibility label the visible text is cleared, so
        // TalkBack announces the label once instead of label plus description.
        Text(
            text = label,
            modifier = if (accessibilityLabel.isBlank()) Modifier else Modifier.clearAndSetSemantics { }
        )
    }
}

@Composable
private fun EntryPropertiesDialog(
    entry: ClipEntry,
    isNew: Boolean = false,
    onDraftChanged: ((ClipEntry) -> Unit)? = null,
    onDismiss: () -> Unit,
    onSave: (ClipEntry) -> Unit,
    onDelete: (() -> Unit)?
) {
    val hasEmbeddedImage = remember(entry.RichText) { EmbeddedImageRichText.parse(entry.RichText) != null }
    var name by remember(entry.Id) { mutableStateOf(entry.Name) }
    var group by remember(entry.Id) { mutableStateOf(entry.Group) }
    var text by remember(entry.Id) { mutableStateOf(entry.Text) }
    var pinned by remember(entry.Id) { mutableStateOf(entry.Pinned) }
    var isTemplate by remember(entry.Id) { mutableStateOf(entry.IsTemplate) }
    val textFocusRequester = remember { FocusRequester() }

    LaunchedEffect(isNew) {
        if (isNew) textFocusRequester.requestFocus()
    }

    LaunchedEffect(name, group, text, pinned, isTemplate) {
        if (isNew) {
            onDraftChanged?.invoke(
                entry.copy(
                    Name = name,
                    Group = group,
                    Text = text,
                    Pinned = pinned,
                    IsTemplate = isTemplate
                )
            )
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (isNew) Localization.t("Quick Clip") else Localization.t("Clipboard Entry Properties")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text(Localization.t("Name")) },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics { contentDescription = Localization.t("Name") }
                )
                OutlinedTextField(
                    value = group,
                    onValueChange = { group = it },
                    label = { Text(Localization.t("Group")) },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics { contentDescription = Localization.t("Group") }
                )
                SettingCheckboxRow(
                    checked = pinned,
                    onCheckedChange = { pinned = it },
                    label = Localization.t("Pinned")
                )
                SettingCheckboxRow(
                    checked = isTemplate,
                    onCheckedChange = { isTemplate = it },
                    label = Localization.t("Template"),
                    enabled = !hasEmbeddedImage,
                    accessibilityLabel = if (hasEmbeddedImage) Localization.t("Template, unavailable for image content") else Localization.t("Template")
                )
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    label = { Text(if (hasEmbeddedImage) Localization.t("Image content") else Localization.t("Clipboard text")) },
                    readOnly = hasEmbeddedImage,
                    supportingText = if (hasEmbeddedImage) {
                        { Text(Localization.t("Image content cannot be edited. Use Name to rename how this image appears.")) }
                    } else null,
                    minLines = 4,
                    maxLines = 8,
                    modifier = Modifier
                        .fillMaxWidth()
                        .focusRequester(textFocusRequester)
                        .semantics {
                            contentDescription = if (hasEmbeddedImage) {
                                Localization.t("Image content. This image content cannot be edited. Use Name to rename how the image appears.")
                            } else {
                                Localization.t("Clipboard text")
                            }
                        }
                )
            }
        },
        confirmButton = {
            TextButton(
                enabled = text.isNotBlank(),
                onClick = {
                    onSave(
                        entry.copy(
                            Name = name,
                            Group = group,
                            Text = text,
                            Pinned = pinned,
                            IsTemplate = isTemplate
                        )
                    )
                }
            ) {
                Text(Localization.t("Save"))
            }
        },
        dismissButton = {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (onDelete != null) {
                    TextButton(onClick = onDelete) { Text(Localization.t("Delete")) }
                }
                TextButton(onClick = onDismiss) { Text(Localization.t("Cancel")) }
            }
        }
    )
}

@Composable
@OptIn(ExperimentalFoundationApi::class)
private fun ClipEntryCard(
    entry: ClipEntry,
    index: Int,
    total: Int,
    copyLinkNamesByDefault: Boolean,
    onCopy: () -> Unit,
    onCopyLink: () -> Unit,
    onCopyNameAndLink: () -> Unit,
    onView: () -> Unit,
    onOpenLink: (String) -> Unit,
    onEdit: () -> Unit,
    onUseWebsiteTitle: () -> Unit,
    onSaveImageToPhotos: (EmbeddedImageData) -> Unit,
    onShareImage: (EmbeddedImageData) -> Unit,
    onTogglePinned: () -> Unit,
    onDelete: () -> Unit
) {
    val embeddedImage = remember(entry.RichText) { EmbeddedImageRichText.parse(entry.RichText) }
    val rowPreview = remember(entry) { historyRowPreview(entry) }
    val rowText = rowPreview.text
    val groupPreview = remember(entry.Group) { HistoryRowPreview.metadata(entry.Group) }
    val devicePreview = remember(entry.SourceMachine) { HistoryRowPreview.metadata(entry.SourceMachine) }
    val labelParts = buildList {
        if (entry.Pinned) add(Localization.t("Pinned"))
        if (embeddedImage != null) add(Localization.format("Image, {0} by {1} pixels", embeddedImage.width, embeddedImage.height))
        if (groupPreview.isNotBlank()) add(Localization.format("Group: {0}", groupPreview))
        if (devicePreview.isNotBlank()) add(Localization.format("Device: {0}", devicePreview))
        add(Localization.format("{0} of {1}", index + 1, total))
    }
    val links = remember(entry.Text) { extractLinksForHistoryRow(entry.Text) }
    val canOpen = links.size == 1
    val hasNamedLink = entry.Name.isNotBlank() && LinkPresentation.isStandaloneLink(entry.Text)
    val canUseWebsiteTitle = entry.Name.isBlank() && LinkPresentation.isFetchableHttpUrl(entry.Text)
    val actions = clipEntryActionSpecs(
        canOpen,
        canUseWebsiteTitle,
        entry.Pinned,
        hasEmbeddedImage = embeddedImage != null,
        hasNamedLink = hasNamedLink,
        copyLinkNamesByDefault = copyLinkNamesByDefault
    ).map { spec ->
        CustomAccessibilityAction(spec.label) {
            when (spec.kind) {
                ClipEntryActionKind.Open -> onOpenLink(links.single())
                ClipEntryActionKind.View -> onView()
                ClipEntryActionKind.Edit -> onEdit()
                ClipEntryActionKind.CopyLink -> onCopyLink()
                ClipEntryActionKind.CopyNameAndLink -> onCopyNameAndLink()
                ClipEntryActionKind.UseWebsiteTitle -> onUseWebsiteTitle()
                ClipEntryActionKind.Pin -> onTogglePinned()
                ClipEntryActionKind.Delete -> onDelete()
                ClipEntryActionKind.SaveToPhotos -> onSaveImageToPhotos(requireNotNull(embeddedImage))
                ClipEntryActionKind.Share -> onShareImage(requireNotNull(embeddedImage))
            }
            true
        }
    }
    val accessibilityText = clipEntryAccessibilityText(
        rowText = rowText,
        previewWasTruncated = rowPreview.wasTruncated,
        pinned = entry.Pinned,
        imageDescription = embeddedImage?.let { Localization.format("Image, {0} by {1} pixels", it.width, it.height) },
        group = groupPreview,
        device = devicePreview,
        index = index,
        total = total
    )
    Card(
        modifier = Modifier
            .fillMaxWidth()
            .combinedClickable(
                onClickLabel = Localization.t("Copy to Android clipboard"),
                onClick = onCopy,
                onLongClickLabel = Localization.t("View entry"),
                onLongClick = onView
            )
            .clearAndSetSemantics {
                contentDescription = accessibilityText
                role = Role.Button
                onClick(label = Localization.t("Copy to Android clipboard")) {
                    onCopy()
                    true
                }
                customActions = actions
            }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text(rowText)
            Text(labelParts.joinToString("; "), style = MaterialTheme.typography.bodySmall)
        }
    }
}

internal fun clipEntryAccessibilityText(
    rowText: String,
    previewWasTruncated: Boolean = false,
    pinned: Boolean,
    imageDescription: String?,
    group: String,
    device: String,
    index: Int,
    total: Int
): String = buildList {
    if (pinned) add(Localization.t("Pinned"))
    add(rowText)
    if (previewWasTruncated) add(Localization.t("Preview truncated"))
    if (!imageDescription.isNullOrBlank()) add(imageDescription)
    if (group.isNotBlank()) add(Localization.format("Group: {0}", group))
    if (device.isNotBlank()) add(Localization.format("Device: {0}", device))
    add(Localization.format("{0} of {1}", index + 1, total))
}.joinToString("; ")

internal enum class ClipEntryActionKind {
    Open,
    View,
    Edit,
    CopyLink,
    CopyNameAndLink,
    UseWebsiteTitle,
    Pin,
    Delete,
    SaveToPhotos,
    Share
}

internal data class ClipEntryActionSpec(val kind: ClipEntryActionKind, val label: String)

internal fun clipEntryActionSpecs(
    canOpen: Boolean,
    canUseWebsiteTitle: Boolean,
    pinned: Boolean,
    hasEmbeddedImage: Boolean = false,
    hasNamedLink: Boolean = false,
    copyLinkNamesByDefault: Boolean = false
): List<ClipEntryActionSpec> = buildList {
    // VoiceOver presents the explicit alternate copy action before the row's swipe
    // actions. TalkBack presents this list directly, so keep that encountered order.
    if (hasNamedLink && copyLinkNamesByDefault) {
        add(ClipEntryActionSpec(ClipEntryActionKind.CopyLink, Localization.t("Copy Link")))
    }
    if (hasNamedLink && !copyLinkNamesByDefault) {
        add(ClipEntryActionSpec(ClipEntryActionKind.CopyNameAndLink, Localization.t("Copy Name and Link")))
    }
    if (canUseWebsiteTitle) {
        add(ClipEntryActionSpec(ClipEntryActionKind.UseWebsiteTitle, Localization.t("Use Website Title as Name")))
    }
    if (canOpen) add(ClipEntryActionSpec(ClipEntryActionKind.Open, Localization.t("Open Link")))
    add(ClipEntryActionSpec(ClipEntryActionKind.View, Localization.t("View Entry")))
    add(ClipEntryActionSpec(ClipEntryActionKind.Edit, Localization.t("Edit Entry")))
    add(ClipEntryActionSpec(ClipEntryActionKind.Pin, if (pinned) Localization.t("Unpin Entry") else Localization.t("Pin Entry")))
    add(ClipEntryActionSpec(ClipEntryActionKind.Delete, Localization.t("Delete Entry")))
    if (hasEmbeddedImage) {
        add(ClipEntryActionSpec(ClipEntryActionKind.SaveToPhotos, AndroidImageEntryActionPolicy.saveToPhotosLabel))
        add(ClipEntryActionSpec(ClipEntryActionKind.Share, AndroidImageEntryActionPolicy.shareLabel))
    }
}

@Composable
private fun HistoryMoreActionsDialog(
    sections: List<HistorySection>,
    onSectionChanged: (HistorySection) -> Unit,
    onOpenSettings: () -> Unit,
    onDismiss: () -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(Localization.t("More")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                sections.forEach { section ->
                    TextButton(
                        modifier = Modifier.fillMaxWidth(),
                        onClick = { onSectionChanged(section) }
                    ) {
                        Text(Localization.format("Switch to {0}", section.label))
                    }
                }
                TextButton(
                    modifier = Modifier.fillMaxWidth(),
                    onClick = onOpenSettings
                ) {
                    Text(Localization.t("Settings"))
                }
            }
        },
        confirmButton = {},
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(Localization.t("Close")) }
        }
    )
}

private fun filteredAndSortedEntries(
    entries: List<ClipEntry>,
    search: String,
    sortMode: HistorySort,
    filterKind: HistoryFilterKind,
    groupFilter: String,
    deviceFilter: String
): List<ClipEntry> {
    val query = search.trim()
    val filtered = entries.filter { entry ->
        (when (filterKind) {
            HistoryFilterKind.Group -> groupFilter.isBlank() || entry.Group.equals(groupFilter, ignoreCase = true)
            HistoryFilterKind.Device -> deviceFilter.isBlank() || entry.SourceMachine.equals(deviceFilter, ignoreCase = true)
        }) &&
            (query.isBlank() ||
                LinkPresentation.searchableText(entry).contains(query, ignoreCase = true) ||
                entry.Group.contains(query, ignoreCase = true) ||
                entry.SourceMachine.contains(query, ignoreCase = true))
    }
    val pinned = filtered.filter { it.Pinned }
        .sortedWith(compareBy<ClipEntry> { manualOrderKey(it) }.thenByDescending { it.CreatedUnixMs })
    val normal = filtered.filterNot { it.Pinned }.let { normalEntries ->
        when (sortMode) {
            HistorySort.Manual -> normalEntries.sortedWith(compareBy<ClipEntry> { manualOrderKey(it) }.thenBy { it.CreatedUnixMs })
            HistorySort.Newest -> normalEntries.sortedByDescending { it.LastUsedUnixMs }
            HistorySort.Oldest -> normalEntries.sortedBy { it.LastUsedUnixMs }
            HistorySort.Text -> normalEntries.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { entryRowText(it) })
        }
    }
    return pinned + normal
}

private fun canonicalLabels(entries: List<ClipEntry>, selector: (ClipEntry) -> String): List<String> =
    entries
        .mapNotNull { entry ->
            selector(entry).trim().takeIf { it.isNotBlank() }?.let { label -> label to entry }
        }
        .groupBy { it.first.lowercase() }
        .values
        .mapNotNull { cluster ->
            cluster
                .groupBy { it.first }
                .map { (label, spelling) ->
                    Triple(
                        label,
                        spelling.size,
                        spelling.maxOf { (_, entry) ->
                            maxOf(entry.ModifiedUnixMs, entry.LastUsedUnixMs, entry.CreatedUnixMs)
                        }
                    )
                }
                .sortedWith(
                    compareByDescending<Triple<String, Int, Long>> { it.second }
                        .thenByDescending { it.third }
                        .thenBy { it.first }
                )
                .firstOrNull()?.first
        }
        .sortedWith(String.CASE_INSENSITIVE_ORDER)

private fun ClipEntry.isLinkEntry(): Boolean {
    return LinkPresentation.isStandaloneLink(Text)
}

private fun entryRowText(entry: ClipEntry): String {
    return historyRowPreview(entry).text
}

/**
 * The read-mostly sync rules screen of sync-rules-spec.md sections 4 and 7.
 * Channels, their routes and every device's subscription are shown; the only
 * thing this device may change is its own subscription, and nothing at all can
 * be changed in a document written by a newer Paxclip version.
 */
@Composable
private fun SyncRulesScreen(
    deviceName: String,
    snapshot: MobileSyncRulesSnapshot?,
    isSaving: Boolean,
    status: String,
    subscribeToAll: Boolean,
    selectedChannelKeys: Set<String>,
    onSubscribeToAllChanged: (Boolean) -> Unit,
    onChannelSubscriptionChanged: (String, Boolean) -> Unit,
    onClose: () -> Unit,
    onSave: () -> Unit
) {
    val document = snapshot?.document
    val readOnly = snapshot?.readOnly ?: true
    val editable = !isSaving && document != null && !readOnly

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            TextButton(
                onClick = onClose,
                enabled = !isSaving,
                modifier = Modifier.clearAndSetSemantics {
                    contentDescription = Localization.t("Back to settings")
                    role = Role.Button
                    if (isSaving) {
                        disabled()
                    } else {
                        onClick(label = Localization.t("Back to settings")) {
                            onClose()
                            true
                        }
                    }
                }
            ) {
                Text(Localization.t("Back"), modifier = Modifier.clearAndSetSemantics { })
            }
            Text(
                text = Localization.t("Sync Rules"),
                style = MaterialTheme.typography.titleLarge,
                textAlign = TextAlign.Center,
                modifier = Modifier
                    .weight(1f)
                    .semantics { heading() }
            )
            val saveLabel = if (isSaving) Localization.t("Saving sync rules") else Localization.t("Save sync rules")
            TextButton(
                onClick = onSave,
                enabled = editable,
                modifier = Modifier.clearAndSetSemantics {
                    contentDescription = saveLabel
                    role = Role.Button
                    if (!editable) {
                        disabled()
                    } else {
                        onClick(label = Localization.t("Save sync rules")) {
                            onSave()
                            true
                        }
                    }
                }
            ) {
                Text(if (isSaving) Localization.t("Saving") else Localization.t("Save"), modifier = Modifier.clearAndSetSemantics { })
            }
        }

        Text(
            text = Localization.t("Enable sync rules only after every device runs a Paxclip version that supports them. Older devices will continue to sync the main history only."),
            style = MaterialTheme.typography.bodyMedium
        )

        if (status.isNotBlank()) {
            Text(
                text = status,
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.semantics {
                    contentDescription = status
                    liveRegion = LiveRegionMode.Polite
                }
            )
        }

        val summary = when {
            snapshot == null -> Localization.t("Reading sync rules...")
            document == null -> Localization.t("This Paxclip Server has no sync rules yet. Create them on a desktop Paxclip.")
            !document.Enabled -> Localization.t("Sync rules exist but are turned off. Every device syncs the main history only.")
            readOnly -> Localization.t("These sync rules were written by a newer version of Paxclip. They are shown here but cannot be changed on this device.")
            else -> Localization.format("Sync rules are on. This device is {0}.", deviceName)
        }
        Text(
            text = summary,
            style = MaterialTheme.typography.bodyMedium,
            modifier = Modifier.semantics { contentDescription = summary }
        )

        if (document == null) return@Column

        if (!snapshot.registered) {
            Text(
                text = Localization.format("{0} is not listed in the sync rules yet, so it downloads every channel. Paxclip adds it on the next successful sync.", deviceName),
                style = MaterialTheme.typography.bodySmall
            )
        }
        if (snapshot.pendingChannelKeys.isNotEmpty()) {
            val waiting = snapshot.pendingChannelKeys.joinToString(", ") {
                SyncRuleEngine.channelDisplayName(document, it)
            }
            Text(
                text = Localization.format("Entries for {0} are waiting to be delivered to Paxclip Server.", waiting),
                style = MaterialTheme.typography.bodySmall
            )
        }

        Text(
            text = Localization.t("This device downloads"),
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.semantics { heading() }
        )
        Text(
            text = Localization.format("The main history is always downloaded. Choose which channels join it on {0}.", deviceName),
            style = MaterialTheme.typography.bodySmall
        )
        SettingCheckboxRow(
            checked = subscribeToAll,
            onCheckedChange = onSubscribeToAllChanged,
            label = Localization.t("Download every channel"),
            enabled = editable,
            accessibilityLabel = Localization.format("Download every channel on {0}", deviceName)
        )
        document.Channels.forEach { channel ->
            val key = SyncRuleEngine.channelKey(channel.Name)
            if (key.isEmpty()) {
                Text(
                    text = Localization.format("{0}: this channel name is not supported by this version of Paxclip.", channel.Name),
                    style = MaterialTheme.typography.bodySmall
                )
                return@forEach
            }
            SettingCheckboxRow(
                checked = subscribeToAll || selectedChannelKeys.contains(key),
                onCheckedChange = { checked -> onChannelSubscriptionChanged(key, checked) },
                label = channel.Name,
                enabled = editable && !subscribeToAll,
                accessibilityLabel = Localization.format("Download the {0} channel on {1}", channel.Name, deviceName)
            )
            Text(
                text = SyncRuleEngine.routeDescription(channel.Route),
                style = MaterialTheme.typography.bodySmall
            )
        }

        Text(
            text = Localization.t("Devices"),
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.semantics { heading() }
        )
        if (document.Devices.isEmpty()) {
            Text(Localization.t("No device has been registered yet."), style = MaterialTheme.typography.bodySmall)
        }
        document.Devices.forEach { device ->
            val channels = when {
                device.Channels.size == 1 && device.Channels[0].trim() == "*" -> Localization.t("every channel")
                device.Channels.isEmpty() -> Localization.t("the main history only")
                else -> device.Channels.joinToString(", ") {
                    SyncRuleEngine.channelDisplayName(document, SyncRuleEngine.normalizedName(it))
                }
            }
            val line = Localization.format("{0} downloads {1}.", device.Name, channels)
            Text(
                text = line,
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.semantics { contentDescription = line }
            )
        }

        Text(
            text = Localization.t("Channels, routes and the global on switch are edited on a desktop Paxclip."),
            style = MaterialTheme.typography.bodySmall
        )
    }
}

@Composable
internal fun SettingsHeader(
    isSaving: Boolean,
    onCancel: () -> Unit,
    onSave: () -> Unit
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically
    ) {
        TextButton(
            onClick = onCancel,
            enabled = !isSaving,
            modifier = Modifier.clearAndSetSemantics {
                contentDescription = Localization.t("Cancel settings")
                role = Role.Button
                if (isSaving) {
                    disabled()
                } else {
                    onClick(label = Localization.t("Cancel settings")) {
                        onCancel()
                        true
                    }
                }
            }
        ) {
            Text(Localization.t("Cancel"), modifier = Modifier.clearAndSetSemantics { })
        }
        Text(
            text = Localization.t("Settings"),
            style = MaterialTheme.typography.titleLarge,
            textAlign = TextAlign.Center,
            modifier = Modifier
                .weight(1f)
                .semantics { heading() }
        )
        val saveLabel = if (isSaving) Localization.t("Saving settings") else Localization.t("Save settings")
        TextButton(
            onClick = onSave,
            enabled = !isSaving,
            modifier = Modifier.clearAndSetSemantics {
                contentDescription = saveLabel
                role = Role.Button
                if (isSaving) {
                    disabled()
                } else {
                    onClick(label = Localization.t("Save settings")) {
                        onSave()
                        true
                    }
                }
            }
        ) {
            Text(if (isSaving) Localization.t("Saving") else Localization.t("Save"), modifier = Modifier.clearAndSetSemantics { })
        }
    }
}

private fun visibleHistorySections(richTextEnabled: Boolean): List<HistorySection> =
    if (richTextEnabled) {
        listOf(HistorySection.Text, HistorySection.RichText, HistorySection.Links)
    } else {
        listOf(HistorySection.Text, HistorySection.Links)
    }

private fun shareServerConnection(context: Context, content: String) {
    val directory = File(context.cacheDir, "shared-connections")
    check(directory.exists() || directory.mkdirs()) { Localization.t("Could not prepare private sharing storage.") }
    directory.listFiles()?.forEach { existing -> existing.delete() }
    val file = File(directory, "Paxclip Server.clpconf")
    file.writeText(content, Charsets.UTF_8)
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
    val share = Intent(Intent.ACTION_SEND).apply {
        type = "application/json"
        putExtra(Intent.EXTRA_STREAM, uri)
        clipData = ClipData.newUri(context.contentResolver, Localization.t("Paxclip Server connection"), uri)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    val chooser = Intent.createChooser(share, Localization.t("Share Paxclip Server connection")).apply {
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    context.startActivity(chooser)
}

private fun entryBelongsToSection(entry: ClipEntry, section: HistorySection, richTextEnabled: Boolean): Boolean {
    if (richTextEnabled && entry.RichText != null) return section == HistorySection.RichText
    return when (section) {
        HistorySection.Text -> !entry.isLinkEntry()
        HistorySection.RichText -> false
        HistorySection.Links -> entry.isLinkEntry()
    }
}

private fun loadedStatusText(entries: List<ClipEntry>, richTextEnabled: Boolean): String {
    val richText = if (richTextEnabled) entries.count { it.RichText != null } else 0
    val remaining = if (richTextEnabled) entries.filter { it.RichText == null } else entries
    val links = remaining.count { it.isLinkEntry() }
    val text = (remaining.size - links).coerceAtLeast(0)
    val richPart = if (richTextEnabled) ", $richText rich text" else ""
    return "Loaded ${entries.size} clipboard entries: $text text$richPart, $links links."
}

private fun extractLinks(text: String): List<String> =
    UrlRegex.findAll(text)
        .map { match ->
            match.value
                .trim()
                .trimEnd('.', ',', ';', ':', ')', ']', '}', '"', '\'')
        }
        .filter { it.isNotBlank() }
        .distinct()
        .toList()

internal fun extractLinksForHistoryRow(text: String): List<String> =
    if (HistoryRowPreview.canInspectLinks(text)) extractLinks(text) else emptyList()

private val UrlRegex = Regex(
    pattern = """(?i)\b((?:https?://|www\.)[^\s<>"']+)"""
)

private fun textReviewLines(text: String): List<String> {
    val normalized = text.replace("\r\n", "\n").replace('\r', '\n')
    val lines = normalized.split('\n')
    return if (lines.isEmpty()) {
        listOf(Localization.t("Empty"))
    } else {
        lines.map { line -> if (line.isBlank()) Localization.t("Blank line") else line }
    }
}

private fun entryMetadataLines(entry: ClipEntry, linkCount: Int): List<String> =
    buildList {
        val embeddedImage = EmbeddedImageRichText.parse(entry.RichText)
        if (entry.Name.isNotBlank()) add(Localization.format("Name: {0}", entry.Name))
        if (entry.Group.isNotBlank()) add(Localization.format("Group: {0}", entry.Group))
        if (entry.SourceMachine.isNotBlank()) add(Localization.format("Device: {0}", entry.SourceMachine))
        add(Localization.format("Pinned: {0}", if (entry.Pinned) Localization.t("Yes") else Localization.t("No")))
        add(Localization.format("Template: {0}", if (entry.IsTemplate) Localization.t("Yes") else Localization.t("No")))
        add(Localization.format("Formatting: {0}", entry.richTextDescription()))
        if (embeddedImage != null) {
            add(Localization.format("Image filename: {0}", embeddedImage.filename))
            add(Localization.format("Image type: {0}", if (embeddedImage.mimeType == "image/png") "PNG" else "JPEG"))
            add(Localization.format("Image dimensions: {0} by {1} pixels", embeddedImage.width, embeddedImage.height))
            add(Localization.format("Stored image size: {0}", formatByteSize(embeddedImage.bytes.size.toLong())))
        }
        add(Localization.format("Added: {0}", formatUnixMilliseconds(entry.CreatedUnixMs)))
        add(Localization.format("Last used: {0}", formatUnixMilliseconds(entry.LastUsedUnixMs)))
        if (entry.ManualOrder > 0) add(Localization.format("Manual order: {0}", entry.ManualOrder))
        add(Localization.format("Text length: {0} characters", entry.Text.length))
        add(Localization.format("Links: {0}", linkCount))
        if (entry.Id.isNotBlank()) add(Localization.format("Entry ID: {0}", entry.Id))
    }

private fun formatUnixMilliseconds(value: Long): String {
    if (value <= 0L) return Localization.t("Unknown")
    return DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.MEDIUM).format(Date(value))
}

private fun openLink(context: Context, text: String) {
    val trimmed = text.trim()
    if (trimmed.isBlank()) return
    val url = if (trimmed.startsWith("www.", ignoreCase = true)) "https://$trimmed" else trimmed
    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
    runCatching { context.startActivity(intent) }
}

private fun manualOrderKey(entry: ClipEntry): Long =
    if (entry.ManualOrder <= 0) Long.MAX_VALUE else entry.ManualOrder

private fun nextSortMode(current: HistorySort): HistorySort =
    when (current) {
        HistorySort.Manual -> HistorySort.Newest
        HistorySort.Newest -> HistorySort.Oldest
        HistorySort.Oldest -> HistorySort.Text
        HistorySort.Text -> HistorySort.Manual
    }

private fun handleRemoteAdditions(
    context: Context,
    oldEntries: List<ClipEntry>,
    newEntries: List<ClipEntry>,
    enabled: Boolean,
    localMachine: String,
    shouldCopyToClipboard: Boolean,
    richTextEnabled: Boolean,
    playSounds: Boolean,
    useHaptics: Boolean
): String? {
    if (!enabled || oldEntries.isEmpty()) return null
    val oldIds = oldEntries.map { it.Id }.toHashSet()
    val newestRemote = newEntries
        .asSequence()
        .filter { it.Id.isNotBlank() && it.Id !in oldIds }
        .filter { it.SourceMachine.isBlank() || !it.SourceMachine.equals(localMachine, ignoreCase = true) }
        .maxByOrNull { it.CreatedUnixMs }
        ?: return null

    if (shouldCopyToClipboard) {
        RichTextClipboard.write(context, newestRemote, richTextEnabled)
    }
    playFeedback(context, ClipmanSound.Remote, playSounds, useHaptics)
    return newestRemote.SourceMachine.takeIf { it.isNotBlank() } ?: Localization.t("another device")
}

private fun playFeedback(
    context: Context,
    sound: ClipmanSound,
    playSounds: Boolean,
    useHaptics: Boolean
) {
    if (playSounds) {
        AndroidSoundPlayer.play(context, sound)
    }
    if (useHaptics) {
        vibrate(context)
    }
}

@Suppress("DEPRECATION")
private fun vibrate(context: Context) {
    val vibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator ?: return
    if (!vibrator.hasVibrator()) return
    if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
        vibrator.vibrate(VibrationEffect.createOneShot(45, VibrationEffect.DEFAULT_AMPLITUDE))
    } else {
        vibrator.vibrate(45)
    }
}

private fun announce(view: View, message: String) {
    view.announceForAccessibility(message)
}

private fun readClipboardText(context: Context): String {
    return RichTextClipboard.read(context, includeRichText = false).text
}

private fun formatByteSize(bytes: Long): String = when {
    bytes < 1024 -> Localization.format("{0} bytes", bytes)
    else -> String.format(Locale.US, "%.1f KiB", bytes / 1024.0)
}

private fun cleanServerToken(value: String): String {
    val text = value.trim()
    val labeled = Regex("""(?i)\b(?:Token|AuthToken)\s*[:=]\s*"?([A-Za-z0-9_\-]+)""").find(text)
    if (labeled != null) return labeled.groupValues[1].trim()
    val json = Regex(""""(?:AuthToken|token)"\s*:\s*"([^"]+)"""", RegexOption.IGNORE_CASE).find(text)
    if (json != null) return json.groupValues[1].trim()
    return text.trim('"')
}

private fun java.io.Reader.readLimitedText(maxChars: Int): String {
    val output = StringBuilder()
    val buffer = CharArray(4096)
    while (true) {
        val count = read(buffer)
        if (count < 0) break
        if (output.length + count > maxChars) error(Localization.t("This connection file is too large."))
        output.append(buffer, 0, count)
    }
    return output.toString()
}

private fun ClipEntry.richTextDescription(): String {
    val payload = RichTextClipboard.normalize(RichText) ?: return Localization.t("Plain text")
    val formats = buildList {
        if (payload.HtmlFragment.isNotEmpty()) add(Localization.t("HTML"))
        if (payload.RtfBase64.isNotEmpty()) add(Localization.t("RTF"))
    }
    return formats.joinToString(Localization.t(" and ")).ifEmpty { Localization.t("Plain text") }
}
