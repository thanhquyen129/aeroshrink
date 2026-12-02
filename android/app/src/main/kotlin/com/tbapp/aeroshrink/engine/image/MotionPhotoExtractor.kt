package com.tbapp.aeroshrink.engine.image

import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.charset.StandardCharsets

data class MotionPhotoInspection(
    val isMotionPhoto: Boolean,
    val primaryImageEndOffset: Long,
    val formatTag: String? = null,
)

/**
 * Streaming parser & extractor for Google Pixel / Samsung Motion Photos.
 * Reads header markers and scans entropy boundaries with bounded O(1) memory,
 * stripping MotionPhoto/MicroVideo XMP tags while preserving EXIF & ICC segments.
 */
object MotionPhotoExtractor {
    private const val STREAM_BUFFER_SIZE = 8192
    private const val SCAN_TAIL_BUFFER_SIZE = 65536
    private const val MAX_XMP_SEGMENT_BYTES = 512 * 1024
    private const val MAX_HEADER_SEGMENTS = 512

    private val XMP_PREFIX = "http://ns.adobe.com/xap/1.0/\u0000".toByteArray(StandardCharsets.US_ASCII)
    private val SAMSUNG_MARKER = "MotionPhoto_Data".toByteArray(StandardCharsets.US_ASCII)
    private val MP4_FTYP = "ftyp".toByteArray(StandardCharsets.US_ASCII)

