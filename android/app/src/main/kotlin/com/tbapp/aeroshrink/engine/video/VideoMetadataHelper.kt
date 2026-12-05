package com.tbapp.aeroshrink.engine.video

import android.media.MediaMetadataRetriever
import androidx.annotation.OptIn
import androidx.media3.common.Metadata
import androidx.media3.common.util.UnstableApi
import androidx.media3.container.MdtaMetadataEntry
import androidx.media3.container.Mp4LocationData
import androidx.media3.container.Mp4TimestampData
import androidx.media3.transformer.InAppMp4Muxer
import java.time.Instant
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.io.File
import java.time.format.DateTimeFormatter
import java.util.Locale

data class ParsedIso6709Location(
    val latitude: Float,
    val longitude: Float,
)

/**
 * Parses ISO 6709 GPS coordinates and MP4/QuickTime creation dates, and implements
 * [InAppMp4Muxer.MetadataProvider] to either preserve 100% timeline/location metadata
 * (Library Mode) or strip 100% privacy/device/location tags (Privacy Mode).
 */
@OptIn(UnstableApi::class)
object VideoMetadataHelper {

    /** Seconds between 1904-01-01T00:00:00Z (MP4/QuickTime epoch) and 1970-01-01T00:00:00Z (Unix epoch). */
    const val MP4_1904_TO_UNIX_EPOCH_OFFSET_SECONDS: Long = 2_082_844_800L

    private val ISO_6709_REGEX = Regex(
        """^\s*([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)(?:[+-]\d+(?:\.\d+)?)?(?:CRS[A-Za-z0-9_.-]+)?/?\s*$""",
    )

    private val COMPACT_UTC_MILLIS_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss.SSSX", Locale.US)

    private val COMPACT_UTC_SECONDS_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmssX", Locale.US)

    private val COMPACT_LOCAL_SECONDS_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss", Locale.US)

    private val COMPACT_LOCAL_MILLIS_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss.SSS", Locale.US)

    private val ISO_COMPACT_OFFSET_REGEX = Regex("""([+-]\d{2})(\d{2})$""")

    private val SPACE_SEPARATED_DATE_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss", Locale.US)

    private val EXIF_STYLE_DATE_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy:MM:dd HH:mm:ss", Locale.US)

    private val PRIVACY_MDTA_TOKENS = listOf(
        "location",
        "make",
        "model",
        "manufacturer",
        "version",
        "software",
        "creationdate",
        "creation_time",
        "author",
        "artist",
        "gps",
        "serial",
        "lens",
    )

    /**
     * Parses ISO 6709 location strings such as `+10.7626+106.6602/` or `-33.8688+151.2093+15.0/`.
     */
    fun parseIso6709Location(rawLocation: String?): ParsedIso6709Location? {
        if (rawLocation.isNullOrBlank()) {
            return null
        }
        val match = ISO_6709_REGEX.matchEntire(rawLocation) ?: return null
        val latToken = match.groupValues[1]
        val lonToken = match.groupValues[2]

        val lat = parseCoordinateToken(latToken, isLongitude = false) ?: return null
        val lon = parseCoordinateToken(lonToken, isLongitude = true) ?: return null
        if (!lat.isFinite() || !lon.isFinite()) {
            return null
        }
        if (lat < -90.0 || lat > 90.0 || lon < -180.0 || lon > 180.0) {
            return null
        }
        return ParsedIso6709Location(
            latitude = lat.toFloat(),
            longitude = lon.toFloat(),
        )
    }

    private fun parseCoordinateToken(token: String, isLongitude: Boolean): Double? {
        if (token.length < 2) {
            return null
        }
        val sign = when (token[0]) {
            '-' -> -1.0
            '+' -> 1.0
            else -> return null
        }
        val unsigned = token.substring(1)
        val dotIndex = unsigned.indexOf('.')
        val integerPart = if (dotIndex >= 0) unsigned.substring(0, dotIndex) else unsigned
        if (integerPart.isEmpty()) {
            return null
        }

        val maxDegreeDigits = if (isLongitude) 3 else 2
        val absDegrees: Double = when (integerPart.length) {
            in 1..maxDegreeDigits -> unsigned.toDoubleOrNull() ?: return null
            maxDegreeDigits + 2 -> {
                val deg = unsigned.substring(0, maxDegreeDigits).toDoubleOrNull() ?: return null
                val min = unsigned.substring(maxDegreeDigits).toDoubleOrNull() ?: return null
                if (min < 0.0 || min >= 60.0) return null
                deg + (min / 60.0)
            }
            maxDegreeDigits + 4 -> {
                val deg = unsigned.substring(0, maxDegreeDigits).toDoubleOrNull() ?: return null
                val min = unsigned.substring(maxDegreeDigits, maxDegreeDigits + 2).toDoubleOrNull() ?: return null
                val sec = unsigned.substring(maxDegreeDigits + 2).toDoubleOrNull() ?: return null
                if (min < 0.0 || min >= 60.0 || sec < 0.0 || sec >= 60.0) return null
                deg + (min / 60.0) + (sec / 3600.0)
            }
            else -> return null
        }
        return sign * absDegrees
    }

