package com.auvy.app

import android.content.Context
import android.net.Uri
import android.media.audiofx.LoudnessEnhancer
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Metadata
import androidx.media3.extractor.metadata.icy.IcyInfo
import androidx.media3.extractor.metadata.icy.IcyHeaders
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.ContentMetadataMutations
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class NativePlayerManager(context: Context, private val channel: MethodChannel) {
    private val appContext = context.applicationContext
    private val isDebugBuild: Boolean =
        (appContext.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0

    companion object {
        // The single, process-wide ExoPlayer. Created once and reused across every
        // FlutterEngine / Activity recreation (rotation, returning from background,
        // theme change), so there are never two players alive playing over each
        // other.
        @Volatile private var sharedPlayer: ExoPlayer? = null

        /// The output the user pinned Auvy to, or -1 for "follow the system".
        /// Lives with the shared player because that is what it applies to.
        /// Deliberately NOT persisted across launches: a pin to a device that is
        /// no longer attached would leave the player aimed at nothing, and going
        /// silent after a restart is worse than re-picking.
        @Volatile private var sharedPreferredOutputId: Int = -1
        // The 2Hz position feed. Held as a field so it can be re-posted on demand
        // and, crucially, STOPPED. See startPositionTicks and the tick body.
        @Volatile private var positionTick: Runnable? = null
        @Volatile private var positionTicking: Boolean = false
        // The position feed's last two readings, kept for [recoverAudioJump]: where
        // the track was just before its audio jumped, whatever the player says after.
        @Volatile private var tickPosMs: Long = -1
        @Volatile private var tickAtMs: Long = 0
        @Volatile private var tickIndex: Int = -1
        @Volatile private var prevTickPosMs: Long = -1
        @Volatile private var prevTickAtMs: Long = 0
        @Volatile private var prevTickIndex: Int = -1
        // The item last put back after a jump: once per item, so a stream with a
        // real hole in it plays on instead of looping.
        @Volatile private var jumpRepairedItem: MediaItem? = null
        // Always points at the MOST RECENT channel, so the single listener /
        // position reporter report to the live engine after a recreation.
        @Volatile private var activeChannel: MethodChannel? = null

        /// Whether this process is playing or holding a queue (main thread). A
        /// process started by Android Auto or a media button has no activity,
        /// and retiring it after headless work would stop that playback.
        internal fun isPlayerActive(): Boolean {
            val p = sharedPlayer ?: return false
            return try {
                p.playWhenReady || p.playbackState != Player.STATE_IDLE
            } catch (_: Exception) {
                false
            }
        }

        /// Put a short diagnostic in the log Dart can export.
        ///
        /// android.util.Log only reaches logcat, while the log users export is built
        /// from Dart's print zone, so important native events (audio focus changes,
        /// fatal stream refusals, network outages) are forwarded here.
        ///
        /// For rare, decisive events only: this crosses the platform channel and
        /// wakes the Dart isolate, so nothing per-chunk or per-tick belongs here.
        /// Best-effort: if there's no channel, the note is dropped.
        ///
        /// Always hops to the main thread, because a MethodChannel may only be
        /// invoked there and most callers run on ExoPlayer's playback or loader
        /// threads.
        internal fun noteToDart(msg: String) {
            mainHandler.post {
                try {
                    activeChannel?.invokeMethod("onNativeNote", mapOf("msg" to msg))
                } catch (_: Exception) {
                }
            }
        }
        private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
        /** One waveform decode at a time, off the main thread (see WaveformDecoder). */
        private val waveformExecutor = java.util.concurrent.ThreadPoolExecutor(
            1, 1, 60L, java.util.concurrent.TimeUnit.SECONDS, java.util.concurrent.LinkedBlockingQueue(),
        ) { r ->
            // Below playback and the UI; ended after a minute unused.
            Thread({
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND)
                r.run()
            }, "waveform")
        }.apply { allowCoreThreadTimeOut(true) }
        /** Bumped by every waveform request; a decode for an older one stops. */
        private val waveformRequest = java.util.concurrent.atomic.AtomicInteger()
        /** The instance whose channel is active, for work the position tick starts. */
        @Volatile private var latest: NativePlayerManager? = null

        /** Bumped by every playVideo; a fetch for an older one is dropped. */
        @Volatile private var playGeneration = 0

        /**
         * The song being fetched before it plays (see fetchThenPlay). Until its
         * file is ready the player still holds the previous song, as on iOS: a seek
         * asked for now is held for the new song, and play/pause only set the
         * intent it starts with.
         */
        @Volatile private var awaitingVideo: String? = null
        @Volatile private var awaitingPlay = false
        @Volatile private var heldStartMs = 0L

        /**
         * The song the player is reading while it is still fetched (see
         * fetchThenPlay and GrowingFileDataSource). Its fetch stays wanted while
         * this names it, paused or not: a stopped fetch would leave the player
         * waiting on half a file. Cleared when another song or source starts.
         */
        @Volatile private var streamingVideo: String? = null

        /**
         * Set while Auvy itself pauses the previous song for a song change (see
         * silencePreviousSong): that pause isn't the listener's, so Dart isn't
         * told the music stopped, and the new song's screen stays as it is.
         */
        @Volatile private var quietPause = false

        /**
         * The next song Dart named (setUpcoming or prewarmNext), whether it is queued
         * for a gapless change, and whether it still waits to be fetched whole in the
         * current one's last [PREFETCH_LEAD_MS] (prefetchIfDue). A fetch that
         * finishes after Dart named another song is kept on disk but not queued.
         */
        @Volatile private var upcomingWanted: String? = null
        @Volatile private var upcomingGapless = false
        @Volatile private var upcomingToFetch: String? = null

        /** As the iOS player's prefetchLeadSeconds. */
        private const val PREFETCH_LEAD_MS = 25_000L

        // "Pause when muted" watcher.
        // Android doesn't pause playback when the volume hits zero, so this watches
        // the MEDIA stream and tells Dart when it reaches 0. The pause itself is done
        // in Dart so the player state, media session and notification stay in sync.
        // Installed once per process (`volumeWatcher != null` guard) so an activity
        // recreation doesn't add a duplicate observer.
        @Volatile private var volumeWatcher: android.database.ContentObserver? = null
        @Volatile private var lastVolume: Int = -1

        private fun installVolumeWatcher(context: Context) {
            if (volumeWatcher != null) return
            val am = context.getSystemService(Context.AUDIO_SERVICE)
                as android.media.AudioManager
            lastVolume = try {
                am.getStreamVolume(android.media.AudioManager.STREAM_MUSIC)
            } catch (_: Exception) { -1 }

            val observer = object : android.database.ContentObserver(mainHandler) {
                override fun onChange(selfChange: Boolean) {
                    val vol = try {
                        am.getStreamVolume(android.media.AudioManager.STREAM_MUSIC)
                    } catch (_: Exception) { return }
                    val previous = lastVolume
                    lastVolume = vol
                    // Only the TRANSITION to zero counts. Firing on every change
                    // (or while already at zero) would pause repeatedly and fight
                    // a user who is deliberately turning it back up.
                    if (vol == 0 && previous != 0) {
                        activeChannel?.invokeMethod("onVolumeMuted", null)
                    }
                }
            }
            try {
                context.contentResolver.registerContentObserver(
                    android.provider.Settings.System.CONTENT_URI, true, observer)
                volumeWatcher = observer
            } catch (e: Exception) {
                android.util.Log.w("AuvyPlayer", "volume watcher failed: ${e.message}")
            }
        }

        // Track-transition wake locks.
        // The queue advance runs in Dart: ENDED → method channel → resolve the next
        // stream URL → play. With the screen off, ExoPlayer releases its own wake
        // lock at ENDED, and the device could suspend before Dart's advance ran.
        // These timed locks cover that gap; they're released as soon as the next
        // track reaches STATE_READY, or after 90s at most.
        @Volatile private var transitionWake: android.os.PowerManager.WakeLock? = null
        @Volatile private var transitionWifi: android.net.wifi.WifiManager.WifiLock? = null
        private val transitionRelease = Runnable { releaseTransitionLocks() }

        // App-managed audio focus.
        // ExoPlayer is built with handleAudioFocus=false and the app requests focus
        // itself, so it can decide per case: pause on a loss and resume on gain if
        // the loss was short (or a phone call) and nothing else is playing; duck on
        // CAN_DUCK. Call detection is best-effort via AudioManager.mode
        // (permission-free).
        @Volatile private var audioManager: android.media.AudioManager? = null
        @Volatile private var audioFocusRequest: android.media.AudioFocusRequest? = null
        // True once focus is held; guards against re-requesting every play tick.
        @Volatile private var hasAudioFocus = false
        // Paused because of a TRANSIENT loss (nav prompt / notification) —
        // auto-resume when focus returns. A permanent loss (another music app,
        // a video app taking full focus) clears this: the user resumes manually.
        @Volatile private var resumeOnFocusGain = false
        // When that transient loss happened, and whether a call was in progress
        // at the time. Both exist because "transient" is a claim the system makes
        // and does not keep. See the GAIN branch.
        @Volatile private var transientLossAtMs = 0L
        @Volatile private var lostToCall = false
        /// How long a transient loss may last and still be treated as one. Nav
        /// prompts and notification sounds are over in seconds; anything longer
        /// (e.g. Instagram taking transient focus per reel) means the user has moved
        /// on to another app.
        private const val TRANSIENT_RESUME_WINDOW_MS = 60_000L

        /// When Auvy last stopped sounding (elapsedRealtime). `isMusicActive()`
        /// counts Auvy's own output for a moment after it pauses, so "is another app
        /// playing" is only answered once that has passed. See otherAppIsPlaying.
        @Volatile private var lastStoppedAtMs = 0L
        private const val OWN_AUDIO_SETTLE_MS = 800L
        // The volume Dart last asked for (fade-in ramp / user setting). Focus
        // ducking drops to 0.2 then restores to THIS, so it never fights Dart's
        // volume state.
        @Volatile private var appVolume = 1.0f

        // Adaptive bitrate: the measurements Dart decides from
        /// media3's throughput estimator. See where it is built for why it is held.
        @Volatile private var bandwidthMeter:
            androidx.media3.exoplayer.upstream.DefaultBandwidthMeter? = null

        /// Mid-track buffer underruns since the counter was last read. Only stalls
        /// after playback is under way count; every track start buffers, and
        /// counting that would pin quality to the floor on a perfect connection.
        @Volatile private var stallCount = 0
        /// When the playhead last jumped for a seek, so its re-buffer is not a stall.
        @Volatile private var lastSeekAtMs = 0L

        private fun holdTransitionLocks(context: Context) {
            try {
                if (transitionWake == null) {
                    val pm = context.getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
                    transitionWake = pm.newWakeLock(
                        android.os.PowerManager.PARTIAL_WAKE_LOCK, "auvy:trackTransition"
                    ).apply { setReferenceCounted(false) }
                }
                if (transitionWifi == null) {
                    val wm = context.applicationContext
                        .getSystemService(Context.WIFI_SERVICE) as android.net.wifi.WifiManager
                    @Suppress("DEPRECATION")
                    transitionWifi = wm.createWifiLock(
                        android.net.wifi.WifiManager.WIFI_MODE_FULL_HIGH_PERF, "auvy:trackTransition"
                    ).apply { setReferenceCounted(false) }
                }
                transitionWake?.acquire(90_000L)
                if (transitionWifi?.isHeld != true) transitionWifi?.acquire()
                // WifiLock has no timeout of its own — mirror the wake lock's.
                mainHandler.removeCallbacks(transitionRelease)
                mainHandler.postDelayed(transitionRelease, 90_000L)
            } catch (e: Exception) {
                android.util.Log.e("AuvyPlayer", "transition lock acquire failed: ${e.message}")
            }
        }

        private fun releaseTransitionLocks() {
            try { mainHandler.removeCallbacks(transitionRelease) } catch (_: Exception) {}
            try { if (transitionWake?.isHeld == true) transitionWake?.release() } catch (_: Exception) {}
            try { if (transitionWifi?.isHeld == true) transitionWifi?.release() } catch (_: Exception) {}
        }

        // Fallback UA (matches the ANDROID stream client) if Dart doesn't supply one.
        private const val DEFAULT_UA =
            "com.google.android.youtube/20.10.38 (Linux; U; Android 14; en_US; Pixel 8 Pro Build/UD1A.231105.004) gzip"

        // Fetching YouTube audio.
        // A song is fetched whole to a file before it plays (TrackFetcher, see
        // fetchThenPlay). The fetch is never handed a fixed URL: a ResolvingDataSource
        // resolves it lazily, per 512 KB range, from this expiry-keyed cache, and asks
        // Dart to re-resolve when it expires, 403s or the network changes. A song that
        // can't be fetched, or is too long to fetch first, streams through the same
        // resolver over a media3 SimpleCache, so its replays and re-buffers read from
        // disk.
        private const val CHUNK_LENGTH = 512L * 1024

        /// videoId → contentLength of the format currently BEING PLAYED.
        ///
        /// SEPARATE FROM songUrlCache ON PURPOSE. The 403 path REMOVES the url
        /// cache entry before re-resolving, which is exactly when this value is
        /// needed — it is what tells Dart which format to hand back. Cleared only
        /// when a track actually starts, never by a failure.
        @JvmStatic
        val inUseContentLength = java.util.concurrent.ConcurrentHashMap<String, Long>()

        data class UrlEntry(
            val url: String,
            val userAgent: String,
            val contentLength: Long,
            val expiresAtMs: Long,
        )

        // videoId → resolved stream URL (+ expiry). Shared process-wide.
        @JvmStatic
        val songUrlCache = ConcurrentHashMap<String, UrlEntry>()

        /// Caps for the two static maps, so they can't grow for the life of the
        /// process (a URL plus user-agent is ~1.5 KB per track). Only the playing and
        /// upcoming tracks are ever read, so these limits are generous; they just
        /// make the ceiling finite. See pruneCaches for why the two differ.
        private const val MAX_URL_CACHE = 96
        private const val MAX_PIN_CACHE = 512

        /// Play-cache metadata key holding the contentLength of the format whose
        /// bytes are stored under a videoId. See reconcileCacheFormat. Named so it
        /// cannot collide with media3's own keys.
        private const val META_FORMAT_CLEN = "auvy_format_clen"


        /// How many 403 retries reuse the SAME cached URL before escalating to a
        /// re-resolve. A URL with hours of validity left is not the reason a
        /// mid-file range was refused, and handing each retry a brand-new URL is
        /// actively worse. See the 403 branch in `resilientPolicy`.
        private const val SAME_URL_403_RETRIES = 4

        /// How many FRESH-url attempts a 403 gets before handing over to Dart.
        ///
        /// Kept small on purpose: each one is a full resolve, and if three
        /// different URLs are all refused then the URL is not the problem. See the
        /// give-up branch in getRetryDelayMsFor for the arithmetic.
        private const val MAX_403_ESCALATIONS = 3

        // The videoId of the range currently being loaded, so the load-error
        // policy can drop the RIGHT cache entry on a 403 (forces a fresh resolve
        // on the retry). Single active track load at a time, so a field suffices.
        @Volatile private var currentResolveKey: String? = null

        // media3 play-cache (LRU) for what streams instead of being fetched first
        // (a song that couldn't be fetched, a long one). Singleton per process
        // (SimpleCache refuses a second instance on the same dir). Only caches bytes
        // actually streamed, never a speculative download.
        @Volatile private var playerCache: SimpleCache? = null
        private const val PLAYER_CACHE_BYTES = 512L * 1024 * 1024  // 512 MB LRU
        /** Single-thread I/O executor for SimpleCache init and format reconciliation off Main Thread. */
        private val cacheExecutor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
            Thread(r, "auvy-cache-io").apply { isDaemon = true }
        }
        /** Process-level detach watcher so recreating NativePlayerManager never leaks callbacks. */
        @Volatile private var outputDetachWatcher: android.media.AudioDeviceCallback? = null
        /** Whether audio focus currently requests ducking (so setVolume/normalization stay ducked). */
        @Volatile private var isDucked = false

        private fun getPlayerCache(context: Context): SimpleCache {
            playerCache?.let { return it }
            synchronized(this) {
                playerCache?.let { return it }
                // The stream cache lives in cacheDir, not filesDir: it's a re-downloadable
                // LRU buffer, so Android should report it as Cache, "Clear cache" should
                // clear it, and the system may reclaim it under storage pressure. (The Dart
                // audio cache of tracks the user chose to keep stays in app data.) The old
                // filesDir copy is deleted below; the moved cache simply starts cold.
                val legacy = File(context.filesDir, "auvy_stream_cache")
                if (legacy.exists()) {
                    try { legacy.deleteRecursively() } catch (_: Exception) {}
                }
                val dir = File(context.cacheDir, "auvy_stream_cache")
                val evictor = LeastRecentlyUsedCacheEvictor(PLAYER_CACHE_BYTES)
                val db = StandaloneDatabaseProvider(context.applicationContext)
                val cache = SimpleCache(dir, evictor, db)
                playerCache = cache
                return cache
            }
        }

        /// Compute the URL's own expiry from its `expire=<epoch seconds>` param
        /// (googlevideo). Falls back to +5 min when absent so it is still re-resolved.
        private fun expiryFromUrl(url: String): Long {
            return try {
                val exp = Uri.parse(url).getQueryParameter("expire")?.toLongOrNull()
                if (exp != null) exp * 1000L else System.currentTimeMillis() + 5 * 60_000L
            } catch (_: Exception) {
                System.currentTimeMillis() + 5 * 60_000L
            }
        }

        // DSP state (shared, survives NativePlayerManager recreation). The
        // equalizer and the level meter live in the shared player's audio chain
        // (see the renderers factory where the player is built). Pitch/speed go
        // straight into PlaybackParameters (kept in sync so setting one preserves
        // the other).

        /// The equalizer, computed in the player itself rather than the system's
        /// session effect (see EqualizerAudioProcessor for why).
        val equalizerProcessor = EqualizerAudioProcessor()

        /// How loud the music is, for the player cover's glow. Measures only while
        /// Dart has metering on.
        val levelMeter = LevelMeterAudioProcessor()
        @Volatile private var eqEnabled = false
        private val eqBandsDb = FloatArray(5)  // dB per UI band: 60/230/910/3600/14000 Hz
        @Volatile private var currentPitch = 1.0f
        @Volatile private var currentSpeed = 1.0f

        // Volume normalization (LoudnessEnhancer)
        // Gain is expressed in MILLIBELS, computed in Dart from YouTube's own
        // audioConfig.loudnessDb for the track (see AudioService.resolveStream).
        // ±20 dB is plenty for real-world masters and
        // keeps a bad/absent loudness value from blowing the mix apart.
        const val MIN_GAIN_MB = -2000
        const val MAX_GAIN_MB = 2000
        @Volatile private var loudnessEnhancer: LoudnessEnhancer? = null
        @Volatile private var loudnessSessionId: Int = C.AUDIO_SESSION_ID_UNSET
        @Volatile private var normalizationEnabled = false
        @Volatile private var normalizationGainMb = 0

        /// (Re)attach the LoudnessEnhancer to [sessionId] and push the saved gain.
        /// Reuses the existing instance in place when the audio session has not changed,
        /// avoiding DSP teardown/recreation clicks on every track switch.
        private fun applyNormalization(sessionId: Int) {
            if (sessionId == C.AUDIO_SESSION_ID_UNSET || sessionId == 0 ||
                !normalizationEnabled || normalizationGainMb <= 0) {
                try { loudnessEnhancer?.release() } catch (_: Exception) {}
                loudnessEnhancer = null
                loudnessSessionId = C.AUDIO_SESSION_ID_UNSET
                return
            }
            val existing = loudnessEnhancer
            if (existing != null && loudnessSessionId == sessionId) {
                try {
                    existing.setTargetGain(normalizationGainMb)
                    existing.enabled = true
                    android.util.Log.i("AuvyPlayer",
                        "normalization gain=${normalizationGainMb}mB (reused session=$sessionId)")
                    return
                } catch (_: Exception) {
                    // Fall through to recreate if the native effect was invalidated.
                }
            }
            try { loudnessEnhancer?.release() } catch (_: Exception) {}
            loudnessEnhancer = null
            loudnessSessionId = C.AUDIO_SESSION_ID_UNSET
            try {
                val le = LoudnessEnhancer(sessionId)
                le.setTargetGain(normalizationGainMb)
                le.enabled = true
                loudnessEnhancer = le
                loudnessSessionId = sessionId
                android.util.Log.i("AuvyPlayer",
                    "normalization gain=${normalizationGainMb}mB (session=$sessionId)")
            } catch (e: Exception) {
                android.util.Log.e("AuvyPlayer", "LoudnessEnhancer init failed: ${e.message}")
                // Volume normalisation is now silently off. The setting still
                // reads as on, so without this the only symptom is that it
                // does nothing.
                noteToDart("volume normalisation unavailable on this device (${e.message})")
            }
        }

        /// The attenuation half of normalization: a NEGATIVE gain can't go through
        /// LoudnessEnhancer, so fold it into the player volume. Returns the scale to
        /// multiply the user's volume by (1.0 when boosting or disabled).
        fun normalizationVolumeScale(): Float {
            if (!normalizationEnabled || normalizationGainMb >= 0) return 1.0f
            return Math.pow(10.0, normalizationGainMb / 2000.0).toFloat().coerceIn(0.1f, 1.0f)
        }

        /// Pushes the saved switch and bands to the equalizer in the audio chain.
        /// It takes effect on the next buffer, whatever the audio session.
        private fun applyEqualizer() {
            equalizerProcessor.set(eqEnabled, eqBandsDb)
        }
    }

    // Non-null handle to the shared player for this instance's helpers.
    private val player: ExoPlayer

    /// Mirrors [sharedPreferredOutputId]. `ExoPlayer.preferredAudioDevice` has no
    /// getter, so this is the only record of the chosen output. Stored at process
    /// level (like the player itself) so a new manager after an engine reattach
    /// still knows it.
    private var preferredOutputId: Int
        get() = sharedPreferredOutputId
        set(value) { sharedPreferredOutputId = value }

    /// Drops the pin the moment the pinned device detaches, so audio falls back
    /// to the system route instead of being aimed at something that is gone.
    ///
    /// Unplugging headphones mid-track would otherwise leave the player pointed
    /// at a dead sink — silence with no visible cause and no way to recover
    /// except re-picking a device.
    private fun releasePinOnDetach(watch: Boolean) {
        try {
            val am = appContext.getSystemService(Context.AUDIO_SERVICE)
                as? android.media.AudioManager ?: return
            outputDetachWatcher?.let { am.unregisterAudioDeviceCallback(it) }
            outputDetachWatcher = null
            if (!watch) return
            val cb = object : android.media.AudioDeviceCallback() {
                override fun onAudioDevicesRemoved(
                    removed: Array<out android.media.AudioDeviceInfo>?
                ) {
                    val pinned = preferredOutputId
                    if (pinned < 0) return
                    if (removed?.any { it.id == pinned } == true) {
                        preferredOutputId = -1
                        try {
                            player.setPreferredAudioDevice(null)
                        } catch (_: Exception) {}
                        android.util.Log.i("AuvyPlayer",
                            "Pinned output detached — following the system again")
                    }
                }
            }
            am.registerAudioDeviceCallback(cb, android.os.Handler(android.os.Looper.getMainLooper()))
            outputDetachWatcher = cb
        } catch (_: Exception) {
        }
    }

    init {
        latest = this
        TrackFetcher.setUp(appContext)
        // Warm SimpleCache off the Main Thread so first stream resolution never
        // blocks UI frames on SQLite/filesystem initialization.
        cacheExecutor.execute {
            try { getPlayerCache(appContext) } catch (_: Exception) {}
        }
        // Latest channel always wins (callbacks below route to it).
        activeChannel = channel
        installVolumeWatcher(appContext)

        val existing = sharedPlayer
        if (existing == null) {
            // First creation — build the one player and install its listener +
            // position reporter EXACTLY ONCE.
            val loadControl = DefaultLoadControl.Builder()
                .setBufferDurationsMs(
                    /* minBufferMs = */ 25_000,
                    /* maxBufferMs = */ 60_000,
                    /* bufferForPlaybackMs = */ 2_500,
                    /* bufferForPlaybackAfterRebufferMs = */ 4_000
                )
                .setPrioritizeTimeOverSizeThresholds(true)
                .setBackBuffer(10_000, false)
                .build()
            // Audio attributes: USAGE_MEDIA keeps this on the MEDIA stream, fully
            // separate from the call's voice uplink — the person on the other end
            // of a phone call can NEVER hear this (they only hear the mic; the one
            // exception is acoustic bleed on speakerphone). Never use
            // USAGE_VOICE_COMMUNICATION here or it WOULD route into the call.
            val audioAttributes = AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                .build()
            // handleAudioFocus=false: focus is requested and handled by the app (see
            // the audio focus listener), not by ExoPlayer. setHandleAudioBecomingNoisy
            // still pauses when headphones or Bluetooth disconnect.
            // WAKE_MODE_NETWORK: hold a partial wake lock and Wi-Fi lock while playing,
            // so a stream keeps refilling and the next song's fetch (in the current one's
            // last seconds) keeps its connection with the screen off.
            // An explicit bandwidth meter, so Dart can read the measured throughput when
            // choosing a quality at resolve time (a much better signal than "Wi-Fi or
            // mobile?"). One per process, so the estimate isn't re-learned per player.
            val meter = androidx.media3.exoplayer.upstream.DefaultBandwidthMeter
                .Builder(appContext)
                .build()
            bandwidthMeter = meter
            // The default renderers with two additions to the audio chain: the
            // equalizer, then the level meter for the cover's glow (after it, so the
            // glow follows what's heard; the meter passes audio through untouched).
            // Silence skipping and speed stay where they were, after both. Audio
            // offload would bypass this chain; it isn't enabled.
            val renderers = object : androidx.media3.exoplayer.DefaultRenderersFactory(appContext) {
                override fun buildAudioSink(
                    context: Context,
                    enableFloatOutput: Boolean,
                    enableAudioTrackPlaybackParams: Boolean,
                ): androidx.media3.exoplayer.audio.AudioSink =
                    androidx.media3.exoplayer.audio.DefaultAudioSink.Builder(context)
                        .setEnableFloatOutput(enableFloatOutput)
                        .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                        .setAudioProcessorChain(
                            androidx.media3.exoplayer.audio.DefaultAudioSink.DefaultAudioProcessorChain(
                                arrayOf<androidx.media3.common.audio.AudioProcessor>(equalizerProcessor, levelMeter),
                                silenceSkipper(),
                                androidx.media3.common.audio.SonicAudioProcessor()))
                        .build()
            }
            val p = ExoPlayer.Builder(appContext, renderers)
                .setLoadControl(loadControl)
                .setBandwidthMeter(meter)
                .setAudioAttributes(audioAttributes, /* handleAudioFocus= */ false)
                .setHandleAudioBecomingNoisy(true)
                .setWakeMode(C.WAKE_MODE_NETWORK)
                .build()
            sharedPlayer = p
            player = p
            installPlayerInfra(p)
        } else {
            player = existing
        }

        // (Re)bind the latest channel's method handler to the shared player.
        bindMethodHandler()
    }

    /** "Skip silence" that skips only silence; see [SilenceSkip]. */
    private fun silenceSkipper() = SilenceSkip.processor()

    // Listener + position reporter — installed once on the single player; both
    // report to [activeChannel] so they follow the live engine after recreation.
    private fun installPlayerInfra(p: ExoPlayer) {
        // App-managed audio focus (see the companion-object block). Built once,
        // here, since this method runs exactly once per process.
        setupAudioFocus()
        p.addAnalyticsListener(object : androidx.media3.exoplayer.analytics.AnalyticsListener {
            override fun onAudioSinkError(
                eventTime: androidx.media3.exoplayer.analytics.AnalyticsListener.EventTime,
                audioSinkError: Exception,
            ) {
                val jump = audioSinkError as?
                    androidx.media3.exoplayer.audio.AudioSink.UnexpectedDiscontinuityException
                    ?: return
                recoverAudioJump(
                    p,
                    (jump.actualPresentationTimeUs - jump.expectedPresentationTimeUs) / 1000,
                    eventTime.windowIndex,
                )
            }

            // The decoder failing or being taken back is what came before the one
            // jump seen so far; logged so the next one shows its cause.
            override fun onAudioCodecError(
                eventTime: androidx.media3.exoplayer.analytics.AnalyticsListener.EventTime,
                audioCodecError: Exception,
            ) {
                android.util.Log.w("AuvyPlayer",
                    "audio decoder error at ${p.currentPosition}ms: ${audioCodecError.message}")
            }
        })
        p.addListener(object : Player.Listener {
            // Playback just started (or resumed) → grab audio focus so OTHER
            // media apps yield to Auvy, and so focus-change callbacks START
            // arriving (which is how Auvy pauses when THEY take over).
            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                // Log why playWhenReady changed (audio focus, headphones unplugged, remote
                // control, or Auvy's own Dart code), so "it paused by itself" can be diagnosed.
                val why = when (reason) {
                    Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST -> "USER_REQUEST (someone called play/pause — including our own Dart)"
                    Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS -> "AUDIO_FOCUS_LOSS (another app took the output)"
                    Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_BECOMING_NOISY -> "AUDIO_BECOMING_NOISY (output device went away)"
                    Player.PLAY_WHEN_READY_CHANGE_REASON_REMOTE -> "REMOTE (notification, watch, Auto, Assistant)"
                    Player.PLAY_WHEN_READY_CHANGE_REASON_END_OF_MEDIA_ITEM -> "END_OF_MEDIA_ITEM"
                    else -> "reason=$reason"
                }
                android.util.Log.i("AuvyPlayer", "playWhenReady=$playWhenReady — $why")
                // A pause the system made (output gone, remote) goes to the activity log
                // too; Auvy's own calls and track ends are already visible there.
                if (!playWhenReady &&
                    reason != Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST &&
                    reason != Player.PLAY_WHEN_READY_CHANGE_REASON_END_OF_MEDIA_ITEM) {
                    noteToDart("paused by the system — $why")
                }
                if (playWhenReady) requestAudioFocusIfNeeded()
            }

            // Log playback suppression: media3 can silence audio while playWhenReady
            // stays true (only isPlaying flips), e.g. on a transient focus loss or a
            // momentarily invalid route during a Bluetooth codec switch. Without this it
            // looks identical to a network rebuffer.
            override fun onPlaybackSuppressionReasonChanged(reason: Int) {
                val why = when (reason) {
                    Player.PLAYBACK_SUPPRESSION_REASON_NONE -> "NONE (audio resumed)"
                    Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS -> "TRANSIENT_AUDIO_FOCUS_LOSS (something else briefly took the output)"
                    Player.PLAYBACK_SUPPRESSION_REASON_UNSUITABLE_AUDIO_ROUTE -> "UNSUITABLE_AUDIO_ROUTE"
                    else -> "reason=$reason"
                }
                android.util.Log.i(
                    "AuvyPlayer",
                    "playback SUPPRESSED/restored — $why (playWhenReady=${p.playWhenReady} isPlaying=${p.isPlaying})"
                )
            }

            // Live streams do not seek, so a discontinuity on one means
            // something reconnected or the window slid. Names which, so a
            // rebuffer stops being indistinguishable from a suppression.
            override fun onPositionDiscontinuity(
                oldPosition: Player.PositionInfo,
                newPosition: Player.PositionInfo,
                reason: Int
            ) {
                val why = when (reason) {
                    Player.DISCONTINUITY_REASON_AUTO_TRANSITION -> "AUTO_TRANSITION"
                    Player.DISCONTINUITY_REASON_SEEK -> "SEEK"
                    Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT -> "SEEK_ADJUSTMENT"
                    Player.DISCONTINUITY_REASON_SKIP -> "SKIP"
                    Player.DISCONTINUITY_REASON_REMOVE -> "REMOVE"
                    Player.DISCONTINUITY_REASON_INTERNAL -> "INTERNAL (source reset — a live stream reconnecting looks like this)"
                    else -> "reason=$reason"
                }
                android.util.Log.i(
                    "AuvyPlayer",
                    "position discontinuity ${oldPosition.positionMs}ms -> ${newPosition.positionMs}ms — $why"
                )
                if (reason == Player.DISCONTINUITY_REASON_SEEK ||
                    reason == Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT) {
                    lastSeekAtMs = android.os.SystemClock.elapsedRealtime()
                }
                // The playhead just moved without playback moving it, which is
                // the one case the position feed cannot infer. While PLAYING
                // this is a no-op (the feed is already running); while PAUSED
                // it delivers exactly one update and stops again, so a scrub
                // with the track paused still reports where it actually landed.
                startPositionTicks()
            }
            override fun onPlayerError(error: PlaybackException) {
                android.util.Log.e("AuvyPlayer", "onPlayerError code=${error.errorCodeName} msg=${error.message} playWhenReady=${p.playWhenReady}")
                // A >20-minute track discovered to be too long to pre-fetch stops
                // GrowingFileDataSource right as fetchThenPlay's main-thread callback
                // hands it over to buildResolvingSource. Suppress the transient
                // FetchStoppedException so Dart doesn't start a duplicate heal.
                val activeStreaming = streamingVideo
                if (activeStreaming != null &&
                    activeStreaming == p.currentMediaItem?.mediaId &&
                    TrackFetcher.isLong(activeStreaming)) {
                    android.util.Log.i("AuvyPlayer", "suppressing onPlayerError during long-track streaming handover")
                    return
                }
                // A fetched file that can't be read (an I/O or parsing error) is
                // deleted, so the heal Dart starts fetches the song again rather
                // than replay the same file.
                if (error.errorCode in 2000..3999 &&
                    TrackFetcher.discardIfFetched(p.currentMediaItem?.localConfiguration?.uri)) {
                    if (isDebugBuild) {
                        android.util.Log.w("AuvyPlayer", "fetched file of ${p.currentMediaItem?.mediaId} unreadable; deleted")
                    } else {
                        android.util.Log.w("AuvyPlayer", "fetched file unreadable; deleted")
                    }
                }
                // Error recovery re-resolves over the network from Dart — keep
                // the CPU/WiFi up so the retry can actually run with screen off.
                holdTransitionLocks(appContext)
                activeChannel?.invokeMethod(
                    "onPlayerError",
                    mapOf(
                        "code" to error.errorCodeName,
                        "message" to (error.message ?: ""),
                        // The user's play/pause INTENT. ExoPlayer keeps playWhenReady
                        // across an error, but isPlaying went false the moment the
                        // buffer underran — often 10-30s BEFORE the error surfaces.
                        // Dart's self-heal must resume from this intent; deriving it
                        // from isPlaying reloaded the track paused ("stops mid-track").
                        "playWhenReady" to p.playWhenReady
                    )
                )
            }

            override fun onPlaybackStateChanged(state: Int) {
                val s = when (state) { 1 -> "IDLE"; 2 -> "BUFFERING"; 3 -> "READY"; 4 -> "ENDED"; else -> "?" }
                android.util.Log.i("AuvyPlayer", "state=$s")
                // Any move out of IDLE means there is a position to report again.
                // Idempotent, so this cannot stack duplicate tickers.
                if (state != Player.STATE_IDLE) startPositionTicks()
                // Forward mid-track stalls to Dart so the UI can say "reconnecting" rather
                // than showing a playing track with a frozen position (Dart decides whether
                // a stall lasts long enough to show). A stall is BUFFERING after the track is
                // under way while the user still wants it playing; track starts and seeks
                // also buffer and are excluded (see stallCount).
                val afterSeek =
                    android.os.SystemClock.elapsedRealtime() - lastSeekAtMs < 2_000L
                val midTrack = state == Player.STATE_BUFFERING &&
                    p.playWhenReady &&
                    p.currentPosition > 3_000L &&
                    !afterSeek
                if (midTrack) {
                    stallCount++
                    android.util.Log.i("AuvyPlayer",
                        "mid-track stall #$stallCount at ${p.currentPosition}ms " +
                            "(est ${bandwidthMeter?.bitrateEstimate ?: -1} bps)")
                }
                activeChannel?.invokeMethod(
                    "onBuffering",
                    mapOf(
                        "buffering" to (state == Player.STATE_BUFFERING),
                        "midTrack" to midTrack,
                    ))
                if (state == Player.STATE_ENDED && awaitingVideo != null) {
                    // The previous song ran out while the next one is being fetched: the
                    // fetched song starts on its own, so this end moves nothing on.
                    if (isDebugBuild) {
                        android.util.Log.i("AuvyPlayer", "previous song ended while $awaitingVideo is fetched; waiting for it")
                    }
                } else if (state == Player.STATE_ENDED) {
                    // Bridge the Dart-driven advance (see companion docs) BEFORE
                    // notifying, so the device can't suspend under the resolve.
                    holdTransitionLocks(appContext)
                    activeChannel?.invokeMethod("onTrackEnded", null)
                } else if (state == Player.STATE_READY) {
                    // Next track is loaded — ExoPlayer's own WAKE_MODE_NETWORK
                    // lock takes over from here.
                    releaseTransitionLocks()
                }
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                android.util.Log.i("AuvyPlayer", "isPlaying=$isPlaying playWhenReady=${p.playWhenReady} state=${p.playbackState}")
                if (!isPlaying) lastStoppedAtMs = android.os.SystemClock.elapsedRealtime()
                if (!isPlaying && quietPause) {
                    // The previous song, stopped for the song change: not a pause.
                    quietPause = false
                    return
                }
                // Belt and braces: play/pause can arrive without a state change
                // (e.g. resuming an already-READY item).
                if (isPlaying) startPositionTicks()
                activeChannel?.invokeMethod("onIsPlayingChanged", mapOf(
                    "isPlaying" to isPlaying,
                    "playWhenReady" to p.playWhenReady
                ))
            }

            override fun onMediaMetadataChanged(mediaMetadata: MediaMetadata) {
                val title = mediaMetadata.title?.toString()?.trim()
                val artist = mediaMetadata.artist?.toString()?.trim()
                val station = mediaMetadata.station?.toString()?.trim()
                val genre = mediaMetadata.genre?.toString()?.trim()
                if (!title.isNullOrEmpty() || !artist.isNullOrEmpty() || !station.isNullOrEmpty()) {
                    val streamTitle = if (!artist.isNullOrEmpty() && !title.isNullOrEmpty() && !title.contains(artist)) {
                        "$artist - $title"
                    } else {
                        title ?: artist
                    }
                    if (isDebugBuild) {
                        android.util.Log.i("AuvyPlayer", "ICY onMediaMetadataChanged: title='$streamTitle' station='$station'")
                    }
                    activeChannel?.invokeMethod("onIcyMetadata", mapOf(
                        "streamTitle" to streamTitle,
                        "stationName" to station,
                        "genre" to genre
                    ))
                }
            }

            override fun onMetadata(metadata: Metadata) {
                for (i in 0 until metadata.length()) {
                    val entry = metadata.get(i)
                    if (entry is IcyInfo) {
                        val title = entry.title?.trim()
                        if (!title.isNullOrEmpty()) {
                            if (isDebugBuild) {
                                android.util.Log.i("AuvyPlayer", "ICY onMetadata IcyInfo: title='$title'")
                            }
                            activeChannel?.invokeMethod("onIcyMetadata", mapOf(
                                "streamTitle" to title
                            ))
                        }
                    } else if (entry is IcyHeaders) {
                        if (isDebugBuild) {
                            android.util.Log.i("AuvyPlayer", "ICY onMetadata IcyHeaders: name='${entry.name}' bitrate='${entry.bitrate}'")
                        }
                        activeChannel?.invokeMethod("onIcyMetadata", mapOf(
                            "stationName" to entry.name?.trim(),
                            "genre" to entry.genre?.trim(),
                            "bitrate" to if (entry.bitrate > 0) "${entry.bitrate}" else null
                        ))
                    }
                }
            }

            // GAPLESS: ExoPlayer auto-advanced from the current item to the
            // pre-buffered upcoming one. A mid-playlist transition does NOT fire
            // STATE_ENDED, so this is the gapless hand-off signal. Tell Dart so it
            // syncs its queue pointer + records the play + enqueues the NEXT
            // upcoming — instead of Dart re-loading the next track (the gap). Then
            // trim the just-finished item to keep the window at [current, next].
            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                // Forward SEEK transitions too: advanceToUpcoming moves to the next item
                // deliberately, which raises REASON_SEEK rather than AUTO, and Dart must hear
                // about it to keep its queue in sync. An ordinary seek within a track raises
                // no transition, and seekToNextMediaItem is called from only one place.
                if ((reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
                        reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK) &&
                    mediaItem != null) {
                    val vid = mediaItem.mediaId
                    val prevStreaming = streamingVideo
                    if (prevStreaming != null && prevStreaming != vid) {
                        streamingVideo = null
                        TrackFetcher.abortIfUnwanted(prevStreaming)
                    }
                    if (upcomingWanted == vid) upcomingWanted = null
                    if (upcomingToFetch == vid) upcomingToFetch = null
                    if (isDebugBuild) {
                        android.util.Log.i("AuvyPlayer", "gapless auto-advance → $vid")
                    }
                    activeChannel?.invokeMethod("onNativeAutoAdvance", mapOf("videoId" to vid))
                    // DON'T trim the just-finished item here — mutating the
                    // playlist AT the transition instant caused a slight hitch.
                    // The trim happens mid-track in setUpcoming instead, so the
                    // gapless boundary itself is never disturbed.
                }
            }

            // The audio pipeline (and its session id) is (re)created here. The
            // equalizer lives in the audio chain and needs nothing; pitch/speed live
            // in PlaybackParameters and persist already.
            override fun onAudioSessionIdChanged(audioSessionId: Int) {
                // The LoudnessEnhancer binds to the session — re-attach it or
                // normalization silently stops after any session change.
                applyNormalization(audioSessionId)
            }
        })

        // The 2Hz position feed runs only while the playhead can move (playing, or
        // stalled while trying to play). A paused or idle player gets one final
        // update and the loop stops, so the main thread and Dart isolate can rest.
        //
        // The update is sent before deciding whether to re-post, so any trigger can
        // call startPositionTicks() and Dart always receives one current position,
        // even if the loop stops straight away (e.g. a seek while paused).
        //
        // Restarted by onIsPlayingChanged(true), any move out of IDLE in
        // onPlaybackStateChanged, and onPositionDiscontinuity. Restarting is
        // idempotent, so triggers can't stack duplicate tickers.
        positionTick = object : Runnable {
            override fun run() {
                val player = sharedPlayer
                if (player == null || player.playbackState == Player.STATE_IDLE) {
                    positionTicking = false
                    return
                }
                val dur = player.duration
                val posMs = player.currentPosition
                prevTickPosMs = tickPosMs
                prevTickAtMs = tickAtMs
                prevTickIndex = tickIndex
                tickPosMs = posMs
                tickAtMs = android.os.SystemClock.elapsedRealtime()
                tickIndex = player.currentMediaItemIndex
                if (dur != C.TIME_UNSET) latest?.prefetchIfDue(posMs, dur, player.isPlaying)
                activeChannel?.invokeMethod(
                    "onPosition",
                    mapOf(
                        "positionMs" to posMs,
                        "durationMs" to (if (dur == C.TIME_UNSET) 0L else dur),
                        "isPlaying" to player.isPlaying,
                        "playWhenReady" to player.playWhenReady,
                        // Which song this tick is about (Dart drops a tick for a
                        // song it has already moved on from).
                        "videoId" to (player.currentMediaItem?.mediaId ?: "")
                    )
                )
                // Moving = playing, or buffering while trying to play (playWhenReady). A
                // paused player that happens to be buffering (e.g. after sleep-at-end-of-
                // track pauses mid-buffer) can't produce a new position, so it stops the
                // loop. Suppression also lands here as not playing; lifting it fires
                // onIsPlayingChanged(true), which restarts the feed.
                val moving = player.isPlaying ||
                    (player.playWhenReady &&
                        player.playbackState == Player.STATE_BUFFERING)
                if (!moving) {
                    positionTicking = false
                    // Logs when the feed stops, once per transition: it confirms the loop is
                    // really idle and timestamps each pause.
                    android.util.Log.i(
                        "AuvyPlayer",
                        "position feed idle at ${player.currentPosition}ms " +
                            "(state=${player.playbackState}, playWhenReady=${player.playWhenReady})"
                    )
                    return
                }
                mainHandler.postDelayed(this, 500)
            }
        }
        startPositionTicks()
    }

    /// Puts the track back when its audio jumps ahead by itself.
    ///
    /// With the app in the background, Android can take the Opus decoder back
    /// ("Released by resource manager"); ExoPlayer makes a new one, and the first
    /// audio out of it can be the track's last moment, so most of the song was
    /// lost and the queue moved on. The audio sink
    /// reports a jump like that as an UnexpectedDiscontinuityException and carries
    /// on from the new time. A seek is an expected discontinuity, so this never
    /// fires for one.
    ///
    /// Forward jumps of 2 s or more only (small gaps are normal in some streams).
    /// Never on a live stream. Once per item, so a stream with a real hole in it
    /// plays on rather than looping. Only while the item that jumped is still
    /// playing. The target is where the position feed last had the track, moved on
    /// by the time since, because the player's own position may already have
    /// jumped with the audio.
    private fun recoverAudioJump(p: ExoPlayer, jumpMs: Long, windowIndex: Int) {
        if (jumpMs < 2_000L) return
        if (p.currentMediaItemIndex != windowIndex) {
            android.util.Log.w("AuvyPlayer",
                "audio jumped ${jumpMs}ms ahead, noticed after its track ended — left as is")
            return
        }
        val dur = p.duration
        if (p.isCurrentMediaItemLive || p.isCurrentMediaItemDynamic || dur == C.TIME_UNSET) return
        val item = p.currentMediaItem
        if (item != null && item === jumpRepairedItem) {
            android.util.Log.w("AuvyPlayer",
                "audio jumped ${jumpMs}ms ahead again on the same track — the stream " +
                    "itself skips here, so it plays on")
            return
        }
        val now = android.os.SystemClock.elapsedRealtime()
        if (tickIndex != windowIndex || tickPosMs < 0 || now - tickAtMs > 2_000L) {
            android.util.Log.w("AuvyPlayer",
                "audio jumped ${jumpMs}ms ahead with no recent position to go back to — left as is")
            return
        }
        val speed = p.playbackParameters.speed
        var baseMs = tickPosMs
        var atMs = tickAtMs
        // The feed may have ticked between the jump and this callback; then the
        // reading before it is the one from before the jump.
        val lastStep = (tickPosMs - prevTickPosMs) - ((tickAtMs - prevTickAtMs) * speed).toLong()
        if (prevTickIndex == windowIndex && prevTickPosMs >= 0 && lastStep > jumpMs / 2) {
            baseMs = prevTickPosMs
            atMs = prevTickAtMs
        }
        val targetMs = (baseMs + ((now - atMs) * speed).toLong())
            .coerceAtMost(maxOf(0L, dur - 1_000L))
            .coerceAtLeast(0L)
        jumpRepairedItem = item
        android.util.Log.w("AuvyPlayer",
            "audio jumped ${jumpMs}ms ahead without a seek (now at ${p.currentPosition}ms " +
                "of ${dur}ms) — put back to ${targetMs}ms")
        noteToDart("audio jumped ${jumpMs / 1000}s ahead by itself — put back to " +
            "${targetMs / 1000}s")
        p.seekTo(targetMs)
    }

    /// Begin (or continue) the 2Hz position feed. Idempotent.
    private fun startPositionTicks() {
        if (positionTicking) return
        val tick = positionTick ?: return
        positionTicking = true
        mainHandler.post(tick)
    }

    // Build the AudioManager + AudioFocusRequest + focus-change listener ONCE
    // (called from installPlayerInfra, which itself runs once per process).
    private fun setupAudioFocus() {
        val am = appContext.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
        audioManager = am
        val focusAttrs = android.media.AudioAttributes.Builder()
            .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
            .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val listener = android.media.AudioManager.OnAudioFocusChangeListener { change ->
            // Log every focus change before branching, so the log shows whether the
            // callback fired at all.
            android.util.Log.i("AuvyPlayer", "audiofocus change=" + change)
            mainHandler.post {
                val p = sharedPlayer ?: return@post
                when (change) {
                    // Permanent loss (another media app or call took full focus). Always pause;
                    // the user resumes manually.
                    android.media.AudioManager.AUDIOFOCUS_LOSS -> {
                        hasAudioFocus = false
                        // Back to full volume for the next play: cleared while
                        // ducked, the duck's 0.2 stayed on the player.
                        if (isDucked) p.volume = appVolume * normalizationVolumeScale()
                        isDucked = false
                        resumeOnFocusGain = false
                        awaitingPlay = false
                        if (p.playWhenReady) p.pause()
                        android.util.Log.i("AuvyPlayer", "audiofocus LOSS → pause (focus released)")
                        noteToDart("audio focus lost to another app — paused")
                    }
                    // Transient loss (nav prompt, short clip, phone call). Pause and remember
                    // to auto-resume; preserve an existing true flag across back-to-back transient losses.
                    android.media.AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                        hasAudioFocus = false
                        val pendingFetchPlay = awaitingVideo != null && awaitingPlay
                        resumeOnFocusGain = resumeOnFocusGain || p.playWhenReady || pendingFetchPlay
                        awaitingPlay = false
                        // Stamped so the GAIN branch can tell a momentary
                        // interruption from the user having moved on, and so a
                        // call, which legitimately runs long — is exempt.
                        transientLossAtMs = android.os.SystemClock.elapsedRealtime()
                        lostToCall = isPhoneCallActive()
                        if (p.playWhenReady) p.pause()
                        android.util.Log.i("AuvyPlayer", "audiofocus LOSS_TRANSIENT → pause (resume=$resumeOnFocusGain call=$lostToCall)")
                        noteToDart("audio focus lost briefly" +
                            (if (lostToCall) " to a call" else "") +
                            " — paused, will resume=$resumeOnFocusGain")
                    }
                    // Duckable loss (notification sound): lower the volume and keep playing.
                    // Never duck UP if the user's current effective volume is already below 0.2.
                    android.media.AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                        if (isPhoneCallActive()) return@post
                        isDucked = true
                        p.volume = minOf(0.2f, appVolume * normalizationVolumeScale())
                    }
                    // Focus back: un-duck to the app's real volume, and resume
                    // if it was paused for a transient loss.
                    android.media.AudioManager.AUDIOFOCUS_GAIN -> {
                        hasAudioFocus = true
                        isDucked = false
                        p.volume = appVolume * normalizationVolumeScale()
                        if (resumeOnFocusGain) {
                            resumeOnFocusGain = false
                            if (shouldResumeOnFocusGain()) {
                                if (awaitingVideo != null) {
                                    awaitingPlay = true
                                } else {
                                    p.play()
                                }
                                android.util.Log.i("AuvyPlayer", "audiofocus GAIN → resume")
                                noteToDart("audio focus regained — resumed")
                            }
                        }
                    }
                    else -> {
                        if (change < 0) {
                            hasAudioFocus = false
                            val pendingFetchPlay = awaitingVideo != null && awaitingPlay
                            resumeOnFocusGain = resumeOnFocusGain || p.playWhenReady || pendingFetchPlay
                            awaitingPlay = false
                            transientLossAtMs = android.os.SystemClock.elapsedRealtime()
                            lostToCall = isPhoneCallActive()
                            if (p.playWhenReady) p.pause()
                            android.util.Log.w("AuvyPlayer",
                                "audiofocus unhandled LOSS code=" + change +
                                    " → pause (resume=" + resumeOnFocusGain + ")")
                        } else {
                            hasAudioFocus = true
                            isDucked = false
                            p.volume = appVolume * normalizationVolumeScale()
                            if (resumeOnFocusGain) {
                                resumeOnFocusGain = false
                                if (shouldResumeOnFocusGain()) {
                                    if (awaitingVideo != null) awaitingPlay = true else p.play()
                                }
                            }
                            android.util.Log.i("AuvyPlayer",
                                "audiofocus unhandled GAIN code=" + change)
                        }
                    }
                }
            }
        }
        audioFocusRequest = android.media.AudioFocusRequest.Builder(
                android.media.AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(focusAttrs)
            .setOnAudioFocusChangeListener(listener, mainHandler)
            .setWillPauseWhenDucked(false) // we duck ourselves (above)
            .build()

        // Headphones gone while paused for a call or a clip: no resume when
        // focus comes back, or the music came out of the loudspeaker.
        // ExoPlayer's own becoming-noisy handling only pauses a player that is
        // playing, and this one was already paused for the loss. Registered
        // once per process, like the listener above.
        try {
            val noisy = object : android.content.BroadcastReceiver() {
                override fun onReceive(c: Context?, i: android.content.Intent?) {
                    if (i?.action != android.media.AudioManager.ACTION_AUDIO_BECOMING_NOISY) return
                    mainHandler.post {
                        if (resumeOnFocusGain || awaitingPlay) {
                            android.util.Log.i("AuvyPlayer",
                                "output gone during a focus loss — not resuming")
                        }
                        resumeOnFocusGain = false
                        if (!hasAudioFocus) awaitingPlay = false
                    }
                }
            }
            val filter = android.content.IntentFilter(
                android.media.AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            if (android.os.Build.VERSION.SDK_INT >= 33) {
                appContext.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                appContext.registerReceiver(noisy, filter)
            }
        } catch (e: Exception) {
            android.util.Log.w("AuvyPlayer", "becoming-noisy receiver: $e")
        }
    }

    // Best-effort "is a phone/VoIP call happening", via AudioManager.mode
    // (permission-free). Used to resume after a call and to ignore permanent
    // losses and ducking during one.
    private fun isPhoneCallActive(): Boolean {
        val mode = audioManager?.mode ?: return false
        return mode == android.media.AudioManager.MODE_IN_CALL ||
               mode == android.media.AudioManager.MODE_IN_COMMUNICATION ||
               mode == android.media.AudioManager.MODE_RINGTONE
    }

    /// Whether focus coming back should actually restart playback.
    ///
    /// Shared by BOTH gain branches: the explicit AUDIOFOCUS_GAIN one and the
    /// catch-all for unrecognised positive codes, which resumed blind. See the
    /// GAIN branch for why either condition alone is not enough.
    private fun shouldResumeOnFocusGain(): Boolean {
        val now = android.os.SystemClock.elapsedRealtime()
        val elapsed = now - transientLossAtMs
        val stillFresh = lostToCall || elapsed <= TRANSIENT_RESUME_WINDOW_MS
        val quietFor = now - lastStoppedAtMs
        // Ignore AudioManager.isMusicActive within OWN_AUDIO_SETTLE_MS of Auvy's
        // own pause so our draining audio buffer isn't misread as another app.
        val someoneElsePlaying = if (quietFor <= OWN_AUDIO_SETTLE_MS) {
            false
        } else {
            try {
                audioManager?.isMusicActive == true
            } catch (_: Exception) {
                false
            }
        }
        if (!stillFresh || someoneElsePlaying) {
            android.util.Log.i("AuvyPlayer",
                "audiofocus GAIN → NOT resuming (elapsed=${elapsed}ms " +
                    "call=$lostToCall otherAudio=$someoneElsePlaying)")
            return false
        }
        return true
    }

    private fun requestAudioFocusIfNeeded() {
        if (hasAudioFocus) return
        val am = audioManager ?: return
        val req = audioFocusRequest ?: return
        val res = am.requestAudioFocus(req)
        hasAudioFocus = res == android.media.AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        android.util.Log.i("AuvyPlayer", "requestAudioFocus → granted=$hasAudioFocus")
        val p = sharedPlayer ?: return
        if (hasAudioFocus) {
            // Granted here, there is no GAIN callback: undo what an earlier
            // duck or transient loss left, or every volume stayed capped at
            // 0.2 and a later loss/gain resumed a pause the user made.
            isDucked = false
            resumeOnFocusGain = false
            p.volume = appVolume * normalizationVolumeScale()
        } else if (res == android.media.AudioManager.AUDIOFOCUS_REQUEST_FAILED) {
            // Refused (a call is on): playing anyway went over the call, with
            // no listener registered to ever pause it.
            if (p.playWhenReady) p.pause()
            awaitingPlay = false
            noteToDart("audio focus refused (a call?) — not playing")
        }
    }

    private fun abandonAudioFocusInternal() {
        val am = audioManager ?: return
        val req = audioFocusRequest ?: return
        am.abandonAudioFocusRequest(req)
        hasAudioFocus = false
        resumeOnFocusGain = false
    }

    private fun bindMethodHandler() {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "playVideo" -> {
                        val url = call.argument<String>("url")
                        val userAgent = call.argument<String>("userAgent") ?: DEFAULT_UA
                        val contentLength = (call.argument<Any>("contentLength") as? Number)?.toLong() ?: 0L
                        // When restoring the last track on app launch Dart passes
                        // autoPlay=false: prepare/buffer the track but DO NOT start
                        // playback, so the app opens in a paused state instead of
                        // blasting audio the instant it launches. Defaults to true
                        // for every normal user-initiated play.
                        val autoPlay = call.argument<Boolean>("autoPlay") ?: true
                        // A fully-downloaded local file (from Dart's cache). When
                        // present it is played directly: instant start, no stalls,
                        // instant seeking — no network at all.
                        val localPath = call.argument<String>("localPath")
                        val videoId = call.argument<String>("videoId") ?: ""

                        val localFile = localPath?.let { File(it) }
                        if (localFile != null && localFile.exists() && localFile.length() > 0) {
                            // Already fully on disk (Auvy's explicit-download cache) —
                            // play it directly: instant, no network, instant seeking.
                            if (isDebugBuild) {
                                android.util.Log.i("AuvyPlayer", "playing LOCAL cached file ($videoId)")
                            }
                            playGeneration++
                            val prevA = awaitingVideo
                            val prevS = streamingVideo
                            val prevU = upcomingWanted
                            awaitingVideo = null
                            streamingVideo = null
                            upcomingWanted = null
                            upcomingToFetch = null
                            if (prevA != null && prevA != videoId) TrackFetcher.abortIfUnwanted(prevA)
                            if (prevS != null && prevS != videoId) TrackFetcher.abortIfUnwanted(prevS)
                            if (prevU != null && prevU != videoId) TrackFetcher.abortIfUnwanted(prevU)
                            // Carry the id: once a local track can be the gapless
                            // upcoming, the item playing before it must be
                            // identifiable too, or the transition window is
                            // asymmetric.
                            player.setMediaSource(localFileSource(localFile, videoId))
                            player.playWhenReady = autoPlay
                            player.prepare()
                            // Its whole file is here, as for a fetched song (Dart reads its
                            // waveform then).
                            activeChannel?.invokeMethod("onFetched", mapOf("videoId" to videoId))
                            result.success(null)
                        } else if (videoId.isNotEmpty() && !videoId.startsWith("http")) {
                            // YouTube track: a lazily resolving, cached source keyed by videoId (see
                            // buildResolvingSource). Seed the URL cache with what Dart already resolved
                            // so the first play needs no extra round trip.
                            // freshStart: this is a normal track start, so it replaces the mid-track
                            // format pin (see seedUrl).
                            if (url != null && url.isNotEmpty()) {
                                seedUrl(videoId, url, userAgent, contentLength,
                                    freshStart = true)
                            } else if (!TrackFetcher.isFetching(videoId) && TrackFetcher.fileFor(videoId) == null) {
                                // Clear any stale format pin from an earlier play/preload
                                // so a fresh play or stall reload isn't misclassified as a
                                // mid-track pinned re-resolve.
                                inUseContentLength.remove(videoId)
                            }
                            fetchThenPlay(videoId, autoPlay)
                            result.success(null)
                        } else if (url != null) {
                            // RADIO / direct stream (m3u8 / icecast) — a real playable URL,
                            // nothing to resolve. Validate public HTTP(S) host before playing.
                            if (!SafeNativeNet.isPlausiblePublicHttpUrl(url)) {
                                result.error("INVALID_URL", "Blocked non-public stream URL", null)
                                return@setMethodCallHandler
                            }
                            playGeneration++
                            val prevA = awaitingVideo
                            val prevS = streamingVideo
                            val prevU = upcomingWanted
                            awaitingVideo = null
                            streamingVideo = null
                            upcomingWanted = null
                            upcomingToFetch = null
                            if (prevA != null && prevA != videoId) TrackFetcher.abortIfUnwanted(prevA)
                            if (prevS != null && prevS != videoId) TrackFetcher.abortIfUnwanted(prevS)
                            if (prevU != null && prevU != videoId) TrackFetcher.abortIfUnwanted(prevU)
                            player.setMediaSource(buildSource(url, userAgent, contentLength, videoId))
                            player.playWhenReady = autoPlay
                            player.prepare()
                            result.success(null)
                        } else {
                            result.error("INVALID_URL", "Stream URL is null", null)
                        }
                    }
                    "prewarmNext" -> {
                        val vid = call.argument<String>("videoId") ?: ""
                        val u = call.argument<String>("url") ?: ""
                        val ua = call.argument<String>("userAgent") ?: DEFAULT_UA
                        val clen = (call.argument<Any>("contentLength") as? Number)?.toLong() ?: 0L
                        // Gapless off: fetched whole near the end like any next song
                        // (prefetchIfDue), and played from its file when Dart moves on.
                        if (vid.isNotEmpty() && !vid.startsWith("http") && !(vid == upcomingWanted && !upcomingGapless)) {
                            if (u.isNotEmpty()) seedUrl(vid, u, ua, clen, freshStart = true)
                            upcomingWanted = vid
                            upcomingGapless = false
                            upcomingToFetch = if (TrackFetcher.fileFor(vid) == null) vid else null
                        }
                        result.success(null)
                    }
                    "setUpcoming" -> {
                        // GAPLESS: queue the (already audio-conformed) next track as a
                        // 2nd media item, from its file, so ExoPlayer transitions with
                        // ZERO gap. Dart calls this ONLY when the gapless setting is on;
                        // otherwise prewarmNext (fetched ahead, Dart advances).
                        val vid = call.argument<String>("videoId") ?: ""
                        val u = call.argument<String>("url") ?: ""
                        val ua = call.argument<String>("userAgent") ?: DEFAULT_UA
                        val clen = (call.argument<Any>("contentLength") as? Number)?.toLong() ?: 0L
                        // A downloaded next track: arm it as the upcoming item too, so a downloaded
                        // album plays gaplessly.
                        val localPath = call.argument<String>("localPath")
                        if (vid.isNotEmpty() && !vid.startsWith("http")) {
                            // Trim already-FINISHED items (everything before the
                            // current) here — mid-track, so the window stays
                            // [current, upcoming] WITHOUT touching the playlist at
                            // the gapless boundary (which caused a slight hitch).
                            while (player.currentMediaItemIndex > 0) player.removeMediaItem(0)
                            val nextIdx = player.currentMediaItemIndex + 1
                            val curNextId = if (player.mediaItemCount > nextIdx)
                                player.getMediaItemAt(nextIdx).mediaId else null
                            // Asked again while it is being fetched ahead: that fetch queues it.
                            val fetchingAhead = vid == upcomingWanted && upcomingGapless &&
                                (upcomingToFetch == vid || TrackFetcher.isFetching(vid))
                            if (curNextId != vid && !fetchingAhead) {
                                upcomingWanted = vid
                                upcomingGapless = true
                                upcomingToFetch = null
                                // Drop any stale upcoming, then append THIS one.
                                while (player.mediaItemCount > nextIdx)
                                    player.removeMediaItem(player.mediaItemCount - 1)
                                val localFile = localPath?.let { File(it) }
                                if (localFile != null && localFile.exists() && localFile.length() > 0) {
                                    player.addMediaSource(localFileSource(localFile, vid))
                                    if (isDebugBuild) android.util.Log.i("AuvyPlayer", "setUpcoming ($vid) — gapless next queued from LOCAL file")
                                    activeChannel?.invokeMethod("onFetched", mapOf("videoId" to vid))
                                } else {
                                    // Seed the URL so its format pin is set (freshStart: this
                                    // format is the one that will play). The song is fetched whole
                                    // in the current one's last seconds (prefetchIfDue) and queued
                                    // from its file then, so the change is still gapless.
                                    if (u.isNotEmpty()) {
                                        seedUrl(vid, u, ua, clen, freshStart = true)
                                    }
                                    val ready = TrackFetcher.take(vid)
                                    if (ready != null) {
                                        player.addMediaSource(localFileSource(ready, vid))
                                        if (isDebugBuild) android.util.Log.i("AuvyPlayer", "setUpcoming ($vid) — gapless next queued from its fetched file")
                                    } else {
                                        upcomingToFetch = vid
                                        if (isDebugBuild) android.util.Log.i("AuvyPlayer", "setUpcoming ($vid) — fetched whole near the end, then queued")
                                    }
                                }
                            }
                        }
                        result.success(null)
                    }
                    "advanceToUpcoming" -> {
                        // Skip to the pre-buffered upcoming track without re-preparing, so a manual
                        // skip is as gapless as a natural track end.
                        //
                        // The id is checked here because only native knows what is actually armed,
                        // and the queue may change between Dart's check and this call. On a
                        // mismatch this refuses and Dart falls back to the normal path.
                        val want = call.argument<String>("videoId") ?: ""
                        val nextIdx = player.nextMediaItemIndex
                        val armed = if (nextIdx in 0 until player.mediaItemCount)
                            player.getMediaItemAt(nextIdx).mediaId else ""
                        if (want.isEmpty() || armed != want) {
                            if (isDebugBuild) {
                                android.util.Log.i("AuvyPlayer",
                                    "advanceToUpcoming declined: armed='$armed' wanted='$want'")
                            }
                            result.success(false)
                        } else {
                            playGeneration++
                            val prevAwaiting = awaitingVideo
                            val prevStreaming = streamingVideo
                            awaitingVideo = null
                            if (prevStreaming != want) streamingVideo = null
                            upcomingWanted = null
                            upcomingToFetch = null
                            if (prevAwaiting != null && prevAwaiting != want) TrackFetcher.abortIfUnwanted(prevAwaiting)
                            if (prevStreaming != null && prevStreaming != want) TrackFetcher.abortIfUnwanted(prevStreaming)
                            player.seekToNextMediaItem()
                            player.play()
                            if (isDebugBuild) android.util.Log.i("AuvyPlayer", "advanceToUpcoming → $want (no re-prepare)")
                            result.success(true)
                        }
                    }
                    "clearUpcoming" -> {
                        // Drop the queued next item (on skip/prev/reorder/remove) so
                        // ExoPlayer doesn't gaplessly roll into a now-stale track.
                        val nextIdx = player.currentMediaItemIndex + 1
                        while (player.mediaItemCount > nextIdx)
                            player.removeMediaItem(player.mediaItemCount - 1)
                        val prevUpcoming = upcomingWanted
                        upcomingWanted = null
                        upcomingToFetch = null
                        TrackFetcher.abortIfUnwanted(prevUpcoming)
                        result.success(null)
                    }
                    // Hands Dart the network bytes counted by AudioTrafficCounter since the last
                    // call, for Settings → Storage & data.
                    "drainAudioBytes" -> {
                        result.success(AudioTrafficCounter.drain())
                    }
                    "clearUrlCache" -> {
                        // Cached googlevideo URLs are bound to the IP they were resolved from, so
                        // after a Wi-Fi/mobile switch they all 403. Drop them so the next chunk
                        // fetch re-resolves on the new network.
                        songUrlCache.clear()
                        currentResolveKey = null
                        android.util.Log.i("AuvyPlayer", "clearUrlCache — dropped all cached stream URLs (network change)")
                        result.success(null)
                    }
                    "promoteFromPlayCache" -> {
                        // Keep what was played: copy the track's whole fetched file (TrackFetcher),
                        // or a streamed track's bytes if the media3 play-cache holds all of it, into a
                        // file for the Cached/Downloads folder with no network use. Returns
                        // {promoted:true, bytes} only for a whole track; otherwise
                        // {promoted:false, reason} so Dart can fall back to an HTTP download (explicit
                        // downloads) or skip it.
                        val vid = call.argument<String>("videoId") ?: ""
                        val targetPath = call.argument<String>("targetPath") ?: ""
                        val declaredLen = (call.argument<Any>("contentLength") as? Number)?.toLong() ?: 0L
                        val mainH = android.os.Handler(android.os.Looper.getMainLooper())
                        val fetched = if (vid.isEmpty()) null else TrackFetcher.fileFor(vid)
                        if (vid.isEmpty() || targetPath.isEmpty() || vid.startsWith("http")) {
                            result.success(mapOf("promoted" to false, "reason" to "invalid"))
                        } else if (fetched != null) {
                            // The song was fetched whole to play (TrackFetcher): copy that file
                            // atomically via a .part sibling so a killed process never leaves
                            // a partial file at targetPath.
                            Thread {
                                val target = File(targetPath)
                                val part = File("$targetPath.part")
                                try {
                                    fetched.copyTo(part, overwrite = true)
                                    val len = part.length()
                                    if (declaredLen > 0 && len != declaredLen) {
                                        part.delete()
                                        if (isDebugBuild) {
                                            android.util.Log.w("AuvyPlayer",
                                                "promote $vid: fetched file is $len of $declaredLen bytes; discarded")
                                        }
                                        mainH.post { result.success(mapOf("promoted" to false, "reason" to "short-write")) }
                                    } else {
                                        if (target.exists()) target.delete()
                                        if (!part.renameTo(target)) {
                                            part.copyTo(target, overwrite = true)
                                            part.delete()
                                        }
                                        if (isDebugBuild) android.util.Log.i("AuvyPlayer", "promote $vid from its fetched file → ${target.length()} bytes (0 network)")
                                        mainH.post { result.success(mapOf("promoted" to true, "bytes" to target.length())) }
                                    }
                                } catch (e: Exception) {
                                    try { part.delete() } catch (_: Exception) {}
                                    mainH.post { result.success(mapOf("promoted" to false, "reason" to (e.message ?: "error"))) }
                                }
                            }.apply { isDaemon = true }.start()
                        } else {
                            Thread {
                                val target = File(targetPath)
                                val part = File("$targetPath.part")
                                try {
                                    val cache = getPlayerCache(appContext)
                                    val meta = cache.getContentMetadata(vid)
                                    var total = androidx.media3.datasource.cache.ContentMetadata.getContentLength(meta)
                                    if (total <= 0) total = declaredLen
                                    if (total <= 0) {
                                        mainH.post { result.success(mapOf("promoted" to false, "reason" to "unknown-length")) }
                                        return@Thread
                                    }
                                    // Whole track cached contiguously from byte 0?
                                    val run = cache.getCachedLength(vid, 0, total)
                                    if (run < total) {
                                        mainH.post { result.success(mapOf("promoted" to false, "reason" to "partial")) }
                                        return@Thread
                                    }
                                    val source = androidx.media3.datasource.cache.CacheDataSource(cache, null)
                                    val spec = DataSpec.Builder()
                                        .setUri(Uri.parse("cache:///$vid"))
                                        .setKey(vid).setPosition(0).setLength(total).build()
                                    var written = 0L
                                    try {
                                        source.open(spec)
                                        java.io.FileOutputStream(part).use { out ->
                                            val buf = ByteArray(128 * 1024)
                                            while (true) {
                                                val n = source.read(buf, 0, buf.size)
                                                if (n == androidx.media3.common.C.RESULT_END_OF_INPUT) break
                                                out.write(buf, 0, n); written += n
                                            }
                                            out.flush()
                                        }
                                    } finally {
                                        try { source.close() } catch (_: Exception) {}
                                    }

                                    // A short copy is not a promotion: a partial file would be registered as a
                                    // complete cached track and every later play would stop early. The expected
                                    // length is known, so check it exactly and delete a short file.
                                    if (written != total) {
                                        try { part.delete() } catch (_: Exception) {}
                                        if (isDebugBuild) {
                                            android.util.Log.w("AuvyPlayer",
                                                "promoteFromPlayCache $vid SHORT: $written of $total bytes — discarded")
                                        }
                                        mainH.post { result.success(mapOf("promoted" to false, "reason" to "short-write")) }
                                        return@Thread
                                    }
                                    if (target.exists()) target.delete()
                                    if (!part.renameTo(target)) {
                                        part.copyTo(target, overwrite = true)
                                        part.delete()
                                    }
                                    if (isDebugBuild) android.util.Log.i("AuvyPlayer", "promoteFromPlayCache $vid → $written bytes (0 network)")
                                    mainH.post { result.success(mapOf("promoted" to true, "bytes" to written)) }
                                } catch (e: Exception) {
                                    if (isDebugBuild) android.util.Log.w("AuvyPlayer", "promoteFromPlayCache failed for $vid: ${e.message}")
                                    try { part.delete() } catch (_: Exception) {}
                                    mainH.post { result.success(mapOf("promoted" to false, "reason" to (e.message ?: "error"))) }
                                }
                            }.apply { isDaemon = true }.start()
                        }
                    }
                    // User-initiated pause/stop: no transition is pending, so drop any bridge
                    // locks. An explicit pause also cancels any pending focus auto-resume, so
                    // Auvy doesn't restart itself after the user chose to stop.
                    "pause" -> {
                        resumeOnFocusGain = false
                        awaitingPlay = false
                        player.pause(); releaseTransitionLocks(); result.success(null)
                    }
                    "resume" -> {
                        if (awaitingVideo != null) {
                            // For the song still being fetched: it starts playing once its
                            // file is in; playing now would restart the previous song.
                            awaitingPlay = true
                        } else if (player.playbackState == Player.STATE_IDLE || player.currentMediaItem == null) {
                            // Nothing prepared in ExoPlayer (e.g. failed cold load or stopped):
                            // surface an error so Dart reloads the track instead of silently doing nothing.
                            activeChannel?.invokeMethod("onPlayerError", mapOf("playWhenReady" to true))
                        } else {
                            // Rewind to 0:00 if sitting at EOF (e.g. queue ran dry) so Play actually replays.
                            if (player.playbackState == Player.STATE_ENDED) {
                                player.seekTo(0L)
                            }
                            player.play()
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        playGeneration++
                        // A player with nothing loaded stays IDLE, so no state change
                        // would end the "loading" a fetch started.
                        if (awaitingVideo != null) {
                            activeChannel?.invokeMethod("onBuffering", mapOf("buffering" to false, "midTrack" to false))
                        }
                        val prevA = awaitingVideo
                        val prevS = streamingVideo
                        val prevU = upcomingWanted
                        awaitingVideo = null
                        streamingVideo = null
                        upcomingWanted = null
                        upcomingToFetch = null
                        TrackFetcher.abortIfUnwanted(prevA)
                        TrackFetcher.abortIfUnwanted(prevS)
                        TrackFetcher.abortIfUnwanted(prevU)
                        isDucked = false
                        player.stop(); releaseTransitionLocks(); abandonAudioFocusInternal(); result.success(null)
                    }
                    "seek" -> {
                        val pos = call.argument<Int>("positionMs") ?: 0
                        if (awaitingVideo != null) {
                            // For the song still being fetched (applied when its file is in).
                            heldStartMs = pos.toLong()
                            android.util.Log.i("AuvyPlayer", "seek ${pos}ms held until the song is fetched")
                        } else {
                            player.seekTo(pos.toLong())
                        }
                        result.success(null)
                    }
                    "setVolume" -> {
                        val rawVol = call.argument<Double>("volume")?.toFloat()
                        if (rawVol != null && rawVol.isFinite()) {
                            val vol = rawVol.coerceIn(0.0f, 1.0f)
                            // Remember Dart's intended volume so audio-focus un-duck
                            // restores to it (not a hardcoded 1.0).
                            appVolume = vol
                            // Fold in normalization ATTENUATION (loud masters) and keep
                            // ducked volume capped if audio focus is currently ducking us.
                            val eff = vol * normalizationVolumeScale()
                            player.volume = if (isDucked) minOf(0.2f, eff) else eff
                        }
                        result.success(null)
                    }
                    // Attached outputs, most-preferred first, one row per physical
                    // device. `isDefault` marks where audio goes with no pin set.
                    "listOutputs" -> {
                        val out = ArrayList<HashMap<String, Any?>>()
                        try {
                            val am = appContext.getSystemService(Context.AUDIO_SERVICE)
                                as android.media.AudioManager
                            // Media-routing precedence. SCO is last: it is the
                            // telephony leg of a headset that also exposes A2DP,
                            // and ranking it below means the dedupe below keeps the
                            // music-capable entry.
                            val order = listOf(
                                android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                                android.media.AudioDeviceInfo.TYPE_BLE_HEADSET,
                                android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER,
                                android.media.AudioDeviceInfo.TYPE_HEARING_AID,
                                android.media.AudioDeviceInfo.TYPE_USB_HEADSET,
                                android.media.AudioDeviceInfo.TYPE_USB_DEVICE,
                                android.media.AudioDeviceInfo.TYPE_USB_ACCESSORY,
                                android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET,
                                android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                                android.media.AudioDeviceInfo.TYPE_DOCK,
                                android.media.AudioDeviceInfo.TYPE_BUS,
                                android.media.AudioDeviceInfo.TYPE_AUX_LINE,
                                android.media.AudioDeviceInfo.TYPE_LINE_ANALOG,
                                android.media.AudioDeviceInfo.TYPE_LINE_DIGITAL,
                                android.media.AudioDeviceInfo.TYPE_HDMI,
                                android.media.AudioDeviceInfo.TYPE_HDMI_ARC,
                                android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,
                            )
                            fun kindOf(type: Int): String = when (type) {
                                android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                                android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                                android.media.AudioDeviceInfo.TYPE_BLE_HEADSET,
                                android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER,
                                android.media.AudioDeviceInfo.TYPE_HEARING_AID -> "bluetooth"
                                android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET,
                                android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                                android.media.AudioDeviceInfo.TYPE_AUX_LINE,
                                android.media.AudioDeviceInfo.TYPE_LINE_ANALOG,
                                android.media.AudioDeviceInfo.TYPE_LINE_DIGITAL -> "headphones"
                                android.media.AudioDeviceInfo.TYPE_USB_DEVICE,
                                android.media.AudioDeviceInfo.TYPE_USB_HEADSET,
                                android.media.AudioDeviceInfo.TYPE_USB_ACCESSORY,
                                android.media.AudioDeviceInfo.TYPE_DOCK,
                                android.media.AudioDeviceInfo.TYPE_BUS -> "usb"
                                android.media.AudioDeviceInfo.TYPE_HDMI,
                                android.media.AudioDeviceInfo.TYPE_HDMI_ARC -> "hdmi"
                                android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "speaker"
                                // Never dropped. An unrecognised type is still a
                                // real output — a car head unit can report one —
                                // and hiding it would make the device unreachable.
                                else -> "other"
                            }

                            val sorted = am
                                .getDevices(android.media.AudioManager.GET_DEVICES_OUTPUTS)
                                .filter {
                                    // Exclude SCO (a headset's call audio link) and the earpiece: neither is a
                                    // music output. (Samsung reports the phone model as every built-in device's
                                    // name, so the earpiece looked like a second speaker.)
                                    it.type != android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO &&
                                    it.type != android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE &&
                                    it.type != android.media.AudioDeviceInfo.TYPE_TELEPHONY &&
                                    it.type != android.media.AudioDeviceInfo.TYPE_REMOTE_SUBMIX
                                }
                                .sortedBy { d ->
                                    val i = order.indexOf(d.type)
                                    if (i < 0) order.size else i
                                }

                            // One headset reports several device entries (A2DP for
                            // music, SCO for calls, LE Audio on newer stacks) and
                            // they all carry the same product name, which is why
                            // the picker listed it twice. Keeping the first per
                            // name leaves the media-capable one.
                            val seen = HashSet<String>()
                            val unique = sorted.filter {
                                val label = it.productName?.toString()?.trim() ?: ""
                                seen.add("${kindOf(it.type)}|${label.lowercase()}")
                            }
                            val defaultId = unique.firstOrNull()?.id ?: -1

                            for (d in unique) {
                                val kind = kindOf(d.type)
                                // Built-in devices report the PHONE'S MODEL as
                                // their product name ("SM-S926B"), which is not
                                // what anyone calls the speaker. Dropping any name
                                // that equals the model covers the speaker and any
                                // other built-in an OEM adds later; Dart supplies
                                // the readable name.
                                val raw = d.productName?.toString()?.trim() ?: ""
                                val label = if (kind == "speaker" ||
                                    raw.equals(android.os.Build.MODEL, ignoreCase = true) ||
                                    raw.equals(android.os.Build.DEVICE, ignoreCase = true)
                                ) "" else raw
                                out.add(hashMapOf(
                                    "id" to d.id,
                                    "name" to label,
                                    "kind" to kind,
                                    "isPreferred" to (preferredOutputId == d.id),
                                    "isDefault" to (d.id == defaultId),
                                    // A dock or automotive bus is a car, detectable without permissions. A car
                                    // stereo on plain Bluetooth can't be told apart from headphones without
                                    // BLUETOOTH_CONNECT (not requested), so it shows as a normal Bluetooth device.
                                    "isCar" to (
                                        d.type == android.media.AudioDeviceInfo.TYPE_DOCK ||
                                        d.type == android.media.AudioDeviceInfo.TYPE_BUS),
                                ))
                            }
                        } catch (e: Exception) {
                            android.util.Log.w("AuvyPlayer", "listOutputs failed: ${e.message}")
                        }
                        result.success(out)
                    }
                    // Points THIS player at one output; id < 0 clears the preference and lets
                    // the system route. It moves only Auvy's audio, never other apps'. Device-wide
                    // changes (pairing, Cast) stay with the system dialog, which the sheet also
                    // offers.
                    "setOutput" -> {
                        val id = call.argument<Int>("id") ?: -1
                        try {
                            if (id < 0) {
                                preferredOutputId = -1
                                player.setPreferredAudioDevice(null)
                                releasePinOnDetach(false)
                                result.success(true)
                            } else {
                                val am = appContext.getSystemService(Context.AUDIO_SERVICE)
                                    as android.media.AudioManager
                                val target = am
                                    .getDevices(android.media.AudioManager.GET_DEVICES_OUTPUTS)
                                    .firstOrNull { it.id == id }
                                if (target == null) {
                                    // Unplugged between listing and tapping.
                                    result.success(false)
                                } else {
                                    preferredOutputId = id
                                    player.setPreferredAudioDevice(target)
                                    releasePinOnDetach(true)
                                    result.success(true)
                                }
                            }
                        } catch (e: Exception) {
                            android.util.Log.w("AuvyPlayer", "setOutput failed: ${e.message}")
                            result.success(false)
                        }
                    }
                    "setSpeed" -> {
                        // Keep pitch when changing speed (setPlaybackSpeed forces
                        // pitch=1.0, which is why pitch never took effect before).
                        val rawSpeed = call.argument<Double>("speed")?.toFloat()
                        if (rawSpeed != null && rawSpeed.isFinite()) {
                            currentSpeed = rawSpeed.coerceIn(0.25f, 4.0f)
                            player.playbackParameters = PlaybackParameters(currentSpeed, currentPitch)
                        }
                        result.success(null)
                    }
                    "positionNow" -> {
                        // The playhead read on demand, with the monotonic clock
                        // and the song it belongs to. Listen Together reads it 10
                        // times a second (lib/logic/playhead_estimator.dart): the
                        // regular feed is twice a second, and media3 refreshes the
                        // position only when it wakes to refill the audio buffer.
                        result.success(
                            mapOf(
                                "positionMs" to player.currentPosition,
                                "atMs" to android.os.SystemClock.elapsedRealtimeNanos() / 1_000_000.0,
                                "speed" to player.playbackParameters.speed.toDouble(),
                                "isPlaying" to player.isPlaying,
                                "videoId" to (player.currentMediaItem?.mediaId ?: ""),
                            )
                        )
                    }
                    "setPitch" -> {
                        // Real pitch shift via PlaybackParameters (independent of speed).
                        val rawPitch = call.argument<Double>("pitch")?.toFloat()
                        if (rawPitch != null && rawPitch.isFinite()) {
                            currentPitch = rawPitch.coerceIn(0.25f, 4.0f)
                            player.playbackParameters = PlaybackParameters(currentSpeed, currentPitch)
                        }
                        result.success(null)
                    }
                    "setSkipSilence" -> {
                        // ExoPlayer's built-in silence trimmer (SilenceSkippingAudioProcessor in the
                        // default audio sink); this switch arms it.
                        player.skipSilenceEnabled = call.argument<Boolean>("enabled") ?: false
                        result.success(null)
                    }
                    // Throughput and stalls since the last read, for the Dart-side bitrate
                    // ladder. The stall count is read-and-clear, since the ladder asks "has
                    // anything gone wrong since the last decision?".
                    "getNetworkStats" -> {
                        val stalls = stallCount
                        stallCount = 0
                        result.success(
                            mapOf(
                                // -1 (media3's NO_ESTIMATE) is passed through
                                // rather than smoothed to 0: "I don't know yet" and
                                // "the network is dead" must not look the same, or a
                                // cold start would drop straight to the lowest tier.
                                "bitrateEstimate" to (bandwidthMeter?.bitrateEstimate ?: -1L),
                                "stalls" to stalls,
                            ))
                    }
                    "setNormalizationGain" -> {
                        // Volume-normalization gain, in millibels, derived from
                        // YouTube's own audioConfig.loudnessDb (see AudioService).
                        // Applied with a LoudnessEnhancer bound to the audio session
                        // — a real gain stage, so quiet masters are brought UP
                        // instead of only turning loud ones down (which is all a
                        // player.volume scale can do).
                        normalizationGainMb = (call.argument<Int>("gainMb") ?: 0)
                            .coerceIn(MIN_GAIN_MB, MAX_GAIN_MB)
                        normalizationEnabled = call.argument<Boolean>("enabled") ?: false
                        applyNormalization(player.audioSessionId)
                        // Re-apply the volume trim here too: a negative gain is applied as a volume
                        // trim, and Dart calls setVolume before this, so recomputing only in
                        // setVolume would apply the previous track's gain. This keeps gain and trim
                        // in step whatever the call order, while respecting active ducking.
                        val eff = appVolume * normalizationVolumeScale()
                        player.volume = if (isDucked) minOf(0.2f, eff) else eff
                        result.success(null)
                    }
                    "setMetering" -> {
                        // The player cover's glow follows the music only while it's on screen.
                        levelMeter.enabled = call.argument<Boolean>("on") ?: false
                        if (!levelMeter.enabled) levelMeter.level = 0f
                        result.success(null)
                    }
                    "getLevel" -> {
                        result.success(if (player.isPlaying) levelMeter.level.toDouble() else 0.0)
                    }
                    "waveform" -> {
                        // The playing song's real waveform (WaveformDecoder), named by its
                        // video id so Dart can drop an answer that arrives after the song
                        // changed. Songs play from a whole fetched file (see
                        // fetchThenPlay), as on iOS, so the asked-for song is read from
                        // its fetched file, or the file queued for it as the gapless next,
                        // even before it plays (Dart asks when it hears onFetched). Until
                        // a file is in, or for a stream that isn't one, the answer is null.
                        val buckets = call.argument<Int>("buckets") ?: 400
                        val item = player.currentMediaItem
                        val playingUri = item?.localConfiguration?.uri
                            ?.takeIf { it.scheme == "file" || it.scheme == "content" }
                        val wanted = call.argument<String>("videoId")
                        val target: Pair<String, Uri>? = when {
                            item != null && playingUri != null && (wanted.isNullOrEmpty() || wanted == item.mediaId) ->
                                item.mediaId to playingUri
                            !wanted.isNullOrEmpty() ->
                                (TrackFetcher.fileFor(wanted)?.let { Uri.fromFile(it) } ?: queuedFileUri(wanted))
                                    ?.let { wanted to it }
                            else -> null
                        }
                        if (target == null) {
                            result.success(null)
                        } else {
                            val (videoId, uri) = target
                            val request = waveformRequest.incrementAndGet()
                            waveformExecutor.execute {
                                // Skipping through songs queues requests; only the newest is decoded.
                                val began = android.os.SystemClock.elapsedRealtime()
                                val peaks = WaveformDecoder.decode(appContext, uri, buckets) {
                                    waveformRequest.get() != request
                                }
                                if (isDebugBuild) {
                                    android.util.Log.i("AuvyPlayer", "waveform: $videoId " +
                                        (if (peaks != null) "decoded" else "not decoded") +
                                        " in ${android.os.SystemClock.elapsedRealtime() - began} ms")
                                }
                                mainHandler.post {
                                    result.success(peaks?.let { mapOf("videoId" to videoId, "peaks" to it.toList()) })
                                }
                            }
                        }
                    }
                    "setEqualizer" -> {
                        eqEnabled = call.argument<Boolean>("enabled") ?: false
                        val bands = call.argument<List<Double>>("bands")
                        if (bands != null) {
                            for (i in 0 until minOf(5, bands.size)) eqBandsDb[i] = bands[i].toFloat()
                        }
                        applyEqualizer()
                        result.success(null)
                    }
                    // Is any app currently playing music on this device?
                    //
                    // Guards against misrouted media buttons: a multipoint Bluetooth headset
                    // sends PLAY over both links, so pressing play for a PC can also start Auvy
                    // on the phone (and Android 11+ media resumption may even restart the app to
                    // deliver it). `AudioManager.isMusicActive()` is device-wide and
                    // permission-free: if music is already playing and it isn't Auvy, the PLAY
                    // wasn't meant for Auvy.
                    "isMusicActive" -> {
                        val am = audioManager
                            ?: (appContext.getSystemService(Context.AUDIO_SERVICE)
                                    as android.media.AudioManager).also { audioManager = it }
                        result.success(am.isMusicActive)
                    }
                    // Another app is audible right now. False while Auvy plays (the
                    // reading would include itself) and for OWN_AUDIO_SETTLE_MS after it
                    // stops, while its own output can still count as music.
                    "otherAppIsPlaying" -> {
                        val am = audioManager
                            ?: (appContext.getSystemService(Context.AUDIO_SERVICE)
                                    as android.media.AudioManager).also { audioManager = it }
                        val quietFor = android.os.SystemClock.elapsedRealtime() - lastStoppedAtMs
                        val auvySilent = sharedPlayer?.isPlaying != true && quietFor > OWN_AUDIO_SETTLE_MS
                        result.success(auvySilent && am.isMusicActive)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("PLAYER_ERROR", e.message, null)
            }
        }
    }

    // Local (file://) playback — ExoPlayer reads straight off disk, so there are
    // no network stalls and seeking anywhere in the track is instant.
    /**
     * A downloaded file as a media source.
     *
     * Always pass [mediaId] (the videoId): onMediaItemTransition reports it to
     * Dart, which matches it against the queue to recognise a gapless advance.
     */
    private fun localFileSource(file: File, mediaId: String = ""): MediaSource {
        val factory = DefaultDataSource.Factory(appContext)
        val item = MediaItem.Builder()
            .setUri(Uri.fromFile(file))
            .setMediaId(mediaId)
            .build()
        return ProgressiveMediaSource.Factory(factory).createMediaSource(item)
    }

    // ExoPlayer's default policy re-runs a failed load ~3 more times on the SAME
    // URL. For googlevideo 403/410 that URL is dead (expired / IP-bound) and
    // ChunkedDataSource has ALREADY ridden out transient bursts internally, so
    // each outer retry just burns 10-30s of silence before Dart ever hears about
    // the error and can resolve a FRESH URL. Surface those immediately.
    private val failFastOn403 = object : DefaultLoadErrorHandlingPolicy() {
        override fun getRetryDelayMsFor(loadErrorInfo: LoadErrorHandlingPolicy.LoadErrorInfo): Long {
            val cause = loadErrorInfo.exception
            if (cause is HttpDataSource.InvalidResponseCodeException &&
                (cause.responseCode == 403 || cause.responseCode == 410)) {
                return C.TIME_UNSET
            }
            return super.getRetryDelayMsFor(loadErrorInfo)
        }
    }

    /// Seed [songUrlCache] for [videoId] and record the format pin, in one place.
    ///
    /// Every seed site (playTrack, setUpcoming, prewarmNext, the lazy resolve)
    /// must also record `inUseContentLength` (the mid-track format pin) and check
    /// the play-cache for another format's bytes, so they all go through here.
    ///
    /// [freshStart]: a track (re)starting, which replaces the pin (or clears it
    /// when no length is known, so a stale pin can't outlive its format). False
    /// for a lazy mid-track resolve, which must never overwrite an existing pin.
    ///
    /// Returns the entry actually stored.
    private fun seedUrl(
        videoId: String,
        url: String,
        userAgent: String,
        contentLength: Long,
        freshStart: Boolean,
    ): UrlEntry {
        // Recover the length from the URL's `&clen=` when Dart doesn't supply one
        // (ANDROID audio formats often omit contentLength). Without it both format
        // safeguards are blind: the pin is cleared and the mismatch check is
        // skipped.
        val clen = if (contentLength > 0L) contentLength
            else Regex("[?&]clen=(\\d+)").find(url)?.groupValues?.getOrNull(1)?.toLongOrNull() ?: 0L
        // A track (re)starting is the only safe moment to drop another format's
        // bytes, and it must run before the pin below is overwritten, since the old
        // pin is one of the two inputs.
        if (freshStart) reconcileCacheFormat(videoId, clen)
        val entry = UrlEntry(url, userAgent, clen, expiryFromUrl(url))
        songUrlCache[videoId] = entry
        if (freshStart) {
            if (clen > 0L) inUseContentLength[videoId] = clen
            else inUseContentLength.remove(videoId)
        } else if (clen > 0L) {
            inUseContentLength.putIfAbsent(videoId, clen)
        }
        pruneCaches()
        return entry
    }

    /// Keep the two static url maps finite. Called on every seed, which is the only
    /// place either one grows.
    private fun pruneCaches() {
        // Never evict the streaming track's entry: losing it would also make its
        // format pin eligible for the sweep below, allowing a mid-track format switch.
        val keep = currentResolveKey
        if (songUrlCache.size > MAX_URL_CACHE) {
            val now = System.currentTimeMillis()
            // An expired url is pure dead weight: resolveUrlBlocking rejects it and
            // re-resolves anyway, so dropping it costs nothing at all.
            songUrlCache.entries.removeIf { it.key != keep && it.value.expiresAtMs <= now }
            val over = songUrlCache.size - MAX_URL_CACHE
            if (over > 0) {
                // Still over — shed the nearest to expiry, i.e. the ones with least
                // remaining use. remove(key, value) so a concurrent re-seed of the
                // same id is never clobbered.
                songUrlCache.entries
                    .filter { it.key != keep }
                    .sortedBy { it.value.expiresAtMs }
                    .take(over)
                    .forEach { songUrlCache.remove(it.key, it.value) }
            }
        }
        if (inUseContentLength.size > MAX_PIN_CACHE) {
            // Pins aren't pruned by expiry and don't simply follow songUrlCache: the
            // 403 path removes the URL entry but keeps the pin, which tells Dart which
            // format to return. So only pins with no live URL that aren't currently
            // resolving are dropped (songUrlCache's lower cap guarantees there are some).
            inUseContentLength.entries.removeIf {
                it.key != keep && !songUrlCache.containsKey(it.key)
            }
        }
    }

    /// Drop the play-cache for [videoId] when the bytes on disk belong to a
    /// DIFFERENT audio format than the one about to play.
    ///
    /// All formats of a track share one cache key (customCacheKey = videoId), and
    /// the format a track resolves to can vary (quality setting, network, stream
    /// client), so one song can collect byte ranges from two different files.
    /// CacheDataSource then requests ranges based on those mixed spans, which
    /// googlevideo refuses (always at the same offset), and where it doesn't
    /// refuse it splices two encodings into one stream.
    ///
    /// Auvy records the format's length under its own metadata key rather than
    /// trusting media3's KEY_CONTENT_LENGTH (a bounded request's length might be
    /// recorded as the song's). Its own key also survives restarts, which
    /// matters because the wrong-format bytes usually come from an earlier session.
    private fun reconcileCacheFormat(videoId: String, contentLength: Long) {
        if (contentLength <= 0L) return
        // Read the in-session pin before seedUrl overwrites it, then offload
        // SimpleCache disk/SQLite I/O off the Main Thread to avoid UI jank.
        val pinned = inUseContentLength[videoId] ?: 0L
        if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) {
            cacheExecutor.execute { reconcileCacheFormatSync(videoId, contentLength, pinned) }
            return
        }
        reconcileCacheFormatSync(videoId, contentLength, pinned)
    }

    private fun reconcileCacheFormatSync(videoId: String, contentLength: Long, pinned: Long) {
        try {
            val cache = getPlayerCache(appContext)
            val onDisk = cache.getContentMetadata(videoId).get(META_FORMAT_CLEN, 0L)
            val mismatch = (onDisk > 0L && onDisk != contentLength) ||
                (pinned > 0L && pinned != contentLength)
            if (mismatch && cache.getCachedBytes(videoId, 0, Long.MAX_VALUE) > 0L) {
                if (isDebugBuild) {
                    android.util.Log.w(
                        "AuvyPlayer",
                        "format changed for $videoId (onDisk=$onDisk pinned=$pinned " +
                            "now=$contentLength) — dropping mixed play-cache")
                }
                cache.removeResource(videoId)
            }
            cache.applyContentMetadataMutations(
                videoId,
                ContentMetadataMutations().set(META_FORMAT_CLEN, contentLength),
            )
        } catch (e: Exception) {
            if (isDebugBuild) {
                android.util.Log.w(
                    "AuvyPlayer",
                    "cache format reconcile skipped for $videoId: " +
                        "${e.javaClass.simpleName} ${e.message}")
            }
        }
    }

    // LAZY URL resolution
    // Resolve the stream URL for [videoId]: reuse the un-expired cached URL, else
    // ask Dart (blocking — this runs on ExoPlayer's loader thread, exactly where
    // a blocking resolve belongs) for a fresh one and cache it by its own expiry.
    // Returns null only when Dart can't resolve (offline / dead) → the resolver
    // throws → the load-error policy retries (riding out a Doze radio cut).
    private fun resolveUrlBlocking(videoId: String): UrlEntry? {
        songUrlCache[videoId]?.let {
            if (it.expiresAtMs > System.currentTimeMillis() + 10_000L) return it
        }
        val latch = CountDownLatch(1)
        val holder = arrayOfNulls<UrlEntry>(1)
        // Ask Dart for the SAME format, not just a fresh URL. A different itag is a
        // different file with a different length and byte layout, so continuing
        // mid-file from another format would 403 and loop. expectContentLength tells
        // Dart this is a mid-track re-resolve and it must not rotate clients.
        val expectClen = inUseContentLength[videoId] ?: 0L
        mainHandler.post {
            val ch = activeChannel
            if (ch == null) { latch.countDown(); return@post }
            ch.invokeMethod(
                "resolveStream",
                mapOf("videoId" to videoId, "expectContentLength" to expectClen),
                object : MethodChannel.Result {
                    override fun success(res: Any?) {
                        (res as? Map<*, *>)?.let { m ->
                            val u = m["url"] as? String
                            if (!u.isNullOrEmpty()) {
                                val clen = (m["contentLength"] as? Number)?.toLong()
                                    ?: (m["contentLength"] as? String)?.toLongOrNull() ?: 0L
                                holder[0] = UrlEntry(
                                    u,
                                    (m["userAgent"] as? String)?.takeIf { it.isNotEmpty() } ?: DEFAULT_UA,
                                    clen,
                                    expiryFromUrl(u),
                                )
                            }
                        }
                        latch.countDown()
                    }
                    override fun error(code: String, msg: String?, details: Any?) { latch.countDown() }
                    override fun notImplemented() { latch.countDown() }
                },
            )
        }
        try {
            latch.await(20, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        val resolved = holder[0] ?: return null
        // The URL just resolved defines the format later re-resolves must match. It
        // is recorded only when absent (freshStart = false) because this is a
        // mid-track resolve.
        //
        // Returns the STORED entry, not `resolved`: seedUrl fills in the length from
        // the URL's `clen` when Dart sent none, and the fetch checks against it.
        return seedUrl(
            videoId, resolved.url, resolved.userAgent, resolved.contentLength,
            freshStart = (expectClen == 0L),
        )
    }

    // Load-error policy shared by every resolving source: keep playback alive
    // across the two screen-off failure modes instead of surfacing a fatal error.
    private val resilientPolicy = object : DefaultLoadErrorHandlingPolicy() {
        // Retry generously so a Doze radio cut / CDN gate rides out before the
        // player gives up (then Dart's heal is the last-resort fallback).
        override fun getMinimumLoadableRetryCount(dataType: Int): Int = 12

        override fun getRetryDelayMsFor(info: LoadErrorHandlingPolicy.LoadErrorInfo): Long {
            val cause = info.exception
            // 403/410: the URL is stale / IP-bound (Samsung Wi-Fi flap gave a new
            // egress IP). Drop it so the retry re-resolves a FRESH URL via Dart.
            if (cause is HttpDataSource.InvalidResponseCodeException &&
                (cause.responseCode == 403 || cause.responseCode == 410)) {
                // Always log the first line of each 403, before anything can return: the
                // full "403 DETAIL" dump below only runs when errorCount == 1, which a burst
                // of retries can skip. Values are URL parameters and byte offsets only (no
                // titles, queries or identity), so it's safe in release builds.
                try {
                    val ds0 = cause.dataSpec
                    val u0 = ds0.uri
                    fun p(k: String) = u0.getQueryParameter(k)
                    android.util.Log.w(
                        "AuvyPlayer",
                        "403 PROBE n=${info.errorCount} code=${cause.responseCode} " +
                            "pos=${ds0.position} len=${ds0.length} " +
                            "itag=${p("itag")} clen=${p("clen")} urlRange=${p("range")} " +
                            "hasPot=${p("pot") != null} hasN=${p("n") != null} " +
                            "expire=${p("expire")} now=${System.currentTimeMillis() / 1000} " +
                            "host=${u0.host}")
                } catch (e: Exception) {
                    android.util.Log.w(
                        "AuvyPlayer", "403 PROBE unavailable: ${e.javaClass.simpleName}")
                }
                // Is the URL being held actually stale? A 403 doesn't imply an expired
                // URL, and throwing away a still-valid URL means each retry gets a fresh one
                // that has never served bytes, which googlevideo can refuse for a mid-file
                // range. So retry the SAME URL first, and only re-resolve once same-URL
                // retries have failed or the URL really has expired.
                val key = currentResolveKey
                val cached = key?.let { songUrlCache[it] }
                val urlStillValid =
                    cached != null && cached.expiresAtMs > System.currentTimeMillis() + 10_000L
                val escalateToFreshUrl =
                    !urlStillValid || info.errorCount > SAME_URL_403_RETRIES
                if (escalateToFreshUrl) key?.let { songUrlCache.remove(it) }
                // Bounded: past getMinimumLoadableRetryCount this falls through to super,
                // which ends retries and hands over to Dart's error recovery, so a track whose
                // fresh URLs also 403 can't retry forever.
                //
                // On the first 403, log everything needed to diagnose it (at W, so it
                // survives release builds):
                //   • pos/len     → the byte offset it failed at
                //   • urlRange    → a range bound baked into the URL
                //   • hasPot/hasN → whether proof-of-origin / n parameters are present
                //   • expire/now  → whether the URL had expired
                //   • itag/clen   → which format, and the length it claims
                if (info.errorCount <= getMinimumLoadableRetryCount(C.DATA_TYPE_MEDIA)) {
                    if (info.errorCount == 1) {
                        try {
                            val ds = cause.dataSpec
                            val u = ds.uri
                            fun q(k: String) = u.getQueryParameter(k)
                            android.util.Log.w(
                                "AuvyPlayer",
                                "403 DETAIL pos=${ds.position} len=${ds.length} " +
                                    "itag=${q("itag")} clen=${q("clen")} urlRange=${q("range")} " +
                                    "hasPot=${q("pot") != null} hasN=${q("n") != null} " +
                                    "expire=${q("expire")} now=${System.currentTimeMillis() / 1000} " +
                                    "chunk=$CHUNK_LENGTH sessionChunk=${ChunkedDataSource.sessionChunkSize} " +
                                    "host=${u.host}"
                            )
                            // Dump the cache spans too: a request length that matches neither the chunk
                            // size nor clen usually means CacheDataSource is filling a hole between
                            // cached regions.
                            val c = getPlayerCache(appContext)
                            val k2 = currentResolveKey
                            if (k2 != null && isDebugBuild) {
                                android.util.Log.w(
                                    "AuvyPlayer",
                                    "403 CACHE key=$k2 cachedBytes=${c.getCachedBytes(k2, 0, Long.MAX_VALUE)} " +
                                        "holeAt=${c.getCachedLength(k2, ds.position, CHUNK_LENGTH)} " +
                                        "spans=${c.getCachedSpans(k2).joinToString { s -> "${s.position}+${s.length}" }}"
                                )
                            }
                            // Log the CDN's response headers (they often state the reason).
                            // headerFields can be null, and HttpURLConnection's map contains a NULL key
                            // (the status line), so iterate entries rather than destructuring
                            // (component1() would throw on the null key).
                            val headers = cause.headerFields
                            if (headers.isNullOrEmpty()) {
                                android.util.Log.w("AuvyPlayer", "403 HDR <none on exception>")
                            } else {
                                val wanted = setOf(
                                    "x-restrict-formats-hint", "content-type",
                                    "x-walled-garden", "content-length", "server",
                                    "x-bandwidth-est", "www-authenticate", "date",
                                    // Added: googlevideo names a range refusal here.
                                    "content-range", "accept-ranges", "x-content-type-options")
                                for (e in headers.entries) {
                                    val hk = e.key ?: continue // the status-line entry
                                    if (hk.lowercase() in wanted) {
                                        android.util.Log.w("AuvyPlayer", "403 HDR $hk=${e.value}")
                                    }
                                }
                            }
                        } catch (e: Exception) {
                            android.util.Log.w(
                                "AuvyPlayer",
                                "403 DETAIL unavailable: ${e.javaClass.simpleName} ${e.message}")
                        }
                    }
                    // Back off when fresh URLs keep failing: googlevideo ties a URL to the IP
                    // that fetched it, so while the network path is changing (e.g. a Wi-Fi/LTE
                    // flap) every new URL arrives already dead. The first escalation stays fast
                    // (an expired URL is the common case); each further one doubles. errorCount
                    // resets when a load succeeds, so no extra state is needed.
                    val escalations =
                        (info.errorCount - SAME_URL_403_RETRIES).coerceAtLeast(0)
                    // Cap the number of escalations as well as the delay, so a track that's
                    // genuinely blocked gives up after ~5.5s (three escalations of 0.5s + 1s + 2s
                    // on top of the same-URL retries) and Dart can move on.
                    if (escalations > MAX_403_ESCALATIONS) {
                        android.util.Log.w(
                            "AuvyPlayer",
                            "403/410 — $escalations fresh-url attempts all refused, " +
                                "FATAL, handing to Dart (try ${info.errorCount})")
                        // C.TIME_UNSET, NOT super. See the note at the other
                        // give-up below — delegating to super does not stop
                        // anything.
                        return C.TIME_UNSET
                    }
                    val delayMs =
                        if (escalations <= 1) 500L
                        else minOf(500L shl (escalations - 1), 2_000L)
                    android.util.Log.w(
                        "AuvyPlayer",
                        if (escalateToFreshUrl)
                            "403/410 on chunk — url expired or same-url retries spent, " +
                                "re-resolving in ${delayMs}ms (try ${info.errorCount})"
                        else
                            "403/410 on chunk — url still valid, RETRYING SAME URL (try ${info.errorCount})")
                    return delayMs
                }
                // Return C.TIME_UNSET to stop retrying; any other value (including super's)
                // is a delay before another attempt. This lets Dart recover promptly.
                android.util.Log.w("AuvyPlayer", "403/410 persisted past ${info.errorCount} tries — FATAL, letting Dart heal")
                // The moment a track stops being playable natively. Rare, and
                // the direct cause of a heal or a skip the listener notices.
                noteToDart("stream refused after ${info.errorCount} retries — handing back to Dart to heal")
                return C.TIME_UNSET
            }
            // Connectivity fault (radio asleep under Doze): the URL is fine — keep
            // retrying the SAME range, waiting for the radio to wake.
            if (ChunkedDataSource.isConnectivityError(cause)) {
                android.util.Log.w("AuvyPlayer", "network outage on chunk — waiting for radio (try ${info.errorCount})")
                // Only on the first attempt: this retries every couple of seconds while
                // the radio is asleep, and a note per retry would be exactly the per-tick
                // traffic noteToDart must avoid.
                if (info.errorCount == 1) {
                    noteToDart("chunk stalled — radio asleep, waiting for the network")
                }
                return minOf(2000L * info.errorCount.toLong(), 8000L)
            }
            return super.getRetryDelayMsFor(info)
        }
    }

    private fun createResolvingDataSourceFactory(): DataSource.Factory {
        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(false)
            .setConnectTimeoutMs(15000)
            .setReadTimeoutMs(15000)
            .setDefaultRequestProperties(mapOf("Connection" to "keep-alive"))
            // Attached to the HTTP factory, not to the cache one wrapping it:
            // this is the only layer where every byte is a byte actually spent.
            // See AudioTrafficCounter.
            .setTransferListener(AudioTrafficCounter)

        // CacheDataSource writes streamed bytes into the LRU play-cache (so
        // replays / re-buffers read from disk) and falls back to upstream on a
        // cache error. Only caches what actually streams — no speculative fetch.
        val cacheFactory = CacheDataSource.Factory()
            .setCache(getPlayerCache(appContext))
            .setUpstreamDataSourceFactory(httpFactory)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)

        val resolving = ResolvingDataSource.Factory(cacheFactory) { dataSpec ->
            val key = dataSpec.key ?: return@Factory dataSpec
            val cache = getPlayerCache(appContext)
            // Next 512 KB already on disk? Serve from cache — no URL, no network.
            if (cache.isCached(key, dataSpec.position, CHUNK_LENGTH)) {
                return@Factory dataSpec.subrange(dataSpec.uriPositionOffset, CHUNK_LENGTH)
            }
            currentResolveKey = key
            val entry = resolveUrlBlocking(key)
                ?: throw java.io.IOException("No stream URL for $key (resolve failed)")
            if (!SafeNativeNet.isPublicHttpUrl(entry.url)) {
                throw java.io.IOException("Blocked non-public stream URL")
            }
            dataSpec
                .withUri(Uri.parse(entry.url))
                .subrange(dataSpec.uriPositionOffset, CHUNK_LENGTH)
                .withAdditionalHeaders(mapOf("User-Agent" to entry.userAgent))
        }
        // Each cap above ended the read, and WebM takes an end that falls between two
        // elements for the end of the song. ContinuousDataSource reads on across them.
        return DataSource.Factory {
            ContinuousDataSource(resolving.createDataSource()) { key ->
                inUseContentLength[key] ?: songUrlCache[key]?.contentLength ?: 0L
            }
        }
    }

    /**
     * Plays a YouTube song from its whole file (TrackFetcher), starting as soon as
     * the first bytes are written: the player reads the file while it is fetched
     * (GrowingFileDataSource), so a tap costs the link and the first second of
     * audio rather than the whole download, and there is still one download.
     *
     * A song already on disk starts from it. One that can't be fetched, or turns
     * out to be too long to fetch (TrackFetcher), streams instead, from where the
     * player had got to. If the fetch can't be read while it runs, the song
     * waits for its whole file as before: the player keeps the previous song
     * (see awaitingVideo) until it is in.
     */
    private fun fetchThenPlay(videoId: String, autoPlay: Boolean) {
        val generation = ++playGeneration
        awaitingPlay = autoPlay
        heldStartMs = 0L
        val prevAwaiting = awaitingVideo
        val prevStreaming = streamingVideo
        val prevUpcoming = upcomingWanted
        val ready = TrackFetcher.take(videoId)
        if (ready != null || TrackFetcher.isLong(videoId)) {
            awaitingVideo = null
            streamingVideo = null
            upcomingWanted = null
            upcomingToFetch = null
            if (prevAwaiting != null && prevAwaiting != videoId) TrackFetcher.abortIfUnwanted(prevAwaiting)
            if (prevStreaming != null && prevStreaming != videoId) TrackFetcher.abortIfUnwanted(prevStreaming)
            if (prevUpcoming != null && prevUpcoming != videoId) TrackFetcher.abortIfUnwanted(prevUpcoming)
            if (isDebugBuild) {
                if (ready != null) {
                    android.util.Log.i("AuvyPlayer", "playVideo $videoId: fetched already, starting from disk")
                } else {
                    android.util.Log.i("AuvyPlayer", "playVideo $videoId: too long to fetch first; streaming it")
                }
            }
            if (ready != null) {
                startSong(localFileSource(ready, videoId), autoPlay, 0L)
                activeChannel?.invokeMethod("onFetched", mapOf("videoId" to videoId))
            } else {
                startSong(buildResolvingSource(videoId), autoPlay, 0L)
            }
            return
        }
        // Named before the upcoming is forgotten: a fetch ahead of this very song
        // is wanted all along, so it isn't stopped and started again.
        awaitingVideo = videoId
        streamingVideo = null
        upcomingWanted = null
        upcomingToFetch = null
        if (prevAwaiting != null && prevAwaiting != videoId) TrackFetcher.abortIfUnwanted(prevAwaiting)
        if (prevStreaming != null && prevStreaming != videoId) TrackFetcher.abortIfUnwanted(prevStreaming)
        if (prevUpcoming != null && prevUpcoming != videoId) TrackFetcher.abortIfUnwanted(prevUpcoming)
        // A paused player holds no wake lock, and the screen may be off (a skip from
        // the notification or the car): kept awake until the song is READY.
        holdTransitionLocks(appContext)
        TrackFetcher.fetch(videoId, ::createFetchDataSource, { fetchLength(videoId) },
            { songUrlCache.remove(videoId) }, mainHandler,
            { awaitingVideo == videoId || streamingVideo == videoId }) { file ->
            if (generation != playGeneration) return@fetch
            if (streamingVideo == videoId) {
                // The player is already reading it.
                if (file != null) {
                    if (isDebugBuild) android.util.Log.i("AuvyPlayer", "playVideo $videoId: whole on disk")
                    activeChannel?.invokeMethod("onFetched", mapOf("videoId" to videoId))
                    return@fetch
                }
                streamingVideo = null
                val at = if (player.currentMediaItem?.mediaId == videoId) player.currentPosition else 0L
                if (!TrackFetcher.isLong(videoId) && at <= 0L && songUrlCache[videoId] == null) {
                    // Initial resolve itself failed before any bytes played:
                    // let Dart's error/heal policy handle it instead of starting
                    // a second 12-retry ExoPlayer resolving source on a dead track.
                    if (isDebugBuild) android.util.Log.w("AuvyPlayer", "playVideo $videoId: unresolvable at start; skipping resolving fallback")
                    return@fetch
                }
                if (isDebugBuild) {
                    android.util.Log.w("AuvyPlayer", "playVideo $videoId: " +
                        (if (TrackFetcher.isLong(videoId)) "too long to fetch" else "fetch failed") +
                        " while playing; streaming it from ${at}ms")
                }
                startSong(buildResolvingSource(videoId), player.playWhenReady, at)
                return@fetch
            }
            awaitingVideo = null
            val held = heldStartMs
            heldStartMs = 0L
            if (file != null) {
                startSong(localFileSource(file, videoId), awaitingPlay, held)
                activeChannel?.invokeMethod("onFetched", mapOf("videoId" to videoId))
            } else {
                if (!TrackFetcher.isLong(videoId) && songUrlCache[videoId] == null) {
                    if (isDebugBuild) android.util.Log.w("AuvyPlayer", "playVideo $videoId: unresolvable; reporting error instead of resolving fallback")
                    activeChannel?.invokeMethod("onPlayerError", mapOf("playWhenReady" to awaitingPlay))
                    return@fetch
                }
                if (isDebugBuild) {
                    android.util.Log.w("AuvyPlayer", "playVideo $videoId: " +
                        (if (TrackFetcher.isLong(videoId)) "too long to fetch first" else "fetch failed") + ", streaming it instead")
                }
                startSong(buildResolvingSource(videoId), awaitingPlay, held)
            }
        }
        if (generation != playGeneration || awaitingVideo != videoId) return
        val progress = TrackFetcher.progressOf(videoId)
        if (progress != null) {
            // Plays as it arrives: the player takes the song now and reads the file
            // while it is written.
            awaitingVideo = null
            streamingVideo = videoId
            if (isDebugBuild) android.util.Log.i("AuvyPlayer", "playVideo $videoId: playing while it is fetched")
            startSong(growingFileSource(progress, videoId), autoPlay, 0L)
            return
        }
        // No fetch to read along (none could start): wait for the whole file.
        if (isDebugBuild) android.util.Log.i("AuvyPlayer", "playVideo $videoId: fetching the whole song, then playing the file")
        activeChannel?.invokeMethod("onBuffering", mapOf("buffering" to true, "midTrack" to false))
        silencePreviousSong()
    }

    /**
     * A song read from its file while it is fetched. Its URI is Auvy's own
     * scheme, never `file://`: the code that treats a file URI as a whole
     * fetched song (the waveform, a gapless queued file, discarding an
     * unreadable file) must not take a half-written one for it.
     */
    private fun growingFileSource(progress: TrackFetcher.Progress, mediaId: String): MediaSource {
        val item = MediaItem.Builder()
            .setUri(Uri.parse("auvy-fetching://${Uri.encode(mediaId)}"))
            .setMediaId(mediaId)
            .build()
        return ProgressiveMediaSource.Factory { GrowingFileDataSource(progress) }
            // A stopped fetch is reported at once rather than waited on again
            // three more times (a minute of silence before Dart could act).
            .setLoadErrorHandlingPolicy(object : DefaultLoadErrorHandlingPolicy() {
                override fun getRetryDelayMsFor(loadErrorInfo: LoadErrorHandlingPolicy.LoadErrorInfo): Long =
                    if (loadErrorInfo.exception is FetchStoppedException) C.TIME_UNSET
                    else super.getRetryDelayMsFor(loadErrorInfo)
            })
            .createMediaSource(item)
    }

    /**
     * The previous song stops the moment another is chosen, rather than playing
     * on under the new song's title until that one's file is in. Only when it is
     * playing; marked as Auvy's own pause ([quietPause]), so nothing tells Dart
     * the music stopped. The new song starts with the play intent as it is then.
     */
    private fun silencePreviousSong() {
        if (!player.isPlaying) return
        quietPause = true
        player.pause()
        android.util.Log.i("AuvyPlayer", "previous song stopped for the song change")
    }

    private fun startSong(source: MediaSource, autoPlay: Boolean, startMs: Long) {
        // A quiet pause whose event never came (it wasn't playing after all)
        // must not swallow a real one later.
        quietPause = false
        player.setMediaSource(source)
        if (startMs > 0) player.seekTo(startMs)
        player.playWhenReady = autoPlay
        player.prepare()
    }

    /**
     * In the playing song's last [PREFETCH_LEAD_MS], fetches the next song whole
     * (the iOS player's prefetchIfDue): queued from its file for a gapless change,
     * or kept for when Dart moves on. Dart hears onFetched, so a waveform slider on
     * screen can have the song's waveform ready before it starts.
     */
    fun prefetchIfDue(positionMs: Long, durationMs: Long, playing: Boolean) {
        val next = upcomingToFetch ?: return
        val leadMs = (PREFETCH_LEAD_MS * maxOf(1.0f, player.playbackParameters.speed)).toLong()
        if (!playing || durationMs <= 0 || durationMs - positionMs > leadMs) return
        upcomingToFetch = null
        if (isDebugBuild) android.util.Log.i("AuvyPlayer", "prefetch: fetching $next whole before its turn")
        TrackFetcher.fetch(next, ::createFetchDataSource, { fetchLength(next) },
            { songUrlCache.remove(next) }, mainHandler, { upcomingWanted == next }) { file ->
            if (upcomingWanted != next) return@fetch
            if (file == null) {
                if (isDebugBuild) android.util.Log.w("AuvyPlayer", "prefetch: $next failed; it is fetched when it plays")
                return@fetch
            }
            if (isDebugBuild) android.util.Log.i("AuvyPlayer", "prefetch: $next on disk before its turn")
            if (upcomingGapless) {
                val nextIdx = player.currentMediaItemIndex + 1
                if (player.mediaItemCount == nextIdx) {
                    player.addMediaSource(localFileSource(file, next))
                }
            }
            activeChannel?.invokeMethod("onFetched", mapOf("videoId" to next))
        }
    }

    /** The file of the item queued in the player for [videoId] (a gapless next song), or null. */
    private fun queuedFileUri(videoId: String): Uri? = (0 until player.mediaItemCount)
        .map { player.getMediaItemAt(it) }
        .firstOrNull { it.mediaId == videoId }
        ?.localConfiguration?.uri
        ?.takeIf { it.scheme == "file" || it.scheme == "content" }

    /**
     * The length of the format a fetch is reading: the URL just resolved names it
     * (seedUrl records `clen`), else the format pinned for the song; 0 if neither
     * knows. TrackFetcher checks the file against it, and starts over if a
     * refreshed URL is another format. Not the play-cache's record: that can be
     * another format's, cached under the same key by an earlier stream.
     */
    private fun fetchLength(videoId: String): Long =
        songUrlCache[videoId]?.contentLength?.takeIf { it > 0 }
            ?: inUseContentLength[videoId]?.takeIf { it > 0 } ?: 0L

    /**
     * The player's resolving source without the play-cache, for TrackFetcher:
     * bounded requests, the URL refreshed through Dart, the ranges joined.
     */
    private fun createFetchDataSource(): DataSource {
        val http = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(false)
            .setConnectTimeoutMs(15000)
            .setReadTimeoutMs(15000)
            .setDefaultRequestProperties(mapOf("Connection" to "keep-alive"))
            .setTransferListener(AudioTrafficCounter)
        val resolving = ResolvingDataSource.Factory(http) { dataSpec ->
            val key = dataSpec.key ?: return@Factory dataSpec
            val entry = resolveUrlBlocking(key)
                ?: throw java.io.IOException("No stream URL for $key (resolve failed)")
            if (!SafeNativeNet.isPublicHttpUrl(entry.url)) {
                throw java.io.IOException("Blocked non-public stream URL")
            }
            dataSpec
                .withUri(Uri.parse(entry.url))
                .subrange(dataSpec.uriPositionOffset, CHUNK_LENGTH)
                .withAdditionalHeaders(mapOf("User-Agent" to entry.userAgent))
        }
        val source = ContinuousDataSource(resolving.createDataSource()) { key ->
            inUseContentLength[key] ?: songUrlCache[key]?.contentLength ?: 0L
        }
        // The fetch feeds the same throughput estimate the quality choice reads.
        bandwidthMeter?.transferListener?.let { source.addTransferListener(it) }
        return source
    }

    // A YouTube track streamed rather than fetched first (the fetch failed, or it
    // is too long; see fetchThenPlay): a lazily-resolving, cached, self-healing
    // source. The MediaItem URI is just the videoId placeholder: the
    // ResolvingDataSource swaps in the real URL per chunk; customCacheKey keys the
    // play-cache.
    private fun buildResolvingSource(videoId: String): MediaSource {
        val mediaItem = MediaItem.Builder()
            .setMediaId(videoId)
            .setUri(videoId)
            .setCustomCacheKey(videoId)
            .build()
        return ProgressiveMediaSource.Factory(createResolvingDataSourceFactory())
            .setLoadErrorHandlingPolicy(resilientPolicy)
            .createMediaSource(mediaItem)
    }

    private fun buildSource(
        url: String,
        userAgent: String,
        contentLength: Long,
        mediaId: String = "",
    ): MediaSource {
        val requestProps = mutableMapOf("Connection" to "keep-alive")
        if (contentLength <= 0L && !url.contains(".m3u8", ignoreCase = true)) {
            requestProps["Icy-MetaData"] = "1"
        }

        // Bound every Range request to the known content length: googlevideo can
        // return 403 for open-ended ranges (bytes=N-), which ExoPlayer sends by
        // default, but serves bytes=N-END.
        //
        // ANDROID audio formats often omit `contentLength` (it arrives as 0), so fall
        // back to the URL's own `&clen=` parameter rather than an unbounded request.
        val clen = if (contentLength > 0) contentLength
            else Regex("[?&]clen=(\\d+)").find(url)?.groupValues?.getOrNull(1)?.toLongOrNull() ?: 0L

        if (isDebugBuild) {
            android.util.Log.i("AuvyPlayer", "buildSource arg=$contentLength clen=$clen chunked=${clen > 0} host=${Uri.parse(url).host}")
        }

        val uri = Uri.parse(url)

        // Live HLS radio (.m3u8): progressive playback can't parse a playlist, so
        // these stations failed. Route them through HlsMediaSource with live speed adjustment
        // so ExoPlayer smoothly prevents buffer starvation.
        if (clen <= 0L && url.contains(".m3u8", ignoreCase = true)) {
            if (isDebugBuild) {
                android.util.Log.i("AuvyPlayer", "buildSource HLS live stream host=${uri.host}")
            }
            val liveItem = MediaItem.Builder()
                .setUri(uri)
                .setMediaId(mediaId)
                .setLiveConfiguration(
                    MediaItem.LiveConfiguration.Builder()
                        .setMaxPlaybackSpeed(1.02f)
                        .setMinPlaybackSpeed(0.98f)
                        .build()
                )
                .build()
            return HlsMediaSource.Factory(publicOnly(userAgent, requestProps)).createMediaSource(liveItem)
        }

        val factory: DataSource.Factory = if (clen > 0) {
            // 512 KB bounded chunks over the SSRF/redirect-guarded OkHttp source so
            // podcasts/audiobooks with known Content-Length still enforce public-DNS
            // and no-HTTPS-downgrade checks on every hop.
            val safeHttpFactory = publicOnly(userAgent, requestProps)
            DataSource.Factory { ChunkedDataSource(safeHttpFactory.createDataSource(), 512L * 1024, clen) }
        } else {
            // No known length (live icecast/direct stream) — open-ended HTTP.
            publicOnly(userAgent, requestProps)
        }

        val mediaSourceFactory = ProgressiveMediaSource.Factory(factory)
            .setLoadErrorHandlingPolicy(failFastOn403)

        val progressiveItem = MediaItem.Builder()
            .setUri(uri)
            .setMediaId(mediaId)
            .build()
        return mediaSourceFactory.createMediaSource(progressiveItem)
    }
}

