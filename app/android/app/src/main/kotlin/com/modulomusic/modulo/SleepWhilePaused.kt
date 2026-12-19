package com.modulomusic.modulo

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.support.v4.media.session.MediaControllerCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import android.util.Log
import com.ryanheise.audioservice.AudioService
import java.lang.reflect.Field
import java.lang.reflect.Modifier

/**
 * Lets the phone sleep while Modulo is paused.
 *
 * audio_service holds a partial wake lock, which keeps the processor
 * running with the screen off, from when music starts until its playback
 * service leaves the foreground. Modulo keeps that service in the
 * foreground while paused, so that the notification can start it again and
 * other devices can send it music (see AudioServiceSession), and so the
 * lock was held for as long as a song sat paused, hours on end: the phone
 * never slept, and Android said Modulo used too much battery.
 *
 * This follows the media session, and once it has said for [LET_GO_AFTER_MS]
 * that nothing plays it lets go of the lock; audio_service takes it again
 * when music starts. The wait passes over the moment between one song and
 * the next, and gives the app time to let go of the server (atRestProvider)
 * before the phone sleeps.
 *
 * The service stays in the foreground, so nothing else changes. The plugin
 * has no setting for this, so its service's own lock and instance are
 * found by their types, which survive the release build's renaming.
 */
object SleepWhilePaused {
    private const val TAG = "Modulo"
    private const val LET_GO_AFTER_MS = 5_000L

    private val main = Handler(Looper.getMainLooper())
    private var followed: MediaSessionCompat.Token? = null
    private var controller: MediaControllerCompat? = null
    private var warned = false

    private val callback = object : MediaControllerCompat.Callback() {
        override fun onPlaybackStateChanged(state: PlaybackStateCompat?) {
            letGoSoonUnlessPlaying()
        }
    }

    private val letGo = Runnable {
        val service = service() ?: return@Runnable
        if (service.isPlaying) return@Runnable
        val lock = wakeLockOf(service) ?: return@Runnable
        if (lock.isHeld) lock.release()
    }

    /**
     * Follows the media session of audio_service's playback service, if it
     * runs, and lets go of the lock soon if nothing plays. Called whenever
     * the app tells the system what plays, as the service may have started
     * again since.
     */
    fun follow(context: Context) {
        main.post {
            val service = service() ?: return@post
            val token = service.sessionToken
            if (token != null && token != followed) {
                controller?.unregisterCallback(callback)
                controller = MediaControllerCompat(context.applicationContext, token).also {
                    it.registerCallback(callback, main)
                }
                followed = token
            }
            letGoSoonUnlessPlaying()
        }
    }

    private fun letGoSoonUnlessPlaying() {
        main.removeCallbacks(letGo)
        val service = service() ?: return
        if (!service.isPlaying) main.postDelayed(letGo, LET_GO_AFTER_MS)
    }

    private val instanceField: Field? by lazy {
        AudioService::class.java.declaredFields
            .firstOrNull { Modifier.isStatic(it.modifiers) && it.type == AudioService::class.java }
            ?.apply { isAccessible = true }
    }

    private val wakeLockField: Field? by lazy {
        AudioService::class.java.declaredFields
            .firstOrNull { !Modifier.isStatic(it.modifiers) && it.type == PowerManager.WakeLock::class.java }
            ?.apply { isAccessible = true }
    }

    private fun service(): AudioService? = try {
        instanceField?.get(null) as AudioService?
    } catch (error: Exception) {
        warn(error)
        null
    }

    private fun wakeLockOf(service: AudioService): PowerManager.WakeLock? {
        val field = wakeLockField
        if (field == null) {
            warn(null)
            return null
        }
        return try {
            field.get(service) as PowerManager.WakeLock?
        } catch (error: Exception) {
            warn(error)
            null
        }
    }

    private fun warn(error: Exception?) {
        if (warned) return
        warned = true
        Log.w(TAG, "Can't find audio_service's wake lock: paused, the phone stays awake", error)
    }
}
