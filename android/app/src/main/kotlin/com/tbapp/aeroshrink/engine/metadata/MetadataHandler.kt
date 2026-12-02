package com.tbapp.aeroshrink.engine.metadata

import androidx.exifinterface.media.ExifInterface
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.charset.StandardCharsets

/**
 * Handles EXIF preservation (Library Shrink mode), 100% GPS/camera privacy stripping
 * (Share Sheet Privacy mode), orientation consistency via explicit `pixelsAlreadyOriented`,
 * and multi-chunk JPEG APP2 ICC_PROFILE preservation.
 */
object MetadataHandler {
    private val XMP_PREFIX = "http://ns.adobe.com/xap/1.0/\u0000".toByteArray(StandardCharsets.US_ASCII)
    private val EXTENDED_XMP_PREFIX = "http://ns.adobe.com/xmp/extension/\u0000".toByteArray(StandardCharsets.US_ASCII)
    private val ICC_PREFIX = "ICC_PROFILE\u0000".toByteArray(StandardCharsets.US_ASCII)
    private val EXIF_PREFIX = "Exif\u0000\u0000".toByteArray(StandardCharsets.US_ASCII)

    private val LIBRARY_PRESERVED_TAGS = listOf(
        // Timestamps
        ExifInterface.TAG_DATETIME_ORIGINAL,
        ExifInterface.TAG_DATETIME_DIGITIZED,
        ExifInterface.TAG_DATETIME,
        ExifInterface.TAG_SUBSEC_TIME,
        ExifInterface.TAG_SUBSEC_TIME_ORIGINAL,
        ExifInterface.TAG_SUBSEC_TIME_DIGITIZED,
        ExifInterface.TAG_OFFSET_TIME,
        ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
        ExifInterface.TAG_OFFSET_TIME_DIGITIZED,
        // GPS coordinates & telemetry
        ExifInterface.TAG_GPS_LATITUDE,
        ExifInterface.TAG_GPS_LATITUDE_REF,
        ExifInterface.TAG_GPS_LONGITUDE,
        ExifInterface.TAG_GPS_LONGITUDE_REF,
        ExifInterface.TAG_GPS_ALTITUDE,
        ExifInterface.TAG_GPS_ALTITUDE_REF,
        ExifInterface.TAG_GPS_TIMESTAMP,
        ExifInterface.TAG_GPS_DATESTAMP,
        ExifInterface.TAG_GPS_PROCESSING_METHOD,
        ExifInterface.TAG_GPS_SPEED,
        ExifInterface.TAG_GPS_SPEED_REF,
        ExifInterface.TAG_GPS_IMG_DIRECTION,
        ExifInterface.TAG_GPS_IMG_DIRECTION_REF,
        // Camera, lens & capture params
        ExifInterface.TAG_MAKE,
        ExifInterface.TAG_MODEL,
        ExifInterface.TAG_LENS_MAKE,
        ExifInterface.TAG_LENS_MODEL,
        ExifInterface.TAG_LENS_SPECIFICATION,
        ExifInterface.TAG_F_NUMBER,
        ExifInterface.TAG_EXPOSURE_TIME,
        ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
        ExifInterface.TAG_FOCAL_LENGTH,
        ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM,
        ExifInterface.TAG_FLASH,
        ExifInterface.TAG_WHITE_BALANCE,
        ExifInterface.TAG_COLOR_SPACE,
    )

    private val PRIVACY_STRIPPED_TAGS = listOf(
        ExifInterface.TAG_GPS_LATITUDE,
        ExifInterface.TAG_GPS_LATITUDE_REF,
        ExifInterface.TAG_GPS_LONGITUDE,
        ExifInterface.TAG_GPS_LONGITUDE_REF,
        ExifInterface.TAG_GPS_ALTITUDE,
        ExifInterface.TAG_GPS_ALTITUDE_REF,
        ExifInterface.TAG_GPS_TIMESTAMP,
        ExifInterface.TAG_GPS_DATESTAMP,
        ExifInterface.TAG_GPS_PROCESSING_METHOD,
        ExifInterface.TAG_GPS_SPEED,
        ExifInterface.TAG_GPS_SPEED_REF,
        ExifInterface.TAG_GPS_TRACK,
        ExifInterface.TAG_GPS_TRACK_REF,
        ExifInterface.TAG_GPS_IMG_DIRECTION,
        ExifInterface.TAG_GPS_IMG_DIRECTION_REF,
        ExifInterface.TAG_GPS_DEST_LATITUDE,
        ExifInterface.TAG_GPS_DEST_LATITUDE_REF,
        ExifInterface.TAG_GPS_DEST_LONGITUDE,
        ExifInterface.TAG_GPS_DEST_LONGITUDE_REF,
        ExifInterface.TAG_GPS_AREA_INFORMATION,
        ExifInterface.TAG_GPS_DIFFERENTIAL,
        ExifInterface.TAG_GPS_H_POSITIONING_ERROR,
        ExifInterface.TAG_MAKE,
        ExifInterface.TAG_MODEL,
        ExifInterface.TAG_BODY_SERIAL_NUMBER,
        ExifInterface.TAG_CAMERA_OWNER_NAME,
        ExifInterface.TAG_LENS_MAKE,
        ExifInterface.TAG_LENS_MODEL,
        ExifInterface.TAG_LENS_SERIAL_NUMBER,
        ExifInterface.TAG_LENS_SPECIFICATION,
        ExifInterface.TAG_SOFTWARE,
        ExifInterface.TAG_USER_COMMENT,
        ExifInterface.TAG_ARTIST,
        ExifInterface.TAG_COPYRIGHT,
        ExifInterface.TAG_IMAGE_DESCRIPTION,
        ExifInterface.TAG_MAKER_NOTE,
        ExifInterface.TAG_IMAGE_UNIQUE_ID,
    )