    private val MOTION_ATTR_PATTERNS = listOf(
        Regex("""\s+(?:GCamera|Camera):MotionPhoto\s*=\s*"[^"]*""""),
        Regex("""\s+(?:GCamera|Camera):MotionPhotoVersion\s*=\s*"[^"]*""""),
        Regex("""\s+(?:GCamera|Camera):MotionPhotoPresentationTimestampUs\s*=\s*"[^"]*""""),
        Regex("""\s+(?:GCamera|Camera):MicroVideo\s*=\s*"[^"]*""""),
        Regex("""\s+(?:GCamera|Camera):MicroVideoVersion\s*=\s*"[^"]*""""),
        Regex("""\s+(?:GCamera|Camera):MicroVideoOffset\s*=\s*"[^"]*""""),
        Regex("""\s+(?:GCamera|Camera):MicroVideoPresentationTimestampUs\s*=\s*"[^"]*""""),
    )

    private val MOTION_ELEMENT_PATTERNS = listOf(
        Regex("""<(?:GCamera|Camera):MotionPhoto>.*?</(?:GCamera|Camera):MotionPhoto>""", RegexOption.DOT_MATCHES_ALL),
        Regex("""<(?:GCamera|Camera):MicroVideo>.*?</(?:GCamera|Camera):MicroVideo>""", RegexOption.DOT_MATCHES_ALL),
        Regex("""<(?:GCamera|Camera):MicroVideoOffset>.*?</(?:GCamera|Camera):MicroVideoOffset>""", RegexOption.DOT_MATCHES_ALL),
        Regex("""<(?:Container|rdf:Seq|GContainer):Directory\b[^>]*>.*?</(?:Container|rdf:Seq|GContainer):Directory>""", RegexOption.DOT_MATCHES_ALL),
        Regex("""<Container:Directory\b[^>]*>.*?</Container:Directory>""", RegexOption.DOT_MATCHES_ALL),
    )

    fun inspect(file: File): MotionPhotoInspection {
        if (!file.exists() || !file.isFile || file.length() < 4L) {
            return MotionPhotoInspection(isMotionPhoto = false, primaryImageEndOffset = file.length())
        }
        RandomAccessFile(file, "r").use { raf ->
            val fileLength = raf.length()
            if (raf.readUnsignedByte() != 0xFF || raf.readUnsignedByte() != 0xD8) {
                return MotionPhotoInspection(isMotionPhoto = false, primaryImageEndOffset = fileLength)
            }

            var xmpVideoLength: Long? = null
            var hasMotionXmpFlag = false
            var sosOffset: Long = -1L

            var segmentsVisited = 0
            while (segmentsVisited < MAX_HEADER_SEGMENTS) {
                segmentsVisited += 1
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
                if (marker == -1) break

                if (marker == 0xDA) { // SOS
                    sosOffset = raf.filePointer - 2L
                    break
                }
                if (marker == 0xD9) { // EOI
                    return MotionPhotoInspection(isMotionPhoto = false, primaryImageEndOffset = raf.filePointer)
                }
                if (marker == 0x00 || marker == 0x01 || marker in 0xD0..0xD7) {
                    continue
                }

                val lenHigh = raf.read()
                val lenLow = raf.read()
                if (lenHigh == -1 || lenLow == -1) break
                val segmentLength = (lenHigh shl 8) or lenLow
                if (segmentLength < 2) break

                val payloadLength = segmentLength - 2
                val payloadStart = raf.filePointer
                if (payloadStart + payloadLength > fileLength) break

                if (marker == 0xE1 && payloadLength in XMP_PREFIX.size..MAX_XMP_SEGMENT_BYTES) {
                    val prefix = ByteArray(XMP_PREFIX.size)
                    raf.readFully(prefix)
                    if (prefix.contentEquals(XMP_PREFIX)) {
                        val xmpBytes = ByteArray(payloadLength - XMP_PREFIX.size)
                        raf.readFully(xmpBytes)
                        val xmpText = String(xmpBytes, StandardCharsets.UTF_8)
                        val parsed = parseMotionPhotoXmp(xmpText)
                        if (parsed.hasMotionFlag) {
                            hasMotionXmpFlag = true
                        }
                        if (parsed.videoLengthBytes != null && parsed.videoLengthBytes > 0L) {
                            xmpVideoLength = parsed.videoLengthBytes
                        }
                    }
                }
                raf.seek(payloadStart + payloadLength)
            }

            if (hasMotionXmpFlag && xmpVideoLength != null && xmpVideoLength > 0L && xmpVideoLength < fileLength) {
                val candidateEnd = fileLength - xmpVideoLength
                val verifiedEnd = alignEoiBeforeTrailer(raf, candidateEnd, sosOffset)
                if (verifiedEnd != null && verifiedEnd > 2L && verifiedEnd < fileLength) {
                    return MotionPhotoInspection(
                        isMotionPhoto = true,
                        primaryImageEndOffset = verifiedEnd,
                        formatTag = "xmp_motion_photo",
                    )
                }
            }

            if (sosOffset > 0L) {
                val eoiEnd = findEoiFollowedByVideoPayload(raf, sosOffset, fileLength)
                if (eoiEnd != null && eoiEnd > sosOffset && eoiEnd < fileLength) {
                    return MotionPhotoInspection(
                        isMotionPhoto = true,
                        primaryImageEndOffset = eoiEnd,
                        formatTag = "trailer_motion_photo",
                    )
                }
            }

            return MotionPhotoInspection(isMotionPhoto = false, primaryImageEndOffset = fileLength)
        }
    }

    /**
     * Extracts only the primary still JPEG bytes `[0, primaryImageEndOffset)` into [destFile],
     * stripping MotionPhoto/MicroVideo XMP metadata while keeping EXIF & ICC untouched.
     */
    fun extractPrimaryStill(
        sourceFile: File,
        destFile: File,
        inspection: MotionPhotoInspection = inspect(sourceFile),
    ): Boolean {
        if (!inspection.isMotionPhoto) {
            return false
        }
        val endOffset = inspection.primaryImageEndOffset
        if (endOffset <= 4L || endOffset > sourceFile.length()) {
            return false
        }

        RandomAccessFile(sourceFile, "r").use { raf ->
            FileOutputStream(destFile).use { out ->
                if (raf.readUnsignedByte() != 0xFF || raf.readUnsignedByte() != 0xD8) {
                    return false
                }
                out.write(0xFF)
                out.write(0xD8)

                var copied = 2L
                var segmentsVisited = 0
                while (copied < endOffset && segmentsVisited < MAX_HEADER_SEGMENTS) {
                    segmentsVisited += 1
                    val b = raf.read()
                    if (b == -1) break
                    if (b != 0xFF) {
                        out.write(b)
                        copied += 1L
                        continue
                    }

                    var marker = raf.read()
                    var ffCount = 1
                    while (marker == 0xFF) {
                        ffCount += 1
                        marker = raf.read()
                    }
                    if (marker == -1) break

                    if (marker == 0xDA) { // SOS: copy marker and stream rest up to endOffset
                        repeat(ffCount) { out.write(0xFF) }
                        out.write(marker)
                        val remainingStart = raf.filePointer
                        streamRange(raf, out, remainingStart, endOffset)
                        return true
                    }

                    if (marker == 0x00 || marker == 0x01 || marker in 0xD0..0xD7 || marker == 0xD9) {
                        repeat(ffCount) { out.write(0xFF) }
                        out.write(marker)
                        copied = raf.filePointer
                        if (marker == 0xD9) return true
                        continue
                    }

                    val lenHigh = raf.read()
                    val lenLow = raf.read()
                    if (lenHigh == -1 || lenLow == -1) break
                    val segmentLength = (lenHigh shl 8) or lenLow
                    if (segmentLength < 2) break
                    val payloadLength = segmentLength - 2
                    val payloadStart = raf.filePointer
                    if (payloadStart + payloadLength > endOffset) break

                    if (marker == 0xE1 && payloadLength in XMP_PREFIX.size..MAX_XMP_SEGMENT_BYTES) {
                        val prefix = ByteArray(XMP_PREFIX.size)
                        raf.readFully(prefix)
                        if (prefix.contentEquals(XMP_PREFIX)) {
                            val xmpRaw = ByteArray(payloadLength - XMP_PREFIX.size)
                            raf.readFully(xmpRaw)
                            val cleanedXmp = stripMotionPhotoXmp(String(xmpRaw, StandardCharsets.UTF_8))
                            val cleanedBytes = cleanedXmp.toByteArray(StandardCharsets.UTF_8)
                            val newSegmentLen = 2 + XMP_PREFIX.size + cleanedBytes.size
                            if (newSegmentLen <= 65535) {
                                out.write(0xFF)
                                out.write(0xE1)
                                out.write((newSegmentLen ushr 8) and 0xFF)
                                out.write(newSegmentLen and 0xFF)
                                out.write(XMP_PREFIX)
                                out.write(cleanedBytes)
                            }
                            copied = raf.filePointer
                            continue
                        } else {
                            // Non-XMP APP1 (e.g. Exif\0\0): write untouched!
                            out.write(0xFF)
                            out.write(0xE1)
                            out.write(lenHigh)
                            out.write(lenLow)
                            out.write(prefix)
                            streamRange(raf, out, raf.filePointer, payloadStart + payloadLength)
                            copied = raf.filePointer
                            continue
                        }
                    }

                    // Any other JPEG segment: copy verbatim
                    out.write(0xFF)
                    out.write(marker)
                    out.write(lenHigh)
                    out.write(lenLow)
                    streamRange(raf, out, payloadStart, payloadStart + payloadLength)
                    copied = raf.filePointer
                }
            }
        }
        return destFile.exists() && destFile.length() > 4L
    }

    internal fun stripMotionPhotoXmp(xmpText: String): String {
        var cleaned = xmpText
        for (pattern in MOTION_ATTR_PATTERNS) {
            cleaned = pattern.replace(cleaned, "")
        }
        for (pattern in MOTION_ELEMENT_PATTERNS) {
            cleaned = pattern.replace(cleaned, "")
        }
        return cleaned
    }

    private data class ParsedXmp(val hasMotionFlag: Boolean, val videoLengthBytes: Long?)

    private fun parseMotionPhotoXmp(xmpText: String): ParsedXmp {
        val motionPhotoVal = extractXmpValue(xmpText, "MotionPhoto")
        val microVideoVal = extractXmpValue(xmpText, "MicroVideo")
        val hasMotionFlag = motionPhotoVal == "1" ||
            motionPhotoVal.equals("true", ignoreCase = true) ||
            microVideoVal == "1" ||
            microVideoVal.equals("true", ignoreCase = true)

        val microVideoOffset = extractXmpValue(xmpText, "MicroVideoOffset")?.toLongOrNull()
        val containerVideoLen = extractContainerVideoLength(xmpText)
        val videoLen = containerVideoLen ?: microVideoOffset
        return ParsedXmp(hasMotionFlag = hasMotionFlag, videoLengthBytes = videoLen)
    }

    private fun extractXmpValue(xmp: String, localKey: String): String? {
        val attrRegex = Regex("""(?:GCamera|Camera):$localKey\s*=\s*"([^"]+)"""")
        attrRegex.find(xmp)?.groupValues?.getOrNull(1)?.let { return it.trim() }
        val elemRegex = Regex("""<(?:GCamera|Camera):$localKey>([^<]+)</(?:GCamera|Camera):$localKey>""")
        return elemRegex.find(xmp)?.groupValues?.getOrNull(1)?.trim()
    }

    private fun extractContainerVideoLength(xmp: String): Long? {
        val itemRegex = Regex("""<Container:Item\b([^>]*)/?>|<Container:Item\b[^>]*>(.*?)</Container:Item>""", RegexOption.DOT_MATCHES_ALL)
        for (match in itemRegex.findAll(xmp)) {
            val block = match.value
            val isVideo = block.contains("video/", ignoreCase = true)
            if (!isVideo) continue
            val lenAttr = Regex("""Item:Length\s*=\s*"(\d+)"""").find(block)?.groupValues?.getOrNull(1)
            if (lenAttr != null) {
                return lenAttr.toLongOrNull()
            }
            val lenElem = Regex("""<Item:Length>(\d+)</Item:Length>""").find(block)?.groupValues?.getOrNull(1)
            if (lenElem != null) {
                return lenElem.toLongOrNull()
            }
        }
        return null
    }

    private fun alignEoiBeforeTrailer(
        raf: RandomAccessFile,
        candidateEnd: Long,
        sosOffset: Long,
    ): Long? {
        val minPos = if (sosOffset > 0L) sosOffset + 2L else 2L
        if (candidateEnd <= minPos) return null

        // Direct JPEG EOI check right before MP4 trailer
        if (hasJpegEoiAt(raf, candidateEnd - 2L)) {
            return candidateEnd
        }
        // Samsung MotionPhoto_Data often sits between EOI and MP4 offset; probe slightly backward.
        val probeStart = maxOf(minPos, candidateEnd - 128L)
        val probeLen = (candidateEnd - probeStart).toInt()
        if (probeLen > 2) {
            val buf = ByteArray(probeLen)
            raf.seek(probeStart)
            raf.readFully(buf)
            for (i in buf.size - 2 downTo 0) {
                if (buf[i] == 0xFF.toByte() && buf[i + 1] == 0xD9.toByte()) {
                    return probeStart + i + 2L
                }
            }
        }
        return null
    }

    private fun findEoiFollowedByVideoPayload(
        raf: RandomAccessFile,
        sosOffset: Long,
        fileLength: Long,
    ): Long? {
        val buffer = ByteArray(SCAN_TAIL_BUFFER_SIZE)
        var pos = sosOffset + 2L
        val overlap = 32
        while (pos < fileLength) {
            raf.seek(pos)
            val toRead = minOf(buffer.size.toLong(), fileLength - pos).toInt()
            if (toRead <= 2) break
            raf.readFully(buffer, 0, toRead)

            for (i in 0 until toRead - 1) {
                if (buffer[i] == 0xFF.toByte() && buffer[i + 1] == 0xD9.toByte()) {
                    val afterEoi = pos + i + 2L
                    if (afterEoi + 8L <= fileLength && matchesVideoTrailerAt(raf, afterEoi)) {
                        return afterEoi
                    }
                }
            }
            if (pos + toRead >= fileLength) break
            pos += (toRead - overlap).coerceAtLeast(1)
        }
        return null
    }

    private fun matchesVideoTrailerAt(raf: RandomAccessFile, offset: Long): Boolean {
        val savedPos = raf.filePointer
        return try {
            raf.seek(offset)
            val probe = ByteArray(32)
            val read = raf.read(probe)
            if (read < 8) return false
            if (read >= SAMSUNG_MARKER.size && startsWith(probe, 0, SAMSUNG_MARKER)) {
                return true
            }
            // Standard ISO-BMFF MP4 box: [4-byte big-endian size]["ftyp"]
            startsWith(probe, 4, MP4_FTYP)
        } finally {
            raf.seek(savedPos)
        }
    }

    private fun hasJpegEoiAt(raf: RandomAccessFile, offset: Long): Boolean {
        if (offset < 0L || offset + 2L > raf.length()) return false
        raf.seek(offset)
        return raf.readUnsignedByte() == 0xFF && raf.readUnsignedByte() == 0xD9
    }

    private fun startsWith(haystack: ByteArray, offset: Int, needle: ByteArray): Boolean {
        if (offset + needle.size > haystack.size) return false
        for (i in needle.indices) {
            if (haystack[offset + i] != needle[i]) return false
        }
        return true
    }

    private fun streamRange(
        raf: RandomAccessFile,
        out: FileOutputStream,
        startOffset: Long,
        endOffset: Long,
    ) {
        raf.seek(startOffset)
        var remaining = endOffset - startOffset
        val buffer = ByteArray(STREAM_BUFFER_SIZE)
        while (remaining > 0L) {
            val chunk = minOf(remaining, buffer.size.toLong()).toInt()
            val read = raf.read(buffer, 0, chunk)
            if (read <= 0) break
            out.write(buffer, 0, read)
            remaining -= read.toLong()
        }
    }
}
