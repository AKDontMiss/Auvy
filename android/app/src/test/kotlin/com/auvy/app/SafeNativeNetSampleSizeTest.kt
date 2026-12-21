package com.auvy.app

import java.net.InetAddress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SafeNativeNetSampleSizeTest {

    @Test
    fun normalSquareArtworkPreservesCrispTarget() {
        // 1200x1200 with maxDim=400 -> sample 2 (decoded 600x600)
        assertEquals(2, SafeNativeNet.computeSampleSize(1200, 1200, 400))
        // 400x400 with maxDim=400 -> sample 1 (decoded 400x400)
        assertEquals(1, SafeNativeNet.computeSampleSize(400, 400, 400))
    }

    @Test
    fun extremeAspectRatioImageIsBounded() {
        // 10000x100 with maxDim=400 used to stay at sample=1 (10000 px wide).
        // Now longest edge / sample must stay <= maxDim * 2 (800 px).
        val sample = SafeNativeNet.computeSampleSize(10_000, 100, 400)
        assertTrue("expected power-of-two downsampling, got $sample", sample >= 16)
        assertTrue("decoded longest edge must stay <= 800", 10_000 / sample <= 800)
    }

    @Test
    fun invalidDimensionsReturnOne() {
        assertEquals(1, SafeNativeNet.computeSampleSize(0, 500, 400))
        assertEquals(1, SafeNativeNet.computeSampleSize(500, -1, 400))
        assertEquals(1, SafeNativeNet.computeSampleSize(500, 500, 0))
    }

    @Test
    fun ipv6Nat64And6to4PrivateEmbeddingsAreBlocked() {
        // NAT64 well-known prefix embedding 127.0.0.1 and 169.254.169.254
        assertFalse(SafeNativeNet.isPublicAddress(InetAddress.getByName("64:ff9b::127.0.0.1")))
        assertFalse(SafeNativeNet.isPublicAddress(InetAddress.getByName("64:ff9b::169.254.169.254")))
        assertFalse(SafeNativeNet.isPublicAddress(InetAddress.getByName("64:ff9b::10.0.0.1")))
        // 6to4 embedding 127.0.0.1 and 192.168.1.1
        assertFalse(SafeNativeNet.isPublicAddress(InetAddress.getByName("2002:7f00:0001::1")))
        assertFalse(SafeNativeNet.isPublicAddress(InetAddress.getByName("2002:c0a8:0101::1")))
        // Public IPv4 embedded in NAT64 / 6to4 stays allowed
        assertTrue(SafeNativeNet.isPublicAddress(InetAddress.getByName("64:ff9b::8.8.8.8")))
        assertTrue(SafeNativeNet.isPublicAddress(InetAddress.getByName("2002:0808:0808::1")))
    }
}