    /**
     * Extracts all JPEG APP2 `ICC_PROFILE\0` segment payloads (supports multi-chunk Display P3 ICC).
     */
    fun extractJpegIccProfileChunks(file: File): List<ByteArray> {
        if (!isJpegFile(file)) return emptyList()
        val chunks = mutableListOf<ByteArray>()
        RandomAccessFile(file, "r").use { raf ->
            val len = raf.length()
            if (len < 4L || raf.readUnsignedByte() != 0xFF || raf.readUnsignedByte() != 0xD8) {
                return emptyList()
            }
            var segments = 0
            while (segments < 512) {
                segments += 1
                var b = raf.read()
                if (b == -1) break
                while (b != 0xFF) {
                    b = raf.read()
                    if (b == -1) break
                }
                if (b == -1) break
                var marker = raf.read()
                while (marker == 0xFF) {
                    marker = raf.read()
                }
                if (marker == -1 || marker == 0xDA || marker == 0xD9) break
                if (marker == 0x00 || marker == 0x01 || marker in 0xD0..0xD7) continue

                val hi = raf.read()
                val lo = raf.read()
                if (hi == -1 || lo == -1) break
                val segLen = (hi shl 8) or lo
                if (segLen < 2) break
                val payloadLen = segLen - 2
                val payloadStart = raf.filePointer
                if (payloadStart + payloadLen > len) break

                if (marker == 0xE2 && payloadLen > ICC_PREFIX.size) {
                    val prefix = ByteArray(ICC_PREFIX.size)
                    raf.readFully(prefix)
                    if (prefix.contentEquals(ICC_PREFIX)) {
                        val fullPayload = ByteArray(payloadLen)
                        System.arraycopy(prefix, 0, fullPayload, 0, prefix.size)
                        raf.readFully(fullPayload, prefix.size, payloadLen - prefix.size)
                        chunks.add(fullPayload)
                    }
                }
                raf.seek(payloadStart + payloadLen)
            }
        }
        return chunks
    }

    fun hasJpegIccProfile(file: File): Boolean = extractJpegIccProfileChunks(file).isNotEmpty()

    /**
     * Copies or strips EXIF metadata from [sourceFile] onto [destFile], enforcing exact
     * orientation based on [pixelsAlreadyOriented] and preserving multi-chunk JPEG ICC profiles.
     */
    fun applyMetadata(
        sourceFile: File,
        destFile: File,
        stripPrivacyMetadata: Boolean,
        pixelsAlreadyOriented: Boolean,
        cachedJpegIccChunks: List<ByteArray> = emptyList(),
    ) {
        val sourceExif = runCatching { ExifInterface(sourceFile.absolutePath) }.getOrNull()
        val destIsJpeg = isJpegFile(destFile)

        val targetOrientation = if (pixelsAlreadyOriented) {
            ExifInterface.ORIENTATION_NORMAL.toString()
        } else {
            sourceExif?.getAttribute(ExifInterface.TAG_ORIENTATION)
                ?: ExifInterface.ORIENTATION_NORMAL.toString()
        }

        if (stripPrivacyMetadata) {
            if (destIsJpeg) {
                // Rebuild clean minimal APP1 & drop XMP / APP13 IPTC / COM segments (prevents privacy leaks on byte-sliced files).
                stripJpegPrivacySegments(destFile)
            }
            val destExif = ExifInterface(destFile.absolutePath)
            for (tag in PRIVACY_STRIPPED_TAGS) {
                destExif.setAttribute(tag, null)
            }
            destExif.setAttribute(ExifInterface.TAG_ORIENTATION, targetOrientation)
            sourceExif?.getAttribute(ExifInterface.TAG_COLOR_SPACE)?.let { colorSpace ->
                destExif.setAttribute(ExifInterface.TAG_COLOR_SPACE, colorSpace)
            }
            destExif.saveAttributes()
        } else {
            val destExif = ExifInterface(destFile.absolutePath)
            if (sourceExif != null) {
                for (tag in LIBRARY_PRESERVED_TAGS) {
                    val value = sourceExif.getAttribute(tag)
                    if (value != null) {
                        destExif.setAttribute(tag, value)
                    }
                }
            }
            destExif.setAttribute(ExifInterface.TAG_ORIENTATION, targetOrientation)
            destExif.saveAttributes()
        }

        if (destIsJpeg && cachedJpegIccChunks.isNotEmpty() && !hasJpegIccProfile(destFile)) {
            injectJpegIccProfileChunks(destFile, cachedJpegIccChunks)
        }
    }

