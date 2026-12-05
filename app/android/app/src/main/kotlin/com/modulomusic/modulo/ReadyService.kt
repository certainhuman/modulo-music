package com.modulomusic.modulo

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import com.ryanheise.audioservice.AudioService

/**
 * Keeps Modulo running while it is in the background with no music of its
 * own, so that the account's other devices can still move music here.
 * Without it, Android freezes the app a minute or so after it leaves the
 * screen, and refuses to let an app out of sight start its playback
 * service. Like every foreground service it shows a notification, a quiet
 * one.
 *
 * audio_service's playback service does the same once music has played
 * here, so this one runs only while that one does not: see [Presence].
 */
class ReadyService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val notification = notification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (error: RuntimeException) {
            // Android said no after all; out of sight, the app is frozen
            // as it would have been.
            Log.w(TAG, "Could not stay ready in the background", error)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    // Swiped away from the recent apps: whoever did that wants it gone.
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
    }

    override fun onDestroy() {
        Presence.of(this).stopped()
        super.onDestroy()
    }

    private fun notification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "Ready to play",
                    // Out of the way: no sound, no icon in the status bar.
                    NotificationManager.IMPORTANCE_MIN,
                ).apply {
                    description =
                        "While Modulo is in the background, so your other devices can play here"
                    setShowBadge(false)
                },
            )
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_MIN)
        }
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java)
                .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return builder
            .setSmallIcon(R.drawable.ic_stat_modulo)
            .setContentTitle("Ready for your other devices")
            .setContentIntent(open)
            .setOngoing(true)
            .setShowWhen(false)
            .build()
    }

    companion object {
        private const val TAG = "modulo.background"
        private const val CHANNEL_ID = "com.modulomusic.modulo.ready"

        // audio_service's notification is 1124.
        private const val NOTIFICATION_ID = 1125
    }
}

/**
 * Whether [ReadyService] runs, from what the app says (that it wants to be
 * reachable from the account's other devices, and whether its playback
 * service has music) and whether its window is out of sight. One for the
 * app, as its Flutter engine outlives the activity.
 */
class Presence private constructor(private val context: Context) {
    /** The app is signed in and keeps in touch with its other devices. */
    var reachable = false
        set(value) {
            field = value
            update()
        }

    /**
     * audio_service's service has been told music is loaded, which keeps it
     * in the foreground, paused or playing, until it is told there is none.
     */
    var audio = false
        set(value) {
            field = value
            update()
        }

    /** The app's window is out of sight. */
    var hidden = false
        set(value) {
            field = value
            update()
        }

    /** Whether [ReadyService] was started and has not been stopped since. */
    var ready = false
        private set

    /**
     * Whether music sent here now can start: the app is in sight, or a
     * foreground service of its own keeps it going.
     */
    val canPlay: Boolean
        get() = !hidden || ready || audioInForeground()

    fun update() {
        // The playback service holds the app in the foreground itself; only
        // once it truly does is this one let go.
        val wanted = reachable && hidden && !(audio && audioInForeground())
        if (wanted && !ready) {
            start()
        } else if (!wanted && ready) {
            stop()
        }
    }

    private fun start() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(Intent(context, ReadyService::class.java))
            } else {
                context.startService(Intent(context, ReadyService::class.java))
            }
            ready = true
        } catch (error: RuntimeException) {
            // ForegroundServiceStartNotAllowedException, from Android 12:
            // too long out of sight to start one.
            Log.w("modulo.background", "Could not stay ready in the background", error)
        }
    }

    private fun stop() {
        context.stopService(Intent(context, ReadyService::class.java))
        ready = false
    }

    /** [ReadyService] has ended, whatever ended it. */
    fun stopped() {
        ready = false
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
