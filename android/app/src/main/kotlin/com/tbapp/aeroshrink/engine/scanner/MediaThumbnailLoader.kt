package com.tbapp.aeroshrink.engine.scanner

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.util.Size
import java.io.ByteArrayOutputStream

data class LoadedThumbnail(
    val assetId: String,
    val jpegBytes: ByteArray?,
    val width: Int,
    val height: Int,
)

class MediaThumbnailLoader(
    context: Context,
    private val sdkInt: Int = Build.VERSION.SDK_INT,
) {
    private val resolver: ContentResolver = context.applicationContext.contentResolver

    fun load(assetId: String, sourceUri: String, maxEdgePx: Int): LoadedThumbnail {
        val edge = maxEdgePx.coerceIn(64, 512)
        val uri = Uri.parse(sourceUri)
        var bitmap: Bitmap? = null
        return try {
            bitmap = if (sdkInt >= Build.VERSION_CODES.Q) {
                resolver.loadThumbnail(uri, Size(edge, edge), null)
            } else {
                decodeSampled(uri, edge)
            }
            val bmp = bitmap
            if (bmp == null) {
                LoadedThumbnail(assetId, null, 0, 0)
            } else {
                val stream = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.JPEG, 80, stream)
                LoadedThumbnail(
                    assetId = assetId,
                    jpegBytes = stream.toByteArray(),
                    width = bmp.width,
                    height = bmp.height,
                )
            }
        } catch (_: Throwable) {
            LoadedThumbnail(assetId, null, 0, 0)
        } finally {
            bitmap?.recycle()
        }
    }

    private fun decodeSampled(uri: Uri, edge: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { input ->
            BitmapFactory.decodeStream(input, null, bounds)
        } ?: return null
        val sample = BitmapFactory.Options().apply {
            inSampleSize = calculateInSampleSize(bounds.outWidth, bounds.outHeight, edge)
        }
        return resolver.openInputStream(uri)?.use { input ->
            BitmapFactory.decodeStream(input, null, sample)
        }
    }

    private fun calculateInSampleSize(width: Int, height: Int, edge: Int): Int {
        var inSampleSize = 1
        var halfH = height / 2
        var halfW = width / 2
        while (halfH / inSampleSize >= edge && halfW / inSampleSize >= edge) {
            inSampleSize *= 2
        }
        return inSampleSize.coerceAtLeast(1)
    }
}
