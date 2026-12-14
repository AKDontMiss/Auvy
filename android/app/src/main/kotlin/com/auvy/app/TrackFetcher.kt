package com.auvy.app

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.SystemClock
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * Fetches a YouTube song whole to a file: the player plays that file, starting
 * as soon as its first bytes are written (GrowingFileDataSource reads it while
 * it is fetched), its waveform is read from it once whole, and a song heard for
 * a while is kept by copying it (promoteFromPlayCache). The next song is fetched
 * the same way in the current one's last seconds, so it starts from disk.
 *
 * The bytes come through the player's own resolving source without the
 * play-cache: bounded 512 KB requests (googlevideo refuses large ones), the URL
 * refreshed through Dart when it runs out, ContinuousDataSource joining the
 * ranges. A refused URL (403/410) is forgotten so the next attempt resolves a new
 * one; a dropped connection resumes where it stopped, unless the new URL is
 * another format, whose bytes would not continue the ones written. A song is
 * written to `<id>.part` and renamed `<id>.audio` only when whole, so a file
 * under that name is always complete. The newest few are kept; older ones are
 * removed.
 *
 * Each caller says whether it still wants the song. Once none has for a second
 * (the song was skipped, or is no longer next), the fetch stops, as iOS stops a
 * skipped song's download, so a skip costs only what had arrived.
 *
 * A song over about 20 minutes (a mix, a long video) is not fetched: whole, it
 * would keep the listener waiting while it downloads, and no waveform is drawn
 * past 20 minutes anyway. The player streams it instead (iOS can't, which is
 * why it fetches everything).
 */
@OptIn(UnstableApi::class)
object TrackFetcher {
    private const val TAG = "TrackFetcher"
    /** As many as the iOS player keeps: the playing song, the next, and spare. */
    private const val KEEP = 4
    private const val ATTEMPTS = 4
    /** How long no caller may want a song before its fetch stops. */
    private const val DROP_AFTER_MS = 1_000L

    /** About 20 minutes at the highest audio bitrate offered (~160 kbps). */
    private const val LONG_BYTES = 24L * 1024 * 1024

    /** An id safe to use as a file name as it is (see [stem]). */
    private val PLAIN_ID = Regex("^[A-Za-z0-9_-]{1,64}$")

    /** Songs found to be over [LONG_BYTES], so they aren't opened again to learn it. */
    private val long = ConcurrentHashMap.newKeySet<String>()

    /**
     * Allow up to 4 concurrent fetches so rapid skips and prefetching do not
     * stall behind a cancelling socket. The threads end after a minute unused.
     */
    private val executor = ThreadPoolExecutor(4, 4, 60L, TimeUnit.SECONDS, LinkedBlockingQueue())
        .apply { allowCoreThreadTimeOut(true) }

    /** Active upstream DataSources keyed by videoId so unwanted fetches can abort immediately. */
    private val activeSources = ConcurrentHashMap<String, DataSource>()

    /** Active download worker threads keyed by videoId so aborts can interrupt immediately. */
    private val activeThreads = ConcurrentHashMap<String, Thread>()

