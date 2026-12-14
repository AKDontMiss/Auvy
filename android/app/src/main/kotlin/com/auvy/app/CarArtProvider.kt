package com.auvy.app

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

/**
 * Gives Android Auto the library's own collection tiles (the shattered heart of
 * Liked Songs, the 50 of My Top 50, …) in the user's accent colour, so the car's
 * grids look like the app instead of a row of album covers.
 *
 * The tiles are Flutter assets, which the car can't open: it loads art only from
 * a content:// or android.resource:// address. Copying them into res/ would ship
 * every tile twice, so this serves `content://com.auvy.app.carart/<name>_<colour>`
 * from the assets instead. Only the names in [TILE] are served, read-only; they
 * are images every copy of the app carries, never anything of the user's.
 *
 * Each answer is a whole file, not a slice of the APK: some image loaders open a
 * content address with openFileDescriptor, which refuses a slice ("Not a whole
 * file"). Each allowlisted tile is materialized once under cacheDir/car_art/ so
 * repeated calls reuse one bounded cache (~36 files max) without temp-file churn.
 */
class CarArtProvider : ContentProvider() {

    override fun onCreate() = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("read-only")
        val segments = uri.pathSegments
        if (segments.size == 2 && segments[0] == "cover") return openCover(segments[1])
        val name = segments.singleOrNull()
        if (name == null || !TILE.matches(name)) throw FileNotFoundException(uri.toString())
        val ctx = context ?: throw FileNotFoundException(uri.toString())
        try {
            // Cache each allowlisted tile once under cacheDir/car_art/ so repeated
            // external openFile() calls share one bounded file (~800 KB max total)
            // instead of allocating/unlinking a fresh ~25 KB temp inode per open FD.
            val dir = File(ctx.cacheDir, "car_art").apply { mkdirs() }
            val copy = File(dir, "$name.webp")
            if (!copy.isFile || copy.length() == 0L) {
                synchronized(CarArtProvider::class.java) {
                    if (!copy.isFile || copy.length() == 0L) {
                        val tmp = File(dir, "$name.webp.tmp")
                        ctx.assets.open("flutter_assets/assets/images/$name.webp").use { input ->
                            tmp.outputStream().use { input.copyTo(it) }
                        }
                        if (!tmp.renameTo(copy)) {
                            tmp.copyTo(copy, overwrite = true)
                            tmp.delete()
                        }
                    }
                }
            }
            return ParcelFileDescriptor.open(copy, ParcelFileDescriptor.MODE_READ_ONLY)
        } catch (e: IOException) {
            // A full disk, say: the car shows its placeholder, as for any missing art.
            throw FileNotFoundException("$uri: ${e.message}")
        }
    }

    /**
     * A downloaded song's cover, `content://com.auvy.app.carart/cover/<file>`:
     * the car can't read the app's private files, so without this a downloaded
     * song had no picture in the car (Flow serves its art the same way). Only
     * cover files of the audio cache, by name, read-only, and only to Android
     * Auto: unlike the tiles these are the user's own (what they listen to).
     */
    private fun openCover(file: String): ParcelFileDescriptor {
        if (!COVER.matches(file)) throw FileNotFoundException(file)
        if (callingPackage !in COVER_READERS) throw SecurityException("not for ${callingPackage}")
        val ctx = context ?: throw FileNotFoundException(file)
        val cover = File(File(ctx.getDir("flutter", android.content.Context.MODE_PRIVATE), "audio_cache"), file)
        if (!cover.isFile) throw FileNotFoundException(file)
        return ParcelFileDescriptor.open(cover, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri) =
        if (uri.pathSegments.firstOrNull() == "cover") "image/jpeg" else "image/webp"

    override fun query(uri: Uri, projection: Array<String>?, selection: String?,
                       selectionArgs: Array<String>?, sortOrder: String?): Cursor? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun update(uri: Uri, values: ContentValues?, selection: String?,
                        selectionArgs: Array<String>?) = 0

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<String>?) = 0

    private companion object {
        /** The library's tiles (assets/images), in each accent's colour. */
        /** A song's or a collection's cover in the audio cache. */
        val COVER = Regex("(col)?cover_[A-Za-z0-9_-]{1,120}\\.jpg")

        /** Android Auto (the phone app that draws the car's screens), and Auvy. */
        val COVER_READERS = setOf("com.google.android.projection.gearhead", "com.auvy.app")

        val TILE = Regex("(liked_songs|top_50|weekly_discovery|download|cached|playlist)_(cyan|green|orange|pink|purple|red)")
    }
}