/// Radio and direct streams come from directories anyone can add to, and the
/// URL check before playing was text only: a station redirecting to the
/// router (or naming LAN segments in its playlist) was played from, and https
/// could fall back to http. These go through OkHttp, whose DNS hook refuses a
/// non-public address before any hop connects: the first URL and every
/// redirect, each HLS playlist and segment. The address checked is the one
/// connected to, so a name can't resolve public for the check and private for
/// the request.
private val radioClient: okhttp3.OkHttpClient by lazy {
    okhttp3.OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS)
        .dns(object : okhttp3.Dns {
            override fun lookup(hostname: String): List<java.net.InetAddress> {
                val addrs = okhttp3.Dns.SYSTEM.lookup(hostname)
                if (addrs.isEmpty() || addrs.any { !SafeNativeNet.isPublicAddress(it) }) {
                    throw java.net.UnknownHostException("Blocked non-public stream address")
                }
                return addrs
            }
        })
        // Redirects are followed here rather than by OkHttp, so each target is
        // checked before anything connects to it: a literal private IP (which
        // skips the DNS hook) and an https station handing off to plain http
        // are refused. http to https is allowed, as it was.
        .followRedirects(false)
        .addInterceptor { chain -> followPublicRedirects(chain) }
        .build()
}

private fun followPublicRedirects(chain: okhttp3.Interceptor.Chain): okhttp3.Response {
    var request = chain.request()
    var startedHttps = request.url.isHttps
    for (hop in 0..10) {
        val response = chain.proceed(request)
        if (!response.isRedirect) return response
        val next = response.header("Location")?.let { request.url.resolve(it) } ?: return response
        response.close()
        if (startedHttps && !next.isHttps) {
            throw java.io.IOException("Blocked https to http redirect")
        }
        if (!SafeNativeNet.isPlausiblePublicHttpUrl(next.toString())) {
            throw java.io.IOException("Blocked redirect to a non-public address")
        }
        if (next.isHttps) startedHttps = true
        val prev = request.url
        request = request.newBuilder().url(next).build()
        if (next.host != prev.host || next.port != prev.port || next.scheme != prev.scheme) {
            request = request.newBuilder()
                .removeHeader("Authorization")
                .removeHeader("Cookie")
                .build()
        }
    }
    throw java.net.ProtocolException("Too many redirects")
}

private fun publicOnly(userAgent: String, requestProps: Map<String, String>): DataSource.Factory {
    val okFactory = OkHttpDataSource.Factory(radioClient)
        .setUserAgent(userAgent)
        .setDefaultRequestProperties(requestProps)
        // Radio counts toward the data-usage tally like every other stream.
        .setTransferListener(AudioTrafficCounter)
    return DataSource.Factory { PublicOnlyDataSource(okFactory.createDataSource()) }
}

private class PublicOnlyDataSource(private val inner: DataSource) : DataSource {
    override fun addTransferListener(transferListener: androidx.media3.datasource.TransferListener) =
        inner.addTransferListener(transferListener)

    override fun open(dataSpec: DataSpec): Long {
        // Fails fast with a clear reason; the DNS hook above is what holds.
        if (!SafeNativeNet.isPublicHttpUrl(dataSpec.uri.toString())) {
            throw java.io.IOException("Blocked non-public stream address")
        }
        return inner.open(dataSpec)
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
        inner.read(buffer, offset, length)

    override fun getUri(): Uri? = inner.uri

    override fun getResponseHeaders(): Map<String, List<String>> = inner.responseHeaders

    override fun close() = inner.close()
}
