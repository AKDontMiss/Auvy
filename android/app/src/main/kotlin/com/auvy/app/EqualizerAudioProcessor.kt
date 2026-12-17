package com.auvy.app

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Auvy's equalizer: five bands, computed inside the player's own audio chain.
 *
 * Not the system's `android.media.audiofx.Equalizer` on the player's audio
 * session: on some phones that is the maker's effect library, which also runs
 * the phone's own sound effects, and over Bluetooth with those effects on the
 * music goes silent while it is enabled (the speaker is fine). Done here, the
 * equalizer is the same on every phone and every output.
 *
 * Five peaking filters at the system equalizer's centres (60, 230, 910, 3600 and
 * 14000 Hz) and its band width (Q 0.96), so saved bands sound as they were tuned.
 * Boosts lower the whole signal by the largest boost first, as the system one
 * did, so a boosted band gets louder against the rest instead of clipping.
 *
 * Off is the same filters at 0 dB, which pass audio through exactly: switching
 * never clicks. The level change of a boost is ramped in over 15 ms.
 *
 * Settings arrive from the method channel ([set]) and are read on the playback
 * thread as one snapshot. Audio offload bypasses every processor in the chain;
 * it is not enabled.
 */
class EqualizerAudioProcessor : BaseAudioProcessor() {

    private class Settings(val gainsDb: DoubleArray, val preGain: Double)

    companion object {
        /** Band centres in Hz: the same five the system equalizer offered. */
        val CENTRES_HZ = doubleArrayOf(60.0, 230.0, 910.0, 3600.0, 14000.0)

        /** Band width, as the system equalizer's (NXP bundle, Q 0.96). */
        const val Q = 0.96

        private const val RAMP_SECONDS = 0.015

        /** Filter state below this is treated as settled (silence). */
        private const val SETTLED = 1e-12

        private val FLAT = Settings(DoubleArray(CENTRES_HZ.size), 1.0)

        /**
         * Normalised peaking-filter coefficients `[b0, b1, b2, a1, a2]` (RBJ audio
         * EQ cookbook). Null when the band can't be represented at [sampleRate]
         * (its centre is too close to Nyquist): that band is left out.
         */
        fun peakingCoefficients(centreHz: Double, gainDb: Double, q: Double, sampleRate: Double): DoubleArray? {
            if (sampleRate <= 0.0 || centreHz >= 0.45 * sampleRate) return null
            val a = 10.0.pow(gainDb / 40.0)
            val w0 = 2.0 * PI * centreHz / sampleRate
            val alpha = sin(w0) / (2.0 * q)
            val cosW0 = cos(w0)
            val a0 = 1.0 + alpha / a
            return doubleArrayOf(
                (1.0 + alpha * a) / a0,
                (-2.0 * cosW0) / a0,
                (1.0 - alpha * a) / a0,
                (-2.0 * cosW0) / a0,
                (1.0 - alpha / a) / a0,
            )
        }

        /** The linear gain applied before the filters: minus the largest boost. */
        fun preGainFor(gainsDb: DoubleArray): Double {
            var maxBoost = 0.0
            for (g in gainsDb) maxBoost = max(maxBoost, g)
            return 10.0.pow(-maxBoost / 20.0)
        }
    }

    @Volatile private var settings = FLAT

    // Playback-thread state.
    private var applied: Settings? = null
    private var sampleRate = 0
    private var channels = 0
    private var coeffs: Array<DoubleArray?> = arrayOfNulls(CENTRES_HZ.size)
    private var state = DoubleArray(0)  // [channel][band][z1, z2]
    private var gain = 1.0
    private var gainStep = 0.0
    private var targetGain = 1.0

