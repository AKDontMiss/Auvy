package com.auvy.app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.URI
import java.net.URL

/**
 * Shared SSRF-safe, timeout-bounded, size-capped HTTP and bitmap helpers for
 * native Android surfaces (widgets, pinned shortcuts, What's New background
 * checks, and direct media streams).
 */
object SafeNativeNet {
    /** Fast syntactic check (safe to call on the main thread — no DNS lookup). */
    fun isPlausiblePublicHttpUrl(rawUrl: String): Boolean {
        val uri = try { URI(rawUrl.trim()) } catch (_: Exception) { return false }
        val scheme = uri.scheme?.lowercase() ?: return false
        if (scheme != "http" && scheme != "https") return false
        if (!uri.userInfo.isNullOrEmpty()) return false
        val host = uri.host?.lowercase()?.trimEnd('.') ?: return false
        if (host.isEmpty()) return false
        if (host == "localhost" || host.endsWith(".localhost") || host == "0.0.0.0") return false
        if (host.endsWith(".local") || host.endsWith(".internal") ||
            host.endsWith(".lan") || host.endsWith(".home") ||
            host.endsWith(".intranet") || host.endsWith(".corp") ||
            host.endsWith(".localdomain") || host == "metadata" ||
            host == "instance-data" || host.contains("metadata.google")
        ) return false
        // Reject literal IP addresses in private/loopback/link-local ranges syntactically.
        val unbracketed = host.removePrefix("[").removeSuffix("]")
        val isIpv6Literal = unbracketed.contains(':')
        if (unbracketed == "::1" || unbracketed == "::" ||
            unbracketed.startsWith("127.") || unbracketed.startsWith("10.") ||
            unbracketed.startsWith("192.168.") || unbracketed.startsWith("169.254.") ||
            unbracketed.startsWith("0.") ||
            Regex("^172\\.(1[6-9]|2\\d|3[01])\\.").containsMatchIn(unbracketed) ||
            Regex("^100\\.(6[4-9]|[7-9]\\d|1[01]\\d|12[0-7])\\.").containsMatchIn(unbracketed) ||
            (isIpv6Literal && (
                unbracketed.startsWith("fc") || unbracketed.startsWith("fd") ||
                unbracketed.startsWith("fe8") || unbracketed.startsWith("fe9") ||
                unbracketed.startsWith("fea") || unbracketed.startsWith("feb") ||
                unbracketed.startsWith("::ffff:")))
        ) return false
        return true
    }

    /** Full SSRF check including DNS resolution (must be called off the main thread). */
    fun isPublicHttpUrl(rawUrl: String): Boolean {
        if (!isPlausiblePublicHttpUrl(rawUrl)) return false
        val uri = try { URI(rawUrl.trim()) } catch (_: Exception) { return false }
        val host = uri.host?.trimEnd('.') ?: return false
        val addrs = try { InetAddress.getAllByName(host) } catch (_: Exception) { return false }
        if (addrs.isEmpty()) return false
        for (addr in addrs) {
            if (!isPublicAddress(addr)) return false
        }
        return true
    }

    fun isPublicAddress(addr: InetAddress): Boolean {
        if (addr.isAnyLocalAddress || addr.isLoopbackAddress ||
            addr.isLinkLocalAddress || addr.isSiteLocalAddress ||
            addr.isMulticastAddress
        ) return false
        val raw = addr.address
        if (addr is Inet4Address && raw.size == 4) {
            val b0 = raw[0].toInt() and 0xFF
            val b1 = raw[1].toInt() and 0xFF
            if (b0 == 0 || b0 == 10 || b0 == 127) return false
            if (b0 == 100 && b1 in 64..127) return false // CGNAT
            if (b0 == 169 && b1 == 254) return false     // link-local
            if (b0 == 172 && b1 in 16..31) return false  // RFC1918
            if (b0 == 192 && b1 == 168) return false     // RFC1918
            if (b0 == 198 && (b1 == 18 || b1 == 19)) return false // benchmark
            if (b0 >= 224) return false                  // multicast / reserved
            return true
        }
        if (addr is Inet6Address && raw.size == 16) {
            val b0 = raw[0].toInt() and 0xFF
            val b1 = raw[1].toInt() and 0xFF
            if ((b0 and 0xFE) == 0xFC) return false      // fc00::/7 ULA
            if (b0 == 0xFE && (b1 and 0xC0) == 0x80) return false // fe80::/10 link-local
            if (b0 == 0xFE && (b1 and 0xC0) == 0xC0) return false // fec0::/10 site-local
            if (b0 == 0xFF) return false                 // multicast
            // Check IPv4-compatible / IPv4-mapped ::ffff:0:0/96
            var leadingZeros = true
            for (i in 0 until 10) if (raw[i].toInt() != 0) { leadingZeros = false; break }
            if (leadingZeros) {
                val m10 = raw[10].toInt() and 0xFF
                val m11 = raw[11].toInt() and 0xFF
                if ((m10 == 0 && m11 == 0) || (m10 == 0xFF && m11 == 0xFF)) return false
            }
            // Check NAT64 well-known prefix (64:ff9b::/96) embedding an IPv4 address
            if (b0 == 0x00 && b1 == 0x64 &&
                (raw[2].toInt() and 0xFF) == 0xFF && (raw[3].toInt() and 0xFF) == 0x9B &&
                (4 until 12).all { raw[it].toInt() == 0 }
            ) {
                return isPublicIpv4Bytes(
                    raw[12].toInt() and 0xFF, raw[13].toInt() and 0xFF,
                    raw[14].toInt() and 0xFF, raw[15].toInt() and 0xFF,
                )
            }
            // Check 6to4 (2002::/16) embedding an IPv4 address in bytes 2..5
            if (b0 == 0x20 && b1 == 0x02) {
                return isPublicIpv4Bytes(
                    raw[2].toInt() and 0xFF, raw[3].toInt() and 0xFF,
                    raw[4].toInt() and 0xFF, raw[5].toInt() and 0xFF,
                )
            }
            return true
        }
        return false
    }

