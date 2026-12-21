package com.auvy.app

import android.net.Uri
import android.os.SystemClock
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSpec
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InterruptedIOException
import java.io.RandomAccessFile

/**
 * Reads a song's file while TrackFetcher is still writing it, so the song
 * starts as soon as its first bytes are in instead of once all of it is.
 * There is one download: the player reads the bytes the fetch writes, and the
 * finished file is the same whole file the waveform and "keep what was heard"
 * read.
 *
 * A read that reaches what has been written waits for more (a seek past it
 * waits for the fetch to get there). The wait ends at once if the player lets
 * go of the source (its loader thread is interrupted), and gives up after
 * [STALL_MS] with nothing new written, so a fetch that stopped can never hang
 * the player: the error that follows goes to Dart's recovery like any other.
 *
 * The file can change under a reader in two ways. When whole, it is renamed
 * from `.part` to `.audio`: an open handle reads on, and a later open (every
 * seek opens again) takes [TrackFetcher.Progress.file], which names the file as
 * it is now. When a refreshed URL is another format, the file starts over: the
 * bytes already read belong to the old format, so the read fails rather than
 * splice two encodes together.
 */
/**
 * The fetch a [GrowingFileDataSource] reads stopped, or started over in another
 * format. Not retried by the player (see growingFileSource): the reader has
 * already waited its full stall limit, and Dart's recovery, not another wait
 * on the same fetch, is what can fix it.
 */
class FetchStoppedException(message: String) : IOException(message)

@OptIn(UnstableApi::class)
class GrowingFileDataSource(
    private val progress: TrackFetcher.Progress,
) : BaseDataSource(/* isNetwork = */ false) {

    companion object {
        /** How long a read waits with nothing new written before it gives up. */
        private const val STALL_MS = 20_000L
        private const val POLL_MS = 15L
    }

    private var uri: Uri? = null
    private var file: RandomAccessFile? = null
    private var position = 0L
    private var generation = 0
    private var opened = false

    override fun open(dataSpec: DataSpec): Long {
        try { file?.close() } catch (_: Exception) {}
        file = null
        uri = dataSpec.uri
        transferInitializing(dataSpec)
        generation = progress.generation
        position = dataSpec.position
        awaitBytes(position)
        file = openFile().also { it.seek(position) }
        opened = true
        transferStarted(dataSpec)
        val length = progress.length
        return if (length > 0) (length - position).coerceAtLeast(0L) else C.LENGTH_UNSET.toLong()
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        while (true) {
            val total = progress.length
            if (total > 0 && position >= total) return C.RESULT_END_OF_INPUT
            if (!awaitBytes(position)) return C.RESULT_END_OF_INPUT
            val available = progress.written - position
            if (available <= 0L) {
                if (progress.generation != generation) {
                    throw FetchStoppedException("the fetch started over in another format")
                }
                continue
            }
            val n = file!!.read(buffer, offset, minOf(length.toLong(), available).toInt())
            if (n < 0) return C.RESULT_END_OF_INPUT
            position += n
            bytesTransferred(n)
            return n
        }
    }

    /**
     * Waits until the byte at [at] has been written. False when the file is
     * whole and ends before it (the end of the song). Uses monitor wait/notify
     * so writes, completion, and failure wake the reader immediately.
     */
    private fun awaitBytes(at: Long): Boolean {
        var lastWritten = progress.written
        var lastChange = SystemClock.elapsedRealtime()
        while (true) {
            if (progress.generation != generation) {
                throw FetchStoppedException("the fetch started over in another format")
            }
            val written = progress.written
            if (written > at) return true
            if (progress.whole) return false
            if (progress.failed) {
                throw FetchStoppedException("the fetch stopped or failed before byte $at")
            }
            if (written != lastWritten) {
                lastWritten = written
                lastChange = SystemClock.elapsedRealtime()
            } else if (SystemClock.elapsedRealtime() - lastChange > STALL_MS) {
                throw FetchStoppedException("nothing new fetched for ${STALL_MS / 1000}s at byte $at")
            }
            synchronized(progress.lock) {
                if (progress.generation != generation ||
                    progress.written > at ||
                    progress.whole ||
                    progress.failed) {
                    return@synchronized
                }
                try {
                    progress.lock.wait(POLL_MS * 10)
                } catch (e: InterruptedException) {
                    Thread.currentThread().interrupt()
                    throw InterruptedIOException("released while waiting for bytes")
                }
            }
        }
    }

    /** The file as it is named now; falls back to the renamed .audio path if renamed mid-open. */
    private fun openFile(): RandomAccessFile = try {
        RandomAccessFile(progress.file, "r")
    } catch (e: FileNotFoundException) {
        val current = progress.file
        if (current.name.endsWith(".part")) {
            val whole = java.io.File(current.parentFile, current.name.removeSuffix(".part") + ".audio")
            if (whole.exists()) return RandomAccessFile(whole, "r")
        }
        RandomAccessFile(progress.file, "r")
    }

    override fun getUri(): Uri? = uri

    override fun close() {
        uri = null
        try {
            file?.close()
        } finally {
            file = null
            if (opened) {
                opened = false
                transferEnded()
            }
        }
    }
}
