package me.onj.clipman

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

internal data class AndroidUpdateCandidate(
    val version: String,
    val downloadUrl: String,
    val digest: String?
)

internal object AndroidUpdateService {
    internal const val RELEASES_API = "https://api.github.com/repos/kingscodesforyou/Paxclip/releases?per_page=30"
    private const val MAX_APK_BYTES = 250L * 1024L * 1024L
    private const val MAX_JSON_BYTES = 4 * 1024 * 1024
    private const val MAX_REDIRECTS = 5
    private val sha256DigestPattern = Regex("^sha256:[0-9a-fA-F]{64}$")
    private val json = Json { ignoreUnknownKeys = true }

    internal fun isAllowedUpdateHost(host: String, allowApiHost: Boolean = false): Boolean {
        val normalized = host.trim().trimEnd('.').lowercase()
        if (normalized.isEmpty()) return false
        if (allowApiHost && normalized == "api.github.com") return true
        return normalized == "github.com" || normalized.endsWith(".githubusercontent.com")
    }

    internal fun validateUpdateUrl(rawUrl: String, allowApiHost: Boolean = false): URL {
        val parsed = URL(rawUrl.trim())
        require(parsed.protocol.equals("https", ignoreCase = true)) {
            Localization.t("The Android update download did not use HTTPS.")
        }
        require(parsed.userInfo.isNullOrEmpty()) {
            Localization.t("The Android update URL must not contain credentials.")
        }
        require(isAllowedUpdateHost(parsed.host, allowApiHost = allowApiHost)) {
            Localization.t("The Android update URL host is not trusted.")
        }
        return parsed
    }

    internal fun requireValidSha256Digest(rawDigest: String?): String {
        val normalized = rawDigest?.trim().orEmpty()
        require(sha256DigestPattern.matches(normalized)) {
            Localization.t("The Android update is missing a valid SHA-256 digest.")
        }
        return normalized.lowercase()
    }

    suspend fun check(currentVersion: String): AndroidUpdateCandidate? = withContext(Dispatchers.IO) {
        val candidate = readJson<List<GithubRelease>>(RELEASES_API)
            .asSequence()
            .filterNot { it.draft || it.prerelease }
            .mapNotNull { release ->
                val version = clientVersionFromTag(release.tagName) ?: return@mapNotNull null
                if (compareVersions(version, currentVersion) <= 0) return@mapNotNull null
                val expectedName = "Paxclip-Android-$version.apk"
                val asset = release.assets.firstOrNull { it.name.equals(expectedName, ignoreCase = true) }
                    ?: return@mapNotNull null
                AndroidUpdateCandidate(version, asset.downloadUrl, asset.digest)
            }
            .maxWithOrNull { left, right -> compareVersions(left.version, right.version) }
            ?: return@withContext null
        validateUpdateUrl(candidate.downloadUrl, allowApiHost = false)
        requireValidSha256Digest(candidate.digest)
        candidate
    }

