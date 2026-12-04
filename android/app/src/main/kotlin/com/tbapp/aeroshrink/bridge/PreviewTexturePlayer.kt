package com.tbapp.aeroshrink.bridge

import android.graphics.SurfaceTexture
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.view.TextureRegistry
import java.util.concurrent.ConcurrentHashMap

/**
 * Zero-dependency video preview playback via [MediaPlayer] + Flutter [TextureRegistry].
 * Does NOT pull media3-exoplayer or video_player.
 */
class PreviewTexturePlayer(
    private val textureRegistry: TextureRegistry,
) {
    private data class PlayerSlot(
        val entry: TextureRegistry.SurfaceTextureEntry,
        var player: MediaPlayer? = null,
        var surface: Surface? = null,
    )

    private val slots = ConcurrentHashMap<Long, PlayerSlot>()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun create(): Long {
        val entry = textureRegistry.createSurfaceTexture()
        slots[entry.id()] = PlayerSlot(entry = entry)
        return entry.id()
    }

    fun setSource(textureId: Long, absolutePath: String) {
        val slot = slots[textureId] ?: return
        releasePlayer(slot)
        val surfaceTexture: SurfaceTexture = slot.entry.surfaceTexture()
        val surface = Surface(surfaceTexture)
        val player = MediaPlayer()
        try {
            player.setSurface(surface)
            player.isLooping = true
            player.setDataSource(absolutePath)
            player.prepare()
            slot.surface = surface
            slot.player = player
        } catch (t: Throwable) {
            runCatching { player.release() }
            runCatching { surface.release() }
            throw t
        }
    }

    fun play(textureId: Long) {
        slots[textureId]?.player?.let { player ->
            mainHandler.post {
                runCatching {
                    if (!player.isPlaying) player.start()
                }
            }
        }
    }

    fun pause(textureId: Long) {
        slots[textureId]?.player?.let { player ->
            mainHandler.post {
                runCatching {
                    if (player.isPlaying) player.pause()
                }
            }
        }
    }

    fun dispose(textureId: Long) {
        val slot = slots.remove(textureId) ?: return
        releasePlayer(slot)
        runCatching { slot.entry.release() }
    }

    fun disposeAll() {
        val ids = slots.keys.toList()
        for (id in ids) {
            dispose(id)
        }
    }

    private fun releasePlayer(slot: PlayerSlot) {
        runCatching {
            slot.player?.stop()
        }
        runCatching {
            slot.player?.release()
        }
        slot.player = null
        runCatching {
            slot.surface?.release()
        }
        slot.surface = null
    }
}
