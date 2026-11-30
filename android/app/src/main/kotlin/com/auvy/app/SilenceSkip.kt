package com.auvy.app

import androidx.media3.exoplayer.audio.SilenceSkippingAudioProcessor

/**
 * "Skip silence" that skips only silence. ExoPlayer's defaults treat anything
 * under about -30 dBFS for 0.15 s as silent, which sped through quiet
 * fade-outs and soft outros. Here the audio must stay under -60 dBFS (a level
 * of 33 of 32767: nothing you would hear) for a whole second before it is
 * shortened.
 *
 * The processor keeps half of [MIN_SILENCE_US] before a gap (fading out) and
 * half after it (fading in), and asserts that this padding fits inside
 * [MAX_KEEP_US]. With a smaller maximum the assertion fails on the second
 * buffer of any long silence: the player stops with a runtime error, which at
 * a song's silent ending replayed the end of the song before moving on. So
 * the maximum is the window itself, and about a second of each gap remains.
 */
object SilenceSkip {
    const val MIN_SILENCE_US = 1_000_000L
    const val MAX_KEEP_US = MIN_SILENCE_US
    const val RETENTION_RATIO = 0.2f
    const val THRESHOLD_LEVEL: Short = 33

    fun processor(
        minSilenceUs: Long = MIN_SILENCE_US,
        maxKeepUs: Long = MAX_KEEP_US,
    ): SilenceSkippingAudioProcessor {
        require(maxKeepUs >= minSilenceUs) {
            "maxKeepUs must cover the processor's padding (minSilenceUs)"
        }
        return unchecked(minSilenceUs, maxKeepUs)
    }

    /** The processor without the check above; tests use it to show the failure. */
    internal fun unchecked(minSilenceUs: Long, maxKeepUs: Long) =
        SilenceSkippingAudioProcessor(
            minSilenceUs,
            RETENTION_RATIO,
            maxKeepUs,
            /* minVolumeToKeepPercentageWhenMuting = */ 0,
            THRESHOLD_LEVEL,
        )
}