    suspend fun downloadAndVerify(
        context: Context,
        candidate: AndroidUpdateCandidate
    ): File = withContext(Dispatchers.IO) {
        validateUpdateUrl(candidate.downloadUrl, allowApiHost = false)
        val expectedDigest = requireValidSha256Digest(candidate.digest)
        val updateDirectory = File(context.cacheDir, "updates").apply { mkdirs() }
        updateDirectory.listFiles()?.forEach { it.delete() }
        val partial = File(updateDirectory, "Paxclip-Android-${candidate.version}.apk.download")
        val target = File(updateDirectory, "Paxclip-Android-${candidate.version}.apk")
        val digest = MessageDigest.getInstance("SHA-256")
        val connection = open(candidate.downloadUrl, allowApiHost = false)
        try {
            val length = connection.contentLengthLong
            require(length in -1..MAX_APK_BYTES) { Localization.t("The Android update is unexpectedly large.") }
            connection.inputStream.use { input ->
                partial.outputStream().buffered().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        require(total <= MAX_APK_BYTES) { Localization.t("The Android update is unexpectedly large.") }
                        digest.update(buffer, 0, count)
                        output.write(buffer, 0, count)
                    }
                }
            }
        } catch (error: Throwable) {
            partial.delete()
            throw error
        } finally {
            connection.disconnect()
        }

        val actualDigest = digest.digest().joinToString("") { "%02x".format(it) }
        require(expectedDigest == "sha256:$actualDigest") {
            Localization.t("The downloaded Android update failed its SHA-256 check.")
        }
        require(partial.renameTo(target)) { Localization.t("Could not finish the Android update download.") }
        validatePackage(context, target, candidate.version)
        target
    }

    fun canInstallPackages(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || context.packageManager.canRequestPackageInstalls()

    fun unknownSourcesSettingsIntent(context: Context): Intent = Intent(
        android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
        Uri.parse("package:${context.packageName}")
    )

    fun openInstaller(context: Context, apk: File) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", apk)
        context.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        )
    }

    internal fun compareVersions(left: String, right: String): Int {
        fun parse(value: String): List<Int> {
            val clean = value.trim().removePrefix("v").removePrefix("V")
            require(Regex("^\\d+(?:\\.\\d+){1,3}$").matches(clean)) { "Invalid version: $value" }
            return clean.split('.').map { it.toInt() }
        }
        val leftParts = parse(left)
        val rightParts = parse(right)
        for (index in 0 until maxOf(leftParts.size, rightParts.size)) {
            val comparison = (leftParts.getOrElse(index) { 0 }).compareTo(rightParts.getOrElse(index) { 0 })
            if (comparison != 0) return comparison
        }
        return 0
    }

    internal fun clientVersionFromTag(tag: String): String? {
        val match = Regex("^[vV](\\d+(?:\\.\\d+){1,3})$").matchEntire(tag.trim()) ?: return null
        return match.groupValues[1]
    }

    private inline fun <reified T> readJson(url: String): T {
        val connection = open(url, allowApiHost = true)
        try {
            val contentLength = connection.contentLengthLong
            require(contentLength in -1..MAX_JSON_BYTES.toLong()) {
                Localization.t("The update service response exceeded the allowed size limit.")
            }
            val bytes = connection.inputStream.use { input ->
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                var total = 0
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    total += count
                    require(total <= MAX_JSON_BYTES) {
                        Localization.t("The update service response exceeded the allowed size limit.")
                    }
                    output.write(buffer, 0, count)
                }
                output.toByteArray()
            }
            return json.decodeFromString(bytes.toString(Charsets.UTF_8))
        } finally {
            connection.disconnect()
        }
    }

    private fun open(url: String, allowApiHost: Boolean): HttpURLConnection {
        var current = validateUpdateUrl(url, allowApiHost = allowApiHost)
        for (hop in 0..MAX_REDIRECTS) {
            val connection = current.openConnection() as HttpURLConnection
            connection.connectTimeout = 30_000
            connection.readTimeout = 60_000
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("Accept", "application/vnd.github+json")
            connection.setRequestProperty("User-Agent", "clipvault-Android/${BuildConfig.VERSION_NAME}")
            connection.connect()
            val code = connection.responseCode
            if (code in setOf(301, 302, 303, 307, 308)) {
                val location = connection.getHeaderField("Location")
                connection.disconnect()
                require(!location.isNullOrBlank()) {
                    Localization.t("The update service returned a redirect without a target URL.")
                }
                val resolved = URL(current, location)
                current = validateUpdateUrl(resolved.toString(), allowApiHost = allowApiHost)
                continue
            }
            require(code in 200..299) {
                connection.disconnect()
                Localization.format("The update service returned HTTP {0}.", code)
            }
            return connection
        }
        error(Localization.t("The update service redirected too many times."))
    }

    @Suppress("DEPRECATION")
    private fun validatePackage(context: Context, apk: File, expectedVersion: String) {
        val manager = context.packageManager
        val archive = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> {
                manager.getPackageArchiveInfo(apk.path, PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()))
            }
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P -> {
                manager.getPackageArchiveInfo(apk.path, PackageManager.GET_SIGNING_CERTIFICATES)
            }
            else -> {
                manager.getPackageArchiveInfo(apk.path, PackageManager.GET_SIGNATURES)
            }
        } ?: error(Localization.t("Android could not read the downloaded update package."))
        require(archive.packageName == context.packageName) { Localization.t("The downloaded update is not Paxclip.") }
        require(archive.versionName == expectedVersion) { Localization.t("The downloaded update has the wrong version.") }

        val installed = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> {
                manager.getPackageInfo(context.packageName, PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()))
            }
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P -> {
                manager.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
            }
            else -> {
                manager.getPackageInfo(context.packageName, PackageManager.GET_SIGNATURES)
            }
        }
        fun signerDigests(info: android.content.pm.PackageInfo): Set<String> {
            val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val signingInfo = info.signingInfo ?: return emptySet()
                if (signingInfo.hasMultipleSigners()) signingInfo.apkContentsSigners else signingInfo.signingCertificateHistory
            } else {
                info.signatures
            }
            return signatures.orEmpty().mapTo(mutableSetOf()) { signature ->
                MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
                    .joinToString("") { "%02x".format(it) }
            }
        }
        require(signerDigests(installed).intersect(signerDigests(archive)).isNotEmpty()) {
            Localization.t("The downloaded update was not signed by the installed Paxclip application.")
        }
    }
}

@Serializable
private data class GithubRelease(
    @SerialName("tag_name") val tagName: String,
    val draft: Boolean = false,
    val prerelease: Boolean = false,
    val assets: List<GithubAsset> = emptyList()
)

@Serializable
private data class GithubAsset(
    val name: String,
    @SerialName("browser_download_url") val downloadUrl: String,
    val digest: String? = null
)
