package me.onj.clipman.filetransfer

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Process-wide coordination state shared between [FileTransferForegroundService],
 * [FileTransferListener], and the Compose inbox UI.
 */
object FileTransferRuntime {
    data class ListeningState(
        val active: Boolean = false,
        val port: Int = 0,
        val deviceName: String = "",
        val error: String = "",
        val address: String = ""
    )

    class PendingPairPrompt(
        val request: FileTransferPairRequest,
        private val decision: CompletableDeferred<Boolean>
    ) {
        fun approve() {
            decision.complete(true)
        }

        fun decline() {
            decision.complete(false)
        }
    }

    private val pairSync = Any()

    private val _listeningState = MutableStateFlow(ListeningState())
    val listeningState: StateFlow<ListeningState> = _listeningState.asStateFlow()

    private val _pendingPairPrompt = MutableStateFlow<PendingPairPrompt?>(null)
    val pendingPairPrompt: StateFlow<PendingPairPrompt?> = _pendingPairPrompt.asStateFlow()

    private val _inboxRevision = MutableStateFlow(0L)
    val inboxRevision: StateFlow<Long> = _inboxRevision.asStateFlow()

    private val _trustRevision = MutableStateFlow(0L)
    val trustRevision: StateFlow<Long> = _trustRevision.asStateFlow()

    fun updateListening(state: ListeningState) {
        _listeningState.value = state
    }

    fun notifyInboxChanged() {
        _inboxRevision.update { it + 1L }
    }

    fun notifyTrustChanged() {
        _trustRevision.update { it + 1L }
    }

    fun awaitPairingApproval(
        request: FileTransferPairRequest,
        timeoutMillis: Long = FileTransferProtocol.PairDecisionSeconds * 1000L
    ): Boolean {
        val deferred = CompletableDeferred<Boolean>()
        val prompt = PendingPairPrompt(request, deferred)
        val previous = synchronized(pairSync) {
            val prior = _pendingPairPrompt.value
            _pendingPairPrompt.value = prompt
            prior
        }
        previous?.decline()

        return try {
            runBlocking {
                withTimeoutOrNull(timeoutMillis) {
                    deferred.await()
                } ?: false
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        } catch (_: Throwable) {
            false
        } finally {
            _pendingPairPrompt.compareAndSet(prompt, null)
            deferred.cancel()
        }
    }
}
