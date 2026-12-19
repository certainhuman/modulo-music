package com.modulomusic.modulo

import android.os.Build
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
        // Whether music the account's other devices send here can start, out
        // of sight too, and whether the screen is on: see Presence. And
        // what plays having changed, for SleepWhilePaused and MediaKeys.
        val background = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "modulo/background")
        background.setMethodCallHandler { call, result ->
            when (call.method) {
                "canPlay" -> result.success(presence.canPlay)
                "screenOn" -> result.success(presence.screenOn)
                "playbackChanged" -> {
                    SleepWhilePaused.follow(applicationContext)
                    MediaKeys.follow()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // The engine outlives this activity, and the channel with it.
        presence.onScreen = { on -> background.invokeMethod("screen", on) }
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