    private fun stripJpegPrivacySegments(jpegFile: File) {
        val tempOut = File(jpegFile.parentFile, "${jpegFile.name}.strip_tmp")
        try {
            RandomAccessFile(jpegFile, "r").use { raf ->
                val totalLen = raf.length()
                if (totalLen < 4L || raf.readUnsignedByte() != 0xFF || raf.readUnsignedByte() != 0xD8) {
                    return
                }
                FileOutputStream(tempOut).use { out ->
                    out.write(0xFF)
                    out.write(0xD8)

                    var segments = 0
                    while (raf.filePointer < totalLen && segments < 512) {
                        segments += 1
                        val b = raf.read()
                        if (b == -1) break
                        if (b != 0xFF) {
                            out.write(b)
                            continue
                        }
                        var marker = raf.read()
                        var ffCount = 1
                        while (marker == 0xFF) {
                            ffCount += 1
                            marker = raf.read()
                        }
                        if (marker == -1) break

                        if (marker == 0xDA) { // SOS: copy remainder verbatim
                            repeat(ffCount) { out.write(0xFF) }
                            out.write(marker)
                            streamRest(raf, out, totalLen)
                            break
                        }
                        if (marker == 0x00 || marker == 0x01 || marker in 0xD0..0xD7 || marker == 0xD9) {
                            repeat(ffCount) { out.write(0xFF) }
                            out.write(marker)
                            if (marker == 0xD9) break
                            continue
                        }

                        val hi = raf.read()
                        val lo = raf.read()
                        if (hi == -1 || lo == -1) break
                        val segLen = (hi shl 8) or lo
                        if (segLen < 2) break
                        val payloadLen = segLen - 2
                        val payloadStart = raf.filePointer
                        if (payloadStart + payloadLen > totalLen) break

                        // Drop APP13 (IPTC/Photoshop) and FE (COM user comments) completely
                        if (marker == 0xED || marker == 0xFE) {
                            raf.seek(payloadStart + payloadLen)
                            continue
                        }

                        if (marker == 0xE1) {
                            val maxPrefixLen = maxOf(EXIF_PREFIX.size, maxOf(XMP_PREFIX.size, EXTENDED_XMP_PREFIX.size))
                            val headerBytes = ByteArray(minOf(payloadLen, maxPrefixLen))
                            if (headerBytes.isNotEmpty()) {
                                raf.readFully(headerBytes)
                            }
                            val isExif = headerBytes.size >= EXIF_PREFIX.size &&
                                headerBytes.copyOfRange(0, EXIF_PREFIX.size).contentEquals(EXIF_PREFIX)
                            val isXmp = headerBytes.size >= XMP_PREFIX.size &&
                                headerBytes.copyOfRange(0, XMP_PREFIX.size).contentEquals(XMP_PREFIX)
                            val isExtXmp = headerBytes.size >= EXTENDED_XMP_PREFIX.size &&
                                headerBytes.copyOfRange(0, EXTENDED_XMP_PREFIX.size).contentEquals(EXTENDED_XMP_PREFIX)
                            if (isExif || isXmp || isExtXmp) {
                                raf.seek(payloadStart + payloadLen)
                                continue
                            }
                            out.write(0xFF)
                            out.write(0xE1)
                            out.write(hi)
                            out.write(lo)
                            out.write(headerBytes)
                            streamExact(raf, out, payloadLen - headerBytes.size)
                            continue
                        }

                        out.write(0xFF)
                        out.write(marker)
                        out.write(hi)
                        out.write(lo)
                        streamExact(raf, out, payloadLen)
                    }
                }
            }
            replaceAtomically(tempOut, jpegFile)
        } finally {
            tempOut.delete()
        }
    }