    private fun isPublicIpv4Bytes(b0: Int, b1: Int, b2: Int, b3: Int): Boolean {
        if (b0 == 0 || b0 == 10 || b0 == 127) return false
        if (b0 == 100 && b1 in 64..127) return false // CGNAT
        if (b0 == 169 && b1 == 254) return false     // link-local
        if (b0 == 172 && b1 in 16..31) return false  // RFC1918
        if (b0 == 192 && b1 == 168) return false     // RFC1918
        if (b0 == 198 && (b1 == 18 || b1 == 19)) return false // benchmark
        if (b0 >= 224) return false                  // multicast / reserved
        return true
    }

    /**
     * Fetches bytes from [rawUrl] with strict SSRF validation on every redirect
     * hop, connect/read timeouts, and a hard [maxBytes] cap. Must be called off
     * the main thread.
     */
    fun fetchBytesBounded(
        rawUrl: String,
        maxBytes: Int,
        timeoutMs: Int = 8_000,
        maxRedirects: Int = 5,
    ): ByteArray? {
        var current = rawUrl.trim()
        for (hop in 0..maxRedirects) {
            if (!isPublicHttpUrl(current)) return null
            val conn = (URL(current).openConnection() as? HttpURLConnection) ?: return null
            try {
                conn.instanceFollowRedirects = false
                conn.connectTimeout = timeoutMs
                conn.readTimeout = timeoutMs
                conn.setRequestProperty("User-Agent", "Auvy/1.0")
                val code = conn.responseCode
                if (code in 300..399) {
                    val loc = conn.getHeaderField("Location") ?: return null
                    val nextUrl = try { URI(current).resolve(loc).toString() } catch (_: Exception) { return null }
                    // Block silent HTTPS -> HTTP protocol downgrades on redirects.
                    if (current.startsWith("https://", ignoreCase = true) &&
                        nextUrl.startsWith("http://", ignoreCase = true)) {
                        return null
                    }
                    current = nextUrl
                    continue
                }
                if (code !in 200..299) return null
                val contentLength = conn.contentLengthLong
                if (contentLength > maxBytes.toLong()) return null
                conn.inputStream.use { input ->
                    val out = ByteArrayOutputStream(
                        if (contentLength in 1..maxBytes.toLong()) contentLength.toInt() else 16_384
                    )
                    val buf = ByteArray(16_384)
                    var total = 0
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        total += n
                        if (total > maxBytes) return null
                        out.write(buf, 0, n)
                    }
                    return out.toByteArray()
                }
            } catch (_: Exception) {
                return null
            } finally {
                conn.disconnect()
            }
        }
        return null
    }

    /**
     * Computes a power-of-two `inSampleSize` so normal images stay crisp around
     * [maxDim] on the short side while extreme-aspect-ratio images (e.g.
     * `10000 x 100`) are also bounded so neither edge exceeds `maxDim * 2`.
     */
    internal fun computeSampleSize(w: Int, h: Int, maxDim: Int): Int {
        if (w <= 0 || h <= 0 || maxDim <= 0) return 1
        var sample = 1
        while (
            ((w / (sample * 2)) >= maxDim && (h / (sample * 2)) >= maxDim) ||
            (maxOf(w, h) / sample) > maxDim * 2
        ) {
            sample *= 2
        }
        return sample
    }

    /**
     * Decodes a downsampled [Bitmap] bounded to roughly [maxDim] px on its
     * shortest edge (and at most `maxDim * 2` on its longest edge) so large or
     * extreme-aspect-ratio images cannot trigger OOM.
     */
    fun decodeSampledBitmap(bytes: ByteArray, maxDim: Int): Bitmap? {
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            val w = bounds.outWidth
            val h = bounds.outHeight
            if (w <= 0 || h <= 0) return null
            val opts = BitmapFactory.Options().apply { inSampleSize = computeSampleSize(w, h, maxDim) }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
        } catch (_: OutOfMemoryError) {
            null
        } catch (_: Exception) {
            null
        }
    }

    fun decodeSampledFile(path: String, maxDim: Int): Bitmap? {
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            val w = bounds.outWidth
            val h = bounds.outHeight
            if (w <= 0 || h <= 0) return null
            val opts = BitmapFactory.Options().apply { inSampleSize = computeSampleSize(w, h, maxDim) }
            BitmapFactory.decodeFile(path, opts)
        } catch (_: OutOfMemoryError) {
            null
        } catch (_: Exception) {
            null
        }
    }
}
