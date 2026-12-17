package me.onj.clipman

import android.content.Context
import android.util.AtomicFile
import java.io.File

class LocalHistoryStore(context: Context, fileName: String = coreFileName) {
    private val atomicFile = AtomicFile(File(context.filesDir, fileName))
    private var encryptedSalt: ByteArray? = null

    /** The PBKDF2 salt of the container this store last read or wrote. */
    val salt: ByteArray?
        get() = encryptedSalt

    fun load(password: String): ClipDatabase? {
        if (!atomicFile.baseFile.exists()) return null
        val bytes = atomicFile.openRead().use { input ->
            ClipDatabaseFile.readDatabaseBlob(input, atomicFile.baseFile.length())
        }
        encryptedSalt = ClipDatabaseFile.encryptedSalt(bytes)
        return ClipDatabaseFile.load(bytes, password)
    }

    fun save(database: ClipDatabase, password: String) {
        saveBytes(encode(database, password))
    }

    fun encode(database: ClipDatabase, password: String): ByteArray =
        ClipDatabaseFile.save(database, password, preferredSalt = encryptedSalt)

    fun saveBytes(bytes: ByteArray) {
        ClipDatabaseFile.requireDatabaseBlobSize(bytes.size.toLong())
        val output = atomicFile.startWrite()
        try {
            output.write(bytes)
            output.fd.sync()
            atomicFile.finishWrite(output)
            encryptedSalt = ClipDatabaseFile.encryptedSalt(bytes)
        } catch (error: Throwable) {
            atomicFile.failWrite(output)
            throw error
        }
    }

    companion object {
        const val coreFileName = "clipvault-history.clipdb"
    }
}

data class MobileSyncResult(
    val database: ClipDatabase,
    val revision: String,
    val uploaded: Boolean,
    val pendingError: String? = null
)

class MobileMutationException(
    cause: Throwable,
    val localSaved: Boolean
) : Exception(cause.message, cause)

internal fun <T> runMutationUpload(
    expectedRevision: String,
    directUpload: () -> T,
    conflictFallback: () -> T
): T {
    if (expectedRevision.isBlank()) return conflictFallback()
    return try {
        directUpload()
    } catch (_: ServerConflictException) {
        conflictFallback()
    } catch (_: ServerDatabaseNotFoundException) {
        conflictFallback()
    }
}

class MobileHistoryRepository(context: Context) {
    private val localStore = LocalHistoryStore(context)

    fun loadLocal(password: String): ClipDatabase {
        val existing = localStore.load(password)
        if (existing != null) return existing
        val empty = ClipDatabase()
        localStore.save(empty, password)
        return empty
    }

    fun loadLocalOrNull(password: String): ClipDatabase? = localStore.load(password)

    fun saveLocal(database: ClipDatabase, password: String) {
        val bytes = localStore.encode(database, password)
        localStore.saveBytes(bytes)
    }

    internal fun storageUnchanged(
        client: HistoryStorageClient,
        expectedRevision: String
    ): Boolean = client.metadata() == expectedRevision

    internal fun persistMutation(
        client: HistoryStorageClient,
        password: String,
        current: ClipDatabase,
        expectedRevision: String
    ): MobileSyncResult {
        val encoded: ByteArray
        try {
            encoded = localStore.encode(current, password)
            localStore.saveBytes(encoded)
        } catch (error: Throwable) {
            throw MobileMutationException(error, localSaved = false)
        }

        return try {
            runMutationUpload(
                expectedRevision = expectedRevision,
                directUpload = {
                    val uploaded = client.upload(
                        encoded,
                        expectedRevision,
                        createOnly = expectedRevision.isBlank() && client.createOnlyWhenMissing
                    )
                    MobileSyncResult(
                        database = current,
                        revision = uploaded.revision,
                        uploaded = true
                    )
                },
                conflictFallback = {
                    synchronize(
                        client = client,
                        password = password,
                        current = current,
                        localAlreadySaved = true
                    )
                }
            )
        } catch (error: Throwable) {
            throw MobileMutationException(error, localSaved = true)
        }
    }

    internal fun synchronize(
        client: HistoryStorageClient,
        password: String,
        current: ClipDatabase,
        localAlreadySaved: Boolean = false
    ): MobileSyncResult {
        val cached = if (localAlreadySaved) current else localStore.load(password)
        val local = if (localAlreadySaved) {
            current
        } else {
            cached?.let { SyncConflictResolver.merge(target = current, source = it) } ?: current
        }
        val remoteDownload = try {
            client.download()
        } catch (_: ServerDatabaseNotFoundException) {
            val encoded = localStore.encode(local, password)
            val uploaded = client.upload(encoded, "", createOnly = client.createOnlyWhenMissing)
            if (cached == null || !SyncConflictResolver.hasSameContent(local, cached)) {
                saveLocal(local, password)
            }
            return MobileSyncResult(local, uploaded.revision, true)
        }

        val remote = ClipDatabaseFile.load(remoteDownload.data, password)
        val merged = SyncConflictResolver.merge(target = local, source = remote)
        val needsUpload = !SyncConflictResolver.hasSameContent(merged, remote)
        if (!needsUpload) {
            if (cached == null || !SyncConflictResolver.hasSameContent(merged, cached)) {
                saveLocal(merged, password)
            }
            return MobileSyncResult(merged, remoteDownload.revision, false)
        }
        val uploaded = client.upload(localStore.encode(merged, password), remoteDownload.revision)
        if (cached == null || !SyncConflictResolver.hasSameContent(merged, cached)) {
            saveLocal(merged, password)
        }
        return MobileSyncResult(merged, uploaded.revision, true)
    }
}
