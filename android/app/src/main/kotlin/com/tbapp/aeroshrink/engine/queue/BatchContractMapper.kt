package com.tbapp.aeroshrink.engine.queue

import com.tbapp.aeroshrink.bridge.BatchErrorCode
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.bridge.BatchOutputFormat
import com.tbapp.aeroshrink.bridge.BatchPreset
import com.tbapp.aeroshrink.bridge.BatchThermalState
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat

/**
 * Pure zero-overhead mapper bridging Phase 2 `Batch*` Pigeon enums to exact Phase 1
 * `MediaEngineApi` enums without altering the immutable Phase 1 contract.
 */
object BatchContractMapper {

    fun toMediaType(type: BatchMediaType): MediaType = when (type) {
        BatchMediaType.IMAGE -> MediaType.IMAGE
        BatchMediaType.VIDEO -> MediaType.VIDEO
        BatchMediaType.MOTION_PHOTO -> MediaType.MOTION_PHOTO
    }

    fun toBatchMediaType(type: MediaType): BatchMediaType = when (type) {
        MediaType.IMAGE -> BatchMediaType.IMAGE
        MediaType.VIDEO -> BatchMediaType.VIDEO
        MediaType.MOTION_PHOTO -> BatchMediaType.MOTION_PHOTO
    }

    fun toCompressionPreset(preset: BatchPreset): CompressionPreset = when (preset) {
        BatchPreset.MAX_CLARITY -> CompressionPreset.MAX_CLARITY
        BatchPreset.SMART_BALANCE -> CompressionPreset.SMART_BALANCE
        BatchPreset.ULTRA_SAVE -> CompressionPreset.ULTRA_SAVE
        BatchPreset.TARGET_SIZE -> CompressionPreset.TARGET_SIZE
        BatchPreset.EXTRACT_STILL_ONLY -> CompressionPreset.EXTRACT_STILL_ONLY
    }

    fun toBatchPreset(preset: CompressionPreset): BatchPreset = when (preset) {
        CompressionPreset.MAX_CLARITY -> BatchPreset.MAX_CLARITY
        CompressionPreset.SMART_BALANCE -> BatchPreset.SMART_BALANCE
        CompressionPreset.ULTRA_SAVE -> BatchPreset.ULTRA_SAVE
        CompressionPreset.TARGET_SIZE -> BatchPreset.TARGET_SIZE
        CompressionPreset.EXTRACT_STILL_ONLY -> BatchPreset.EXTRACT_STILL_ONLY
    }

    fun toOutputFormat(format: BatchOutputFormat): OutputFormat = when (format) {
        BatchOutputFormat.AUTO_OPTIMAL -> OutputFormat.AUTO_OPTIMAL
        BatchOutputFormat.HEVC -> OutputFormat.HEVC
        BatchOutputFormat.H264 -> OutputFormat.H264
        BatchOutputFormat.HEIC -> OutputFormat.HEIC
        BatchOutputFormat.WEBP -> OutputFormat.WEBP
        BatchOutputFormat.JPEG -> OutputFormat.JPEG
    }

    fun toBatchOutputFormat(format: OutputFormat): BatchOutputFormat = when (format) {
        OutputFormat.AUTO_OPTIMAL -> BatchOutputFormat.AUTO_OPTIMAL
        OutputFormat.HEVC -> BatchOutputFormat.HEVC
        OutputFormat.H264 -> BatchOutputFormat.H264
        OutputFormat.HEIC -> BatchOutputFormat.HEIC
        OutputFormat.WEBP -> BatchOutputFormat.WEBP
        OutputFormat.JPEG -> BatchOutputFormat.JPEG
    }

    fun toBatchThermalState(level: DeviceThermalLevel): BatchThermalState = when (level) {
        DeviceThermalLevel.NOMINAL -> BatchThermalState.NOMINAL
        DeviceThermalLevel.FAIR -> BatchThermalState.FAIR
        DeviceThermalLevel.SERIOUS -> BatchThermalState.SERIOUS
        DeviceThermalLevel.CRITICAL -> BatchThermalState.CRITICAL
    }

    fun toDeviceThermalLevel(state: BatchThermalState): DeviceThermalLevel = when (state) {
        BatchThermalState.NOMINAL -> DeviceThermalLevel.NOMINAL
        BatchThermalState.FAIR -> DeviceThermalLevel.FAIR
        BatchThermalState.SERIOUS -> DeviceThermalLevel.SERIOUS
        BatchThermalState.CRITICAL -> DeviceThermalLevel.CRITICAL
    }

    fun toBatchErrorCode(code: CompressionErrorCode): BatchErrorCode = when (code) {
        CompressionErrorCode.NONE -> BatchErrorCode.NONE
        CompressionErrorCode.INSUFFICIENT_STORAGE -> BatchErrorCode.INSUFFICIENT_STORAGE
        CompressionErrorCode.UNSUPPORTED_CODEC -> BatchErrorCode.UNSUPPORTED_CODEC
        CompressionErrorCode.CORRUPTED_INPUT -> BatchErrorCode.CORRUPTED_INPUT
        CompressionErrorCode.PERMISSION_DENIED -> BatchErrorCode.PERMISSION_DENIED
        CompressionErrorCode.CLOUD_ASSET_NOT_DOWNLOADED -> BatchErrorCode.CLOUD_ASSET_NOT_DOWNLOADED
        CompressionErrorCode.HARDWARE_ENCODER_BUSY -> BatchErrorCode.HARDWARE_ENCODER_BUSY
        CompressionErrorCode.OUTPUT_VALIDATION_FAILED -> BatchErrorCode.OUTPUT_VALIDATION_FAILED
        CompressionErrorCode.THERMAL_THROTTLED -> BatchErrorCode.THERMAL_THROTTLED
        CompressionErrorCode.UNKNOWN -> BatchErrorCode.UNKNOWN
    }
}