    /** Called from the method channel. [bandsDb] is the five UI bands in dB. */
    fun set(enabled: Boolean, bandsDb: FloatArray) {
        settings = if (!enabled) {
            FLAT
        } else {
            val gains = DoubleArray(CENTRES_HZ.size) { i ->
                val raw = bandsDb.getOrElse(i) { 0f }
                if (raw.isFinite()) raw.coerceIn(-12f, 12f).toDouble() else 0.0
            }
            Settings(gains, preGainFor(gains))
        }
    }

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        // 16-bit and float PCM. Always active for those, so switching the
        // equalizer on later needs no new format; anything else (encoded
        // passthrough) leaves the processor inactive and the chain skips it.
        return if (inputAudioFormat.encoding == C.ENCODING_PCM_16BIT ||
            inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT) inputAudioFormat
        else AudioProcessor.AudioFormat.NOT_SET
    }

    override fun onFlush() {
        // A new format becomes active here, and a seek lands here too: start the
        // filters from silence at the (possibly new) sample rate.
        val format = inputAudioFormat
        sampleRate = format.sampleRate
        channels = max(1, format.channelCount)
        state = DoubleArray(channels * CENTRES_HZ.size * 2)
        applied = null
        val s = settings
        applySettings(s)
        gain = s.preGain
        gainStep = 0.0
    }

    override fun onReset() {
        state = DoubleArray(0)
        applied = null
        sampleRate = 0
        channels = 0
        gain = 1.0
        gainStep = 0.0
        targetGain = 1.0
    }

    private fun applySettings(s: Settings) {
        for (b in CENTRES_HZ.indices) {
            coeffs[b] = peakingCoefficients(CENTRES_HZ[b], s.gainsDb[b], Q, sampleRate.toDouble())
        }
        targetGain = s.preGain
        val rampFrames = max(1.0, RAMP_SECONDS * sampleRate)
        gainStep = (targetGain - gain) / rampFrames
        applied = s
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val remaining = inputBuffer.remaining()
        if (remaining == 0) return
        val s = settings
        if (s !== applied) applySettings(s)

        val out = replaceOutputBuffer(remaining)
        if (channels == 0 || (s === FLAT && gain == 1.0 && settled())) {
            out.put(inputBuffer)
            out.flip()
            return
        }

        val input = inputBuffer.order(ByteOrder.nativeOrder())
        val isFloat = inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT
        val bytesPerSample = if (isFloat) 4 else 2
        val frames = remaining / (bytesPerSample * channels)
        var pos = input.position()
        for (f in 0 until frames) {
            if (gainStep != 0.0) {
                gain += gainStep
                if ((gainStep > 0 && gain >= targetGain) || (gainStep < 0 && gain <= targetGain)) {
                    gain = targetGain
                    gainStep = 0.0
                }
            }
            for (ch in 0 until channels) {
                var x = if (isFloat) input.getFloat(pos).toDouble() else input.getShort(pos) / 32768.0
                pos += bytesPerSample
                x *= gain
                var z = (ch * CENTRES_HZ.size) * 2
                for (b in CENTRES_HZ.indices) {
                    val c = coeffs[b]
                    if (c != null) {
                        // Transposed direct form II.
                        val y = c[0] * x + state[z]
                        state[z] = c[1] * x - c[3] * y + state[z + 1]
                        state[z + 1] = c[2] * x - c[4] * y
                        x = y
                    }
                    z += 2
                }
                if (isFloat) {
                    out.putFloat(x.toFloat())
                } else {
                    // Filters ring past their peaks: clamp rather than wrap.
                    val v = (x * 32768.0).roundToInt().coerceIn(-32768, 32767)
                    out.putShort(v.toShort())
                }
            }
        }
        // Any trailing partial frame is passed on as it came.
        while (pos < input.limit()) {
            out.put(input.get(pos))
            pos++
        }
        inputBuffer.position(input.limit())
        out.flip()
    }

    /** True when the filters hold no audio, zeroing what's left below hearing. */
    private fun settled(): Boolean {
        for (v in state) if (abs(v) > SETTLED) return false
        java.util.Arrays.fill(state, 0.0)
        return true
    }
}