    /**
     * Parses MP4/QuickTime creation date strings (e.g. `20260510T143022.000Z`,
     * `2026-05-10T14:30:22Z`, `2026-05-10T14:30:22+0700`) into MP4 1904-epoch seconds.
     * Returns `null` if unparseable or if equal to the unset 1904-01-01 zero epoch.
     */
    fun parseCreationDateToMp4Seconds(rawDate: String?): Long? {
        if (rawDate.isNullOrBlank()) {
            return null
        }
        val trimmed = rawDate.trim()
        val instant = parseToInstant(trimmed) ?: return null
        val mp4Seconds = instant.epochSecond + MP4_1904_TO_UNIX_EPOCH_OFFSET_SECONDS
        return if (mp4Seconds > 0L) mp4Seconds else null
    }

    private fun parseToInstant(trimmed: String): Instant? {
        // 1. Standard ISO-8601 Instant (e.g. 2026-05-10T14:30:22Z)
        runCatching { return Instant.parse(trimmed) }

        // 2. ISO-8601 with offset (normalize compact +0700 to +07:00 if needed)
        val normalizedIsoOffset = if (trimmed.contains('-') && ISO_COMPACT_OFFSET_REGEX.containsMatchIn(trimmed)) {
            ISO_COMPACT_OFFSET_REGEX.replace(trimmed, "$1:$2")
        } else {
            trimmed
        }
        runCatching { return OffsetDateTime.parse(normalizedIsoOffset).toInstant() }

        // 3. Android MediaMetadataRetriever compact UTC/offset forms (20260510T143022.000Z / 20260510T143022Z)
        runCatching { return OffsetDateTime.parse(trimmed, COMPACT_UTC_MILLIS_FORMATTER).toInstant() }
        runCatching { return OffsetDateTime.parse(trimmed, COMPACT_UTC_SECONDS_FORMATTER).toInstant() }

        // 4. Zone-less compact or space/EXIF-style forms (interpreted as UTC)
        runCatching {
            return LocalDateTime.parse(trimmed, COMPACT_LOCAL_MILLIS_FORMATTER).toInstant(ZoneOffset.UTC)
        }
        runCatching {
            return LocalDateTime.parse(trimmed, COMPACT_LOCAL_SECONDS_FORMATTER).toInstant(ZoneOffset.UTC)
        }
        runCatching {
            return LocalDateTime.parse(trimmed, SPACE_SEPARATED_DATE_FORMATTER).toInstant(ZoneOffset.UTC)
        }
        runCatching {
            return LocalDateTime.parse(trimmed, EXIF_STYLE_DATE_FORMATTER).toInstant(ZoneOffset.UTC)
        }

        return null
    }

    fun createMetadataProvider(
        probe: VideoSourceProbe,
        stripPrivacyMetadata: Boolean,
    ): InAppMp4Muxer.MetadataProvider {
        val parsedLocation = if (stripPrivacyMetadata) null else parseIso6709Location(probe.locationIso6709)
        val mp4TimestampSeconds = if (stripPrivacyMetadata) null else parseCreationDateToMp4Seconds(probe.creationDateString)

        return InAppMp4Muxer.MetadataProvider { metadataEntries ->
            applyMetadataPolicy(
                metadataEntries = metadataEntries,
                stripPrivacyMetadata = stripPrivacyMetadata,
                sourceLocation = parsedLocation,
                sourceMp4TimestampSeconds = mp4TimestampSeconds,
            )
        }
    }

    fun applyMetadataPolicy(
        metadataEntries: MutableSet<Metadata.Entry>,
        stripPrivacyMetadata: Boolean,
        sourceLocation: ParsedIso6709Location?,
        sourceMp4TimestampSeconds: Long?,
    ) {
        if (stripPrivacyMetadata) {
            metadataEntries.removeAll { entry ->
                when (entry) {
                    is Mp4LocationData -> true
                    is Mp4TimestampData -> true
                    is MdtaMetadataEntry -> isPrivacyMdtaKey(entry.key)
                    else -> false
                }
            }
            metadataEntries.add(Mp4TimestampData(0L, 0L))
            return
        }

        if (sourceLocation != null && metadataEntries.none { it is Mp4LocationData }) {
            metadataEntries.add(
                Mp4LocationData(sourceLocation.latitude, sourceLocation.longitude),
            )
        }

        if (sourceMp4TimestampSeconds != null && sourceMp4TimestampSeconds > 0L) {
            val existingTimestamp = metadataEntries.filterIsInstance<Mp4TimestampData>().firstOrNull()
            if (existingTimestamp == null) {
                metadataEntries.add(
                    Mp4TimestampData(sourceMp4TimestampSeconds, sourceMp4TimestampSeconds),
                )
            } else if (existingTimestamp.creationTimestampSeconds <= 0L) {
                metadataEntries.remove(existingTimestamp)
                metadataEntries.add(
                    Mp4TimestampData(sourceMp4TimestampSeconds, sourceMp4TimestampSeconds),
                )
            }
        }
    }

    fun isPrivacyMdtaKey(key: String): Boolean {
        val normalized = key.trim().lowercase(Locale.US)
        if (normalized.isEmpty()) {
            return false
        }
        return PRIVACY_MDTA_TOKENS.any { token -> normalized.contains(token) }
    }

    /** True when container metadata has no ISO 6709 location string (share privacy passthrough check). */
    fun isOutputPrivacyStripped(outputFile: File): Boolean {
        if (!outputFile.exists() || outputFile.length() <= 0L) {
            return false
        }
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(outputFile.absolutePath)
            val location = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_LOCATION)
            location.isNullOrBlank()
        } catch (_: Throwable) {
            false
        } finally {
            runCatching { retriever.release() }
        }
    }
}
