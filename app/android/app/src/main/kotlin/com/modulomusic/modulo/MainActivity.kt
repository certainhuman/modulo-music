package com.modulomusic.modulo

import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// AudioServiceActivity shares its Flutter engine with the playback service,
// so the Dart side, and with it the music, keeps running when this activity
// goes to the background or is closed.
class MainActivity : AudioServiceActivity() {
    private val presence by lazy { Presence.of(this) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Staying where the account's other devices can move music, while
        // out of sight: see ReadyService.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "modulo/background")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "reachable" -> {
                        presence.reachable = call.arguments == true
                        result.success(null)
                    }
                    "audio" -> {
                        presence.audio = call.arguments == true
                        // Its service comes into the foreground a moment
                        // after it is told to play.
                        if (presence.audio) {
                            for (delay in longArrayOf(1000, 4000)) {
                                Handler(Looper.getMainLooper())
                                    .postDelayed({ presence.update() }, delay)
                            }
                        }
                        result.success(null)
                    }
                    "canPlay" -> result.success(presence.canPlay)
                    else -> result.notImplemented()
                }
            }
        // What the phone says about itself, so it can sign in to the server
        // under the name its owner knows it by. The app picks the name.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "modulo/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "about" -> result.success(
                        mapOf(
                            "name" to givenName(),
                            "manufacturer" to Build.MANUFACTURER,
                            "model" to Build.MODEL,
                        ),
                    )
                    else -> result.notImplemented()
                }
            }
    }

    // Out of sight: while Android still allows it, a moment after leaving
    // the screen, the app starts what keeps it ready.
    override fun onStop() {
        super.onStop()
        presence.hidden = true
    }

    override fun onStart() {
        super.onStart()
        presence.hidden = false
    }

    // The phone's name in its settings, which its owner can change and which
    // starts out as what the model is sold as, such as "Galaxy S24 Ultra".
    // Android 7.1 and later.
    private fun givenName(): String? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
            Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
        } else {
            null
        }
}
