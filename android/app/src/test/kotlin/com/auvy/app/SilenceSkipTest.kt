package com.auvy.app

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.exoplayer.audio.SilenceSkippingAudioProcessor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.roundToInt
import kotlin.math.sin

class SilenceSkipTest {

    private val rate = 48000
    private val chunkFrames = 1024

    private fun configured(p: SilenceSkippingAudioProcessor): SilenceSkippingAudioProcessor {
        p.configure(AudioProcessor.AudioFormat(rate, 2, C.ENCODING_PCM_16BIT))
        p.setEnabled(true)
        p.flush()
        return p
    }

    /** [seconds] of a stereo signal: a sine at half scale, or digital silence. */
    private fun signal(seconds: Double, loud: Boolean): ShortArray {
        val frames = (rate * seconds).toInt()
        val out = ShortArray(frames * 2)
        if (loud) {
            for (i in 0 until frames) {
                val v = (0.5 * 32767 * sin(2 * PI * 440.0 * i / rate)).roundToInt().toShort()
                out[2 * i] = v
                out[2 * i + 1] = v
            }
        }
        return out
    }

    /** Feeds [samples] in decoder-sized chunks; returns the frames that came out. */
    private fun feed(p: AudioProcessor, samples: ShortArray, endOfStream: Boolean): Long {
        var outFrames = 0L
        var at = 0
        while (at < samples.size) {
            val n = minOf(chunkFrames * 2, samples.size - at)
            val input = ByteBuffer.allocateDirect(n * 2).order(ByteOrder.nativeOrder())
            for (k in 0 until n) input.putShort(samples[at + k])
            input.flip()
            while (input.hasRemaining()) {
                p.queueInput(input)
                outFrames += p.output.remaining() / 4
            }
            at += n
        }
        if (endOfStream) {
            p.queueEndOfStream()
            outFrames += p.output.remaining() / 4
        }
        return outFrames
    }

    /** A song ending in [tailSeconds] of silence, as it reaches the processor. */
    private fun song(p: AudioProcessor, tailSeconds: Double): Long {
        val music = signal(3.0, loud = true)
        val tail = signal(tailSeconds, loud = false)
        return feed(p, music + tail, endOfStream = true)
    }

    @Test
    fun theOldSettingsFailOnALongSilence() {
        // Half a second kept with a one-second window: the processor's padding
        // does not fit, and its assertion throws inside the player.
        val p = configured(SilenceSkip.unchecked(minSilenceUs = 1_000_000L, maxKeepUs = 500_000L))
        try {
            song(p, tailSeconds = 4.0)
            fail("expected the processor's assertion to fail")
        } catch (_: IllegalStateException) {
        }
    }

    @Test
    fun aSilentEndingIsShortenedWithoutFailing() {
        val p = configured(SilenceSkip.processor())
        val out = song(p, tailSeconds = 4.0)
        val music = 3L * rate
        // The music comes through whole and about a second of the gap is kept.
        assertTrue("music cut: $out frames", out >= music)
        assertTrue("silence not shortened: $out frames", out <= music + (1.3 * rate).toLong())
    }

    @Test
    fun aLongGapMidSongIsShortenedWithoutFailing() {
        val p = configured(SilenceSkip.processor())
        val samples = signal(2.0, true) + signal(6.0, false) + signal(2.0, true)
        val out = feed(p, samples, endOfStream = true)
        assertTrue("music cut: $out frames", out >= 4L * rate)
        assertTrue("gap not shortened: $out frames", out <= 4L * rate + (1.3 * rate).toLong())
    }

    @Test
    fun aShortQuietPassIsLeftAlone() {
        val p = configured(SilenceSkip.processor())
        val samples = signal(2.0, true) + signal(0.8, false) + signal(2.0, true)
        val out = feed(p, samples, endOfStream = true)
        assertEquals((4.8 * rate).toLong(), out)
    }

    @Test
    fun aMaximumBelowTheWindowIsRefused() {
        try {
            SilenceSkip.processor(minSilenceUs = 1_000_000L, maxKeepUs = 500_000L)
            fail("expected a refusal")
        } catch (_: IllegalArgumentException) {
        }
    }
}
