package com.modulomusic.modulo

import android.app.ActivityManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.PowerManager
import com.ryanheise.audioservice.AudioService

/**
 * Whether music that the account's other devices send here can start: the
 * app's window is in sight, or audio_service's playback service holds it
 * in the foreground, as it does while it has music, paused or playing.
 * Otherwise Android freezes the app soon after it leaves the screen, and
 * does not let it start its playback service, so the app tells the others
 * it is asleep until it is opened again. One for the app, as its Flutter
 * engine outlives the activity.
 */
class Presence private constructor(private val context: Context) {
    /** The app's window is out of sight. */
    @Volatile var hidden = false

    val canPlay: Boolean
        get() = !hidden || audioInForeground()

    /**
     * Whether the screen is on. While it is off and nothing plays, the app
     * lets go of the server, so that the phone can sleep: its pings would
     * wake it every half minute.
     */
    val screenOn: Boolean
        get() = context.getSystemService(PowerManager::class.java).isInteractive

    /** Told each time the screen goes on or off, while the app runs. */
    @Volatile var onScreen: ((Boolean) -> Unit)? = null

    init {
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                onScreen?.invoke(intent.action == Intent.ACTION_SCREEN_ON)
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(receiver, filter)
        }
    }

    /** Whether audio_service's service is in the foreground. */
    @Suppress("DEPRECATION")
    private fun audioInForeground(): Boolean {
        val manager = context.getSystemService(ActivityManager::class.java)
        // Only the app's own services, since Android 8, which is all this
        // needs.
        return manager.getRunningServices(Int.MAX_VALUE).any {
            it.service.className == AudioService::class.java.name && it.foreground
        }
    }

    companion object {
        @Volatile private var instance: Presence? = null

        fun of(context: Context): Presence =
            instance ?: synchronized(this) {
                instance ?: Presence(context.applicationContext).also { instance = it }
            }
    }
}
