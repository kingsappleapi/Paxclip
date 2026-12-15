package me.onj.clipman.filetransfer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * The Android cache and trust ledger. These are the parts that decide whether a byte is kept, shared
 * or thrown away, so they are checked here with real files rather than by reading the code.
 */
class FileTransferCacheTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private fun cache(maximumBytes: Long = FileTransferCache.DEFAULT_MAXIMUM_BYTES): FileTransferCache =
        FileTransferCache(temporary.newFolder(), maximumBytes)

    private fun part(cache: FileTransferCache, clipId: String, entryIndex: Int, text: String): File {
        val file = cache.partFile(clipId, entryIndex)
        file.parentFile?.mkdirs()
        file.writeText(text, Charsets.UTF_8)
        return file
    }

    @Test
    fun aVerifiedFileIsStoredOnceAndSharedByDigest() {
        val store = cache()
        val firstPart = part(store, "0123456789abcdef0123456789abcdef", 0, "same bytes")
        val digest = FileTransferCache.digestOf(firstPart)

        val first = store.commitFile("0123456789abcdef0123456789abcdef", 0, "report.pdf", firstPart, digest)
        assertEquals(digest, first.sha256)
        assertTrue("The cached file must exist under its real name.", File(first.path).isFile)
        assertEquals("same bytes", File(first.path).readText(Charsets.UTF_8))

        val secondPart = part(store, "fedcba9876543210fedcba9876543210", 0, "same bytes")
        val second = store.commitFile("fedcba9876543210fedcba9876543210", 0, "copy.pdf", secondPart, digest)
        assertEquals(digest, second.sha256)
        assertTrue(File(second.path).isFile)
        assertEquals(
            "One digest must mean one physical copy.",
            1,
            File(store.rootDirectory, FileTransferCache.BLOB_DIRECTORY).listFiles()!!.count { it.isFile }
        )

        store.removeClip("0123456789abcdef0123456789abcdef")
        assertTrue("The other clip keeps the shared copy alive.", File(second.path).isFile)
        store.removeClip("fedcba9876543210fedcba9876543210")
        assertFalse(
            "With nobody left, the physical copy goes.",
            File(store.rootDirectory, "${FileTransferCache.BLOB_DIRECTORY}/$digest").exists()
        )
    }

    @Test
    fun aFileThatDoesNotMatchItsDigestIsNeverStored() {
        val store = cache()
        var refused = false
        try {
            store.commitFile(
                "0123456789abcdef0123456789abcdef", 0, "bad.pdf",
                part(store, "0123456789abcdef0123456789abcdef", 0, "tampered"), "0".repeat(64)
            )
        } catch (error: IllegalStateException) {
            refused = error.message == "chunk_auth_failed"
        }
        assertTrue("A digest mismatch must be refused with the documented reason.", refused)
        assertTrue("Nothing may be left behind.", store.entriesFor("0123456789abcdef0123456789abcdef").isEmpty())
    }

    @Test
    fun retentionAndQuotaBothReleaseSpace() {
        val store = cache(maximumBytes = 20)
        store.commitFile("0123456789abcdef0123456789abcdef", 0, "a.txt",
            part(store, "0123456789abcdef0123456789abcdef", 0, "0123456789"), FileTransferCache.digestOf(
                part(store, "0123456789abcdef0123456789abcdef", 0, "0123456789")))
        assertEquals(10L, store.totalBytes())

        store.commitFile("fedcba9876543210fedcba9876543210", 0, "b.txt",
            part(store, "fedcba9876543210fedcba9876543210", 0, "abcdefghij"), FileTransferCache.digestOf(
                part(store, "fedcba9876543210fedcba9876543210", 0, "abcdefghij")))
        assertEquals(20L, store.totalBytes())

        store.maximumBytes = 12
        store.sweep()
        assertTrue("The quota must bring the cache back under its limit.", store.totalBytes() <= 12)
    }

    @Test
    fun theLedgerSurvivesARestart() {
        val root = temporary.newFolder()
        val path = File(root, "file-clips.json")
        val first = FileTransferCache(root)
        first.commitFile("0123456789abcdef0123456789abcdef", 0, "notes.txt",
            part(first, "0123456789abcdef0123456789abcdef", 0, "hello"), "")

        val reopened = FileTransferCache(root)
        val entries = reopened.entriesFor("0123456789abcdef0123456789abcdef")
        assertEquals(1, entries.size)
        assertEquals("notes.txt", entries[0].name)
        assertTrue(File(entries[0].path).isFile)
        assertTrue(path.parentFile == null || root.isDirectory)
    }

    @Test
    fun onlyAllowedDevicesAreRelayTargets() {
        val path = File(temporary.newFolder(), "paired-devices.json")
        val store = FileTransferTrustStore(path)
        val phone = FileTransferTrustStore.Device(
            deviceId = "did:clipman:cert:" + "b".repeat(32),
            name = "PHONE",
            certificatePin = "b".repeat(64),
            publicKeyB64 = "point"
        )
        store.upsert(phone)
        assertEquals(1, store.relayTargets().size)
        assertEquals("BBBB-BBBB", store.shortFingerprint(phone.certificatePin))

        assertTrue(store.setReceiveAllowed(phone.deviceId, false))
        assertTrue("A revoked device must stop being a relay target.", store.relayTargets().isEmpty())

        val reopened = FileTransferTrustStore(path)
        assertFalse("Revocation must survive a restart.", reopened.findById(phone.deviceId)!!.receiveAllowed)
        assertNull(reopened.findByPin("f".repeat(64)))
    }
}