    private fun injectJpegIccProfileChunks(jpegFile: File, chunks: List<ByteArray>) {
        if (chunks.isEmpty()) return
        val tempOut = File(jpegFile.parentFile, "${jpegFile.name}.icc_tmp")
        try {
            RandomAccessFile(jpegFile, "r").use { raf ->
                val totalLen = raf.length()
                if (totalLen < 4L || raf.readUnsignedByte() != 0xFF || raf.readUnsignedByte() != 0xD8) {
                    return
                }
                FileOutputStream(tempOut).use { out ->
                    out.write(0xFF)
                    out.write(0xD8)

                    var injected = false
                    var segments = 0
                    while (raf.filePointer < totalLen && segments < 512) {
                        segments += 1
                        val b = raf.read()
                        if (b == -1) break
                        if (b != 0xFF) {
                            if (!injected) {
                                writeIccSegments(out, chunks)
                                injected = true
                            }
                            out.write(b)
                            continue
                        }
                        var marker = raf.read()
                        var ffCount = 1
                        while (marker == 0xFF) {
                            ffCount += 1
                            marker = raf.read()
                        }
                        if (marker == -1) break

                        // Keep APP0/APP1 ahead of APP2 ICC, inject right before other segments or SOS.
                        if (!injected && marker != 0xE0 && marker != 0xE1) {
                            writeIccSegments(out, chunks)
                            injected = true
                        }

                        if (marker == 0xDA) {
                            repeat(ffCount) { out.write(0xFF) }
                            out.write(marker)
                            streamRest(raf, out, totalLen)
                            break
                        }
                        if (marker == 0x00 || marker == 0x01 || marker in 0xD0..0xD7 || marker == 0xD9) {
                            repeat(ffCount) { out.write(0xFF) }
                            out.write(marker)
                            if (marker == 0xD9) break
                            continue
                        }

                        val hi = raf.read()
                        val lo = raf.read()
                        if (hi == -1 || lo == -1) break
                        val segLen = (hi shl 8) or lo
                        if (segLen < 2) break
                        val payloadLen = segLen - 2
                        val payloadStart = raf.filePointer
                        if (payloadStart + payloadLen > totalLen) break

                        out.write(0xFF)
                        out.write(marker)
                        out.write(hi)
                        out.write(lo)
                        streamExact(raf, out, payloadLen)
                    }
                }
            }
            replaceAtomically(tempOut, jpegFile)
        } finally {
            tempOut.delete()
        }
    }

    private fun writeIccSegments(out: FileOutputStream, chunks: List<ByteArray>) {
        for (payload in chunks) {
            val segLen = payload.size + 2
            if (segLen > 65535) continue
            out.write(0xFF)
            out.write(0xE2)
            out.write((segLen ushr 8) and 0xFF)
            out.write(segLen and 0xFF)
            out.write(payload)
        }
    }

    private fun replaceAtomically(src: File, dst: File) {
        if (!src.exists() || src.length() <= 0L) return
        if (dst.exists() && !dst.delete()) {
            // Fallback copy if atomic replace cannot delete first
            FileInputStream(src).use { input ->
                FileOutputStream(dst).use { output ->
                    input.copyTo(output, 8192)
                }
            }
            return
        }
        if (!src.renameTo(dst)) {
            FileInputStream(src).use { input ->
                FileOutputStream(dst).use { output ->
                    input.copyTo(output, 8192)
                }
            }
        }
    }

    private fun streamExact(raf: RandomAccessFile, out: FileOutputStream, byteCount: Int) {
        var remaining = byteCount
        val buf = ByteArray(8192)
        while (remaining > 0) {
            val read = raf.read(buf, 0, minOf(remaining, buf.size))
            if (read <= 0) break
            out.write(buf, 0, read)
            remaining -= read
        }
    }

    private fun streamRest(raf: RandomAccessFile, out: FileOutputStream, totalLen: Long) {
        val buf = ByteArray(8192)
        while (raf.filePointer < totalLen) {
            val read = raf.read(buf)
            if (read <= 0) break
            out.write(buf, 0, read)
        }
    }

    fun isJpegFile(file: File): Boolean {
        if (!file.exists() || !file.isFile || file.length() < 4L) return false
        return try {
            FileInputStream(file).use { input ->
                input.read() == 0xFF && input.read() == 0xD8
            }
        } catch (_: Exception) {
            false
        }
    }
}
