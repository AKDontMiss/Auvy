package com.auvy.app

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

class EqualizerAudioProcessorTest {

    private val rate = 48000

    private fun processor(enabled: Boolean, bands: FloatArray): EqualizerAudioProcessor {
        val p = EqualizerAudioProcessor()
        p.set(enabled, bands)
        p.configure(AudioProcessor.AudioFormat(rate, 2, C.ENCODING_PCM_16BIT))
        p.flush()
        return p
    }

    /** One second of a stereo sine, 16-bit, at [amplitude] of full scale. */
    private fun sine(hz: Double, amplitude: Double): ShortArray {
        val frames = rate
        val out = ShortArray(frames * 2)
        for (i in 0 until frames) {
            val v = (amplitude * 32767 * sin(2 * PI * hz * i / rate)).roundToInt().toShort()
            out[2 * i] = v
            out[2 * i + 1] = v
        }
        return out
    }

    private fun run(p: EqualizerAudioProcessor, samples: ShortArray): ShortArray {
        val input = ByteBuffer.allocateDirect(samples.size * 2).order(ByteOrder.nativeOrder())
        for (s in samples) input.putShort(s)
        input.flip()
        p.queueInput(input)
        val output = p.output
        val result = ShortArray(output.remaining() / 2)
        for (i in result.indices) result[i] = output.getShort()
        return result
    }

    /** RMS of the left channel over the last half (past the filters' settling). */
    private fun rmsDb(samples: ShortArray): Double {
        var sum = 0.0
        var n = 0
        var i = samples.size / 2
        if (i % 2 == 1) i++
        while (i < samples.size) {
            val s = samples[i] / 32768.0
            sum += s * s
            n++
            i += 2
        }
        return 20 * log10(sqrt(sum / n))
    }

    @Test
    fun offPassesAudioThroughExactly() {
        val input = sine(1000.0, 0.5)
        assertArrayEquals(input, run(processor(false, floatArrayOf(6f, -6f, 3f, 0f, 12f)), input))
    }

    @Test
    fun flatBandsPassAudioThroughExactly() {
        val input = sine(440.0, 0.8)
        assertArrayEquals(input, run(processor(true, FloatArray(5)), input))
    }

    @Test
    fun aBoostLiftsItsBandAgainstTheRestWithoutClipping() {
        val bands = floatArrayOf(0f, 0f, 6f, 0f, 0f) // +6 dB at 910 Hz
        val atBand = rmsDb(run(processor(true, bands), sine(910.0, 0.9))) -
            rmsDb(sine(910.0, 0.9))
        val farAway = rmsDb(run(processor(true, bands), sine(60.0, 0.9))) -
            rmsDb(sine(60.0, 0.9))
        // The whole signal drops by the boost; the boosted band comes back to
        // where it was, so it is 6 dB louder than the rest and never clips.
        assertEquals(0.0, atBand, 0.3)
        assertEquals(-6.0, farAway, 0.5)
        // A +12 dB band played at its own frequency, near full scale: it comes
        // out at the level it went in, well short of the 16-bit limit.
        val boosted = run(processor(true, floatArrayOf(0f, 12f, 0f, 0f, 0f)), sine(230.0, 0.95))
        var peak = 0
        for (i in boosted.size / 2 until boosted.size) peak = max(peak, abs(boosted[i].toInt()))
        assertTrue("peak $peak", peak < 32500)
    }

    @Test
    fun aCutLowersItsBand() {
        val cut = rmsDb(run(processor(true, floatArrayOf(-12f, 0f, 0f, 0f, 0f)), sine(60.0, 0.5))) -
            rmsDb(sine(60.0, 0.5))
        assertEquals(-12.0, cut, 0.5)
    }

    @Test
    fun bandsTooCloseToNyquistAreLeftOut() {
        assertNull(EqualizerAudioProcessor.peakingCoefficients(14000.0, 6.0, 0.96, 22050.0))
        assertTrue(EqualizerAudioProcessor.peakingCoefficients(14000.0, 6.0, 0.96, 44100.0) != null)
    }

    @Test
    fun zeroDecibelsIsAnIdentityFilter() {
        val c = EqualizerAudioProcessor.peakingCoefficients(910.0, 0.0, 0.96, 48000.0)!!
        assertEquals(1.0, c[0], 0.0)
        assertEquals(c[3], c[1], 0.0)
        assertEquals(c[4], c[2], 0.0)
    }

    @Test
    fun preGainIsMinusTheLargestBoost() {
        assertEquals(1.0, EqualizerAudioProcessor.preGainFor(doubleArrayOf(-6.0, 0.0, -3.0, 0.0, 0.0)), 1e-12)
        assertEquals(0.5011872336, EqualizerAudioProcessor.preGainFor(doubleArrayOf(0.0, 6.0, 3.0, 0.0, 0.0)), 1e-9)
    }
}
