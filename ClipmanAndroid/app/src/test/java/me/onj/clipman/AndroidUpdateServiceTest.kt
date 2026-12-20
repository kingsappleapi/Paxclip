package me.onj.clipman

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidUpdateServiceTest {
    @Test
    fun semanticVersionsCompareNumerically() {
        assertTrue(AndroidUpdateService.compareVersions("2.1.0", "2.0.9") > 0)
        assertTrue(AndroidUpdateService.compareVersions("2.10.0", "2.9.9") > 0)
        assertEquals(0, AndroidUpdateService.compareVersions("2.1", "2.1.0"))
        assertTrue(AndroidUpdateService.compareVersions("v3.0.0", "2.99.99") > 0)
    }

    @Test(expected = IllegalArgumentException::class)
    fun prereleaseVersionIsNotAcceptedAsAStableUpdate() {
        AndroidUpdateService.compareVersions("2.1.0-beta", "2.0.9")
    }

    @Test
    fun onlyClientReleaseTagsAreAcceptedForAndroidUpdates() {
        assertEquals("2.5.1", AndroidUpdateService.clientVersionFromTag("v2.5.1"))
        assertEquals("2.5.1", AndroidUpdateService.clientVersionFromTag("V2.5.1"))
        assertEquals(null, AndroidUpdateService.clientVersionFromTag("server-v2.5.1"))
        assertEquals(null, AndroidUpdateService.clientVersionFromTag("cli-v2.5.1"))
        assertEquals(null, AndroidUpdateService.clientVersionFromTag("2.5.1-beta"))
    }

    @Test
    fun releasesApiPointsToPaxclipRepository() {
        assertEquals(
            "https://api.github.com/repos/kingscodesforyou/Paxclip/releases?per_page=30",
            AndroidUpdateService.RELEASES_API
        )
    }

    @Test
    fun updateUrlAllowsOnlyTrustedHttpsHosts() {
        AndroidUpdateService.validateUpdateUrl("https://github.com/kingscodesforyou/Paxclip/releases/download/v3.1.8/Paxclip-Android-3.1.8.apk")
        AndroidUpdateService.validateUpdateUrl("https://objects.githubusercontent.com/github-production-release-asset/test")
        AndroidUpdateService.validateUpdateUrl(AndroidUpdateService.RELEASES_API, allowApiHost = true)
        assertTrue(!AndroidUpdateService.isAllowedUpdateHost("evilgithub.com"))
        assertTrue(!AndroidUpdateService.isAllowedUpdateHost("github.com.evil.example"))
        assertTrue(!AndroidUpdateService.isAllowedUpdateHost("api.github.com", allowApiHost = false))
    }

    @Test(expected = IllegalArgumentException::class)
    fun updateUrlRejectsUntrustedHost() {
        AndroidUpdateService.validateUpdateUrl("https://example.com/Paxclip-Android-3.1.8.apk")
    }

    @Test(expected = IllegalArgumentException::class)
    fun updateUrlRejectsPlainHttp() {
        AndroidUpdateService.validateUpdateUrl("http://github.com/kingscodesforyou/Paxclip/releases/download/v3.1.8/Paxclip-Android-3.1.8.apk")
    }

    @Test
    fun sha256DigestValidationRequiresFullHexDigest() {
        val valid = "sha256:" + "a".repeat(64)
        assertEquals(valid, AndroidUpdateService.requireValidSha256Digest(valid.uppercase()))
    }

    @Test(expected = IllegalArgumentException::class)
    fun missingSha256DigestIsRejected() {
        AndroidUpdateService.requireValidSha256Digest(null)
    }

    @Test(expected = IllegalArgumentException::class)
    fun blankSha256DigestIsRejected() {
        AndroidUpdateService.requireValidSha256Digest("   ")
    }

    @Test(expected = IllegalArgumentException::class)
    fun malformedSha256DigestIsRejected() {
        AndroidUpdateService.requireValidSha256Digest("sha256:abcd")
    }
}
