package me.onj.clipman.filetransfer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress

class FileTransferLocalNetworkPolicyTest {
    @Test
    fun allowsLoopbackPrivateLinkLocalUlaAndTunnelRanges() {
        val allowed = listOf(
            "127.0.0.1",
            "127.10.20.30",
            "10.0.0.1",
            "172.16.0.1",
            "172.31.255.254",
            "192.168.1.42",
            "169.254.10.20",
            "100.64.0.1",
            "100.127.255.254",
            "::1",
            "fe80::1",
            "fe80::1ff:fe23:4567:890a%wlan0",
            "fd12:3456:789a::1",
            "fc00::1",
            "::ffff:192.168.1.10",
            "::ffff:10.0.0.5"
        )
        for (host in allowed) {
            assertTrue("Expected $host to be allowed", FileTransferLocalNetworkPolicy.isAllowedLiteral(host))
        }
    }

    @Test
    fun rejectsPublicUnspecifiedBroadcastAndMulticastAddresses() {
        val rejected = listOf(
            "",
            "0.0.0.0",
            "8.8.8.8",
            "1.1.1.1",
            "172.15.255.255",
            "172.32.0.1",
            "100.63.255.255",
            "100.128.0.1",
            "224.0.0.251",
            "255.255.255.255",
            "::",
            "2606:4700:4700::1111",
            "ff02::fb",
            "::ffff:8.8.8.8",
            "example.com"
        )
        for (host in rejected) {
            assertFalse("Expected $host to be rejected", FileTransferLocalNetworkPolicy.isAllowedLiteral(host))
        }
    }

    @Test
    fun resolveAllowedAddressAcceptsLocalLiteralAndRejectsPublicLiteral() {
        val local = FileTransferLocalNetworkPolicy.resolveAllowedAddress("[::1]")
        assertEquals(InetAddress.getByName("::1"), local)

        var rejectedPublic = false
        try {
            FileTransferLocalNetworkPolicy.resolveAllowedAddress("8.8.8.8")
        } catch (_: IllegalArgumentException) {
            rejectedPublic = true
        }
        assertTrue("Expected 8.8.8.8 to throw IllegalArgumentException", rejectedPublic)
    }

    @Test
    fun decodeAnnouncementRejectsPublicIpAddressEvenInDnsPacket() {
        val deviceId = "did:clipman:cert:" + "a".repeat(32)
        val pin = "a".repeat(64)
        val packet = FileTransferDns.encodeAnnouncement(
            port = 45678,
            deviceId = deviceId,
            deviceName = "Public Peer",
            certificatePin = pin,
            ipv4Address = "8.8.8.8"
        )

        val rejected = FileTransferDns.decodeAnnouncement(packet, packet.size, "8.8.8.8")
        assertNull("mDNS/UDP decoder must drop announcements with only public IPs", rejected)

        val localPacket = FileTransferDns.encodeAnnouncement(
            port = 45678,
            deviceId = deviceId,
            deviceName = "Lan Peer",
            certificatePin = pin,
            ipv4Address = "192.168.1.42"
        )
        val accepted = FileTransferDns.decodeAnnouncement(localPacket, localPacket.size, "192.168.1.42")
        assertNotNull("mDNS/UDP decoder must accept RFC1918 LAN IPv4", accepted)
        assertEquals("192.168.1.42", accepted!!.address)
    }
}