    /**
     * Dedicated single-thread daemon executor for closing aborted DataSources so
     * aborting when all 4 [executor] threads are saturated never deadlocks behind them.
     */
    private val abortExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "auvy-fetch-abort").apply { isDaemon = true }
    }

    private class Waiter(val wanted: () -> Boolean, val done: (File?) -> Unit)

    /**
     * A fetch under way, as a reader of its file sees it (GrowingFileDataSource):
     * the file as it is named now (`.part`, then `.audio` once whole), how many
     * bytes are in it, the length of the format being written (0 until known),
     * a count that changes whenever the file starts over, whether it is whole,
     * and whether it terminated unsuccessfully.
     */
    class Progress(initial: File) {
        val lock = Object()
        @Volatile var file: File = initial
        @Volatile var written = 0L
        @Volatile var length = 0L
        @Volatile var generation = 0
        @Volatile var whole = false
        @Volatile var failed = false

        fun notifyWaiters() {
            synchronized(lock) { lock.notifyAll() }
        }
    }

    /** The fetches under way, for a player that starts on a song before it is whole. */
    private val live = ConcurrentHashMap<String, Progress>()

    /** The fetch of [videoId] under way, or null. */
    fun progressOf(videoId: String): Progress? = live[videoId]

    /** Songs being fetched and who is waiting for each. Main thread only. */
    private val inFlight = HashMap<String, MutableList<Waiter>>()

    /** The same waiters' wishes, for the fetching thread to read. */
    private val wishes = ConcurrentHashMap<String, List<() -> Boolean>>()

    @Volatile private var dir: File? = null
    @Volatile private var isDebugBuild: Boolean = false

    fun setUp(context: Context) {
        isDebugBuild = (context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (dir != null) return
        dir = File(context.cacheDir, "auvy-tracks").apply {
            mkdirs()
            // Once per process, before any fetch: a `.part` left by a process that
            // was killed mid-fetch is never finished (a fetch starts its file anew),
            // so it would otherwise stay on disk.
            listFiles { f -> f.name.endsWith(".part") }?.forEach { it.delete() }
        }
    }

    /**
     * The file-name stem for [videoId]. Ids also arrive from outside (a Listen
     * Together guest's track, an imported backup), and one like `../../x` would
     * put a file, or delete one, outside this folder. A plain id (letters,
     * digits, `_`, `-`, as every YouTube id is) is used as it is, so fetched
     * files keep their names; anything else becomes `h_` and the first 32 hex
     * digits of its SHA-256 (the same rule as safe_file_stem.dart).
     */
    private fun stem(videoId: String): String {
        if (PLAIN_ID.matches(videoId)) return videoId
        val digest = java.security.MessageDigest.getInstance("SHA-256")
            .digest(videoId.toByteArray(Charsets.UTF_8))
        return "h_" + digest.joinToString("") { "%02x".format(it) }.substring(0, 32)
    }

    /** The whole fetched file for [videoId], or null. */
    fun fileFor(videoId: String): File? =
        dir?.let { File(it, "${stem(videoId)}.audio") }?.takeIf { it.isFile && it.length() > 0 }

    /** [videoId]'s fetched file, marked as just used so it is kept, or null. */
    fun take(videoId: String): File? =
        fileFor(videoId)?.also { it.setLastModified(System.currentTimeMillis()) }

    /**
     * Deletes the file the player failed to read, if it is a fetched song, so the
     * next play of it fetches it again instead of failing the same way.
     */
    fun discardIfFetched(uri: Uri?): Boolean {
        val d = dir ?: return false
        val file = uri?.takeIf { it.scheme == "file" }?.path?.let { File(it) } ?: return false
        if (file.parentFile?.canonicalPath != d.canonicalPath || !file.name.endsWith(".audio")) return false
        return file.delete()
    }

    /** Whether [videoId] is known to be too long to fetch (see [LONG_BYTES]). */
    fun isLong(videoId: String) = videoId in long

    /** Whether [videoId] is being fetched now. Main thread only. */
    fun isFetching(videoId: String) = inFlight.containsKey(videoId)

    /**
     * Immediately closes the active upstream socket for [videoId] if no waiter
     * still wants it, preventing zombie fetches from burning bandwidth/pool slots
     * after a track skip.
     */
    fun abortIfUnwanted(videoId: String?) {
        if (videoId.isNullOrEmpty()) return
        if (wishes[videoId]?.any { it() } == true) return
        activeThreads[videoId]?.interrupt()
        activeSources.remove(videoId)?.let { ds ->
            abortExecutor.execute {
                try { ds.close() } catch (_: Exception) {}
            }
        }
    }

    /**
     * Calls [done] on the main thread with the whole file, or null if it could not
     * be fetched or nobody wanted it any more. A song already fetched answers at
     * once; one being fetched adds [done] to its waiters. [source] opens the song
     * through the resolving source, [expected] is the length of the format being
     * read (0 if not known), [dropUrl] forgets a refused URL, [wanted] says whether
     * this caller still wants the song (read from the fetching thread). Call on
     * the main thread.
     */
    fun fetch(
        videoId: String,
        source: () -> DataSource,
        expected: () -> Long,
        dropUrl: () -> Unit,
        main: Handler,
        wanted: () -> Boolean,
        done: (File?) -> Unit,
    ) {
        take(videoId)?.let { file ->
            done(file)
            return
        }
        if (isLong(videoId)) {
            done(null)
            return
        }
        val waiter = Waiter(wanted, done)
        val waiting = inFlight[videoId]
        if (waiting != null) {
            waiting.add(waiter)
            wishes[videoId] = waiting.map { it.wanted }
            return
        }
        inFlight[videoId] = mutableListOf(waiter)
        wishes[videoId] = listOf(wanted)
        start(videoId, source, expected, dropUrl, main)
    }

    private fun start(videoId: String, source: () -> DataSource, expected: () -> Long, dropUrl: () -> Unit, main: Handler) {
        // Published here, on the main thread, so a player starting on this song
        // right after fetch() finds it.
        val d = dir
        val progress = d?.let { Progress(File(it, "${stem(videoId)}.part")) }
        if (progress != null) live[videoId] = progress
        executor.execute {
            val outcome = try {
                download(videoId, source, expected, dropUrl, progress)
            } finally {
                if (progress != null) {
                    if (!progress.whole) progress.failed = true
                    progress.notifyWaiters()
                    live.remove(videoId, progress)
                }
            }
            main.post {
                val waiters = inFlight.remove(videoId) ?: return@post
                if (outcome.dropped) {
                    // Wanted again after the fetch decided to stop: fetched afresh for
                    // those who want it now. Mark the old Progress with a bumped generation
                    // so any GrowingFileDataSource attached to it fails over immediately
                    // instead of stalling for STALL_MS (20s).
                    progress?.let {
                        it.generation = it.generation + 1
                        it.failed = true
                        it.notifyWaiters()
                    }
                    val still = waiters.filter { it.wanted() }
                    if (still.isNotEmpty()) {
                        inFlight[videoId] = still.toMutableList()
                        wishes[videoId] = still.map { it.wanted }
                        start(videoId, source, expected, dropUrl, main)
                        waiters.filterNot { it in still }.forEach { it.done(null) }
                        return@post
                    }
                }
                wishes.remove(videoId)
                waiters.forEach { it.done(outcome.file) }
            }
        }
    }

    private class Outcome(val file: File?, val dropped: Boolean = false)

    private fun download(
        videoId: String,
        source: () -> DataSource,
        expected: () -> Long,
        dropUrl: () -> Unit,
        progress: Progress?,
    ): Outcome {
        val d = dir ?: return Outcome(null)
        val part = File(d, "${stem(videoId)}.part")
        val whole = File(d, "${stem(videoId)}.audio")
        part.delete()
        var unwantedSince = 0L
        fun stillWanted(): Boolean {
            if (wishes[videoId]?.any { it() } != false) {
                unwantedSince = 0L
                return true
            }
            val now = SystemClock.elapsedRealtime()
            if (unwantedSince == 0L) unwantedSince = now
            return now - unwantedSince < DROP_AFTER_MS
        }
        fun spec(at: Long) = DataSpec.Builder().setUri(Uri.parse(videoId)).setKey(videoId).setPosition(at).build()
        var written = 0L
        // The length of the format the bytes written so far belong to.
        var length = 0L
        // Stopped because nobody wanted it (not a failure); decided once, so a wish
        // that returns just after can't turn it into one.
        var dropped = false
        val worker = Thread.currentThread()
        activeThreads[videoId] = worker
        try {
        for (attempt in 1..ATTEMPTS) {
            if (!stillWanted()) { dropped = true; break }
            val ds = source()
            activeSources[videoId] = ds
            try {
                ds.open(spec(written))
                // The open resolved the URL, so this is the format now being read.
                val total = expected()
                if (written > 0 && length > 0 && total > 0 && total != length) {
                    if (isDebugBuild) Log.w(TAG, "$videoId is another format after a new URL ($length → $total bytes); starting over")
                    ds.close()
                    part.delete()
                    written = 0L
                    // Bump generation BEFORE resetting written so a concurrent reader
                    // never sees written=0 under the old generation.
                    progress?.let {
                        it.generation++
                        it.written = 0L
                        it.notifyWaiters()
                    }
                    ds.open(spec(0L))
                }
                if (total > LONG_BYTES) {
                    if (long.size > 64) long.clear()
                    long.add(videoId)
                    part.delete()
                    if (isDebugBuild) Log.i(TAG, "$videoId is ${total / (1024 * 1024)} MB, too long to fetch first; it streams")
                    return Outcome(null)
                }
                if (total > 0) length = total
                progress?.length = length
                FileOutputStream(part, true).use { out ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (!stillWanted()) { dropped = true; break }
                        if (length > 0 && written >= length) break
                        val n = ds.read(buffer, 0, buffer.size)
                        if (n == C.RESULT_END_OF_INPUT) break
                        if (written + n > LONG_BYTES) {
                            // Stream had unknown length and grew past the pre-fetch cap:
                            // bail out cleanly so playback falls back to direct streaming
                            // instead of filling device storage.
                            if (long.size > 64) long.clear()
                            long.add(videoId)
                            part.delete()
                            progress?.let {
                                it.failed = true
                                it.notifyWaiters()
                            }
                            if (isDebugBuild) {
                                Log.i(TAG, "$videoId exceeded ${LONG_BYTES / (1024 * 1024)} MB cap while streaming; falling back")
                            }
                            return Outcome(null)
                        }
                        out.write(buffer, 0, n)
                        written += n
                        // After the write: a reader never reads past what is in the file.
                        progress?.written = written
                        progress?.notifyWaiters()
                    }
                }
                if (dropped) break
                if (length > 0 && written < length) {
                    // Ended short of the song's length: the rest is fetched on the next try.
                    if (isDebugBuild) Log.w(TAG, "$videoId ended at $written of $length bytes (try $attempt)")
                    continue
                }
                if (written <= 0 || !part.renameTo(whole)) break
                progress?.let {
                    it.file = whole
                    it.whole = true
                    it.notifyWaiters()
                }
                prune(d, keep = videoId)
                if (isDebugBuild) Log.i(TAG, "$videoId fetched whole (${written / 1024} KB)")
                return Outcome(whole)
            } catch (e: HttpDataSource.InvalidResponseCodeException) {
                if (e.responseCode == 403 || e.responseCode == 410) dropUrl()
                if (isDebugBuild) Log.w(TAG, "$videoId refused (${e.responseCode}) at $written bytes (try $attempt)")
            } catch (e: IOException) {
                if (!stillWanted()) { dropped = true; break }
                if (isDebugBuild) Log.w(TAG, "$videoId interrupted at $written bytes (try $attempt): ${e.message}")
                // Resolution itself failed with zero bytes fetched: Dart already
                // swept all InnerTube clients, so stop instead of spinning 3 more
                // sweeps with 1s–4s sleeps on an unavailable upload.
                if (written == 0L && e.message?.contains("(resolve failed)") == true) break
                try { Thread.sleep(1000L * attempt) } catch (_: InterruptedException) { break }
            } finally {
                activeSources.remove(videoId, ds)
                try { ds.close() } catch (_: Exception) {}
            }
        }
        } finally {
            activeThreads.remove(videoId, worker)
            // Clear any leftover interrupt flag so this pooled thread starts clean
            // for the next track queued on [executor].
            Thread.interrupted()
        }
        part.delete()
        progress?.let {
            if (!it.whole) {
                it.failed = true
                it.notifyWaiters()
            }
        }
        if (dropped) {
            if (isDebugBuild) Log.i(TAG, "$videoId no longer wanted; stopped at ${written / 1024} KB")
            return Outcome(null, dropped = true)
        }
        if (isDebugBuild) Log.w(TAG, "$videoId could not be fetched whole")
        return Outcome(null)
    }

    /** Keeps the newest few fetched songs, always [keep], and never any live fetch. */
    private fun prune(d: File, keep: String) {
        val keepName = "${stem(keep)}.audio"
        val liveNames = live.keys.map { "${stem(it)}.audio" }.toSet()
        val files = d.listFiles { f -> f.name.endsWith(".audio") }?.sortedByDescending { it.lastModified() } ?: return
        for (f in files.drop(KEEP)) {
            if (f.name != keepName && f.name !in liveNames) f.delete()
        }
    }
}
