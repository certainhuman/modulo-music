package com.modulomusic.modulo;

import android.content.Intent;
import android.support.v4.media.session.MediaSessionCompat;
import android.util.Log;
import android.view.KeyEvent;
import com.ryanheise.audioservice.AudioService;
import java.lang.ref.WeakReference;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;

/**
 * Has the Play and Pause media keys play and pause, and nothing else.
 *
 * audio_service hands every play or pause key to Dart as a press of the one
 * media button, which plays when nothing does and pauses otherwise, as a
 * headset's single button should. So the Pause key, which Bluetooth
 * headsets and cars send, played paused music, and on a queue that had run
 * out started it again from its first song. This gives the plugin's media
 * session another of the plugin's own callbacks, one that takes those two
 * keys as play and pause. The play-pause key and a headset's button still
 * go to Dart as that one button.
 *
 * The plugin has no setting for this, so its service and media session are
 * found by their types, as in SleepWhilePaused, which survive the release
 * build's renaming. Written in Java, which alone can extend the callback,
 * an inner class, from outside its service.
 */
final class MediaKeys {
    private static final String TAG = "Modulo";

    private static Field instanceField;
    private static Field sessionField;
    private static boolean looked = false;
    private static boolean warned = false;

    /** The service whose session takes the keys this way. */
    private static WeakReference<AudioService> followed = new WeakReference<>(null);

    private MediaKeys() {}

    /**
     * Has the media session of audio_service's playback service, if it runs,
     * take the keys this way. Called on the main thread whenever the app
     * tells the system what plays, as the service may have started again
     * since.
     */
    static void follow() {
        try {
            lookOnce();
            if (instanceField == null || sessionField == null) {
                warn(null);
                return;
            }
            AudioService service = (AudioService) instanceField.get(null);
            if (service == null || followed.get() == service) return;
            MediaSessionCompat session = (MediaSessionCompat) sessionField.get(service);
            if (session == null) return;
            session.setCallback(keysFor(service));
            followed = new WeakReference<>(service);
        } catch (Exception error) {
            warn(error);
        }
    }

    private static MediaSessionCompat.Callback keysFor(AudioService service) {
        return service.new MediaSessionCallback() {
            @Override
            public boolean onMediaButtonEvent(Intent intent) {
                @SuppressWarnings("deprecation")
                KeyEvent key = intent.getParcelableExtra(Intent.EXTRA_KEY_EVENT);
                if (key != null) {
                    switch (key.getKeyCode()) {
                        case KeyEvent.KEYCODE_MEDIA_PLAY:
                            if (key.getAction() == KeyEvent.ACTION_DOWN) onPlay();
                            return true;
                        case KeyEvent.KEYCODE_MEDIA_PAUSE:
                            if (key.getAction() == KeyEvent.ACTION_DOWN) onPause();
                            return true;
                        default:
                            break;
                    }
                }
                return super.onMediaButtonEvent(intent);
            }
        };
    }

    private static void lookOnce() {
        if (looked) return;
        looked = true;
        for (Field field : AudioService.class.getDeclaredFields()) {
            boolean isStatic = Modifier.isStatic(field.getModifiers());
            if (isStatic && field.getType() == AudioService.class) {
                field.setAccessible(true);
                instanceField = field;
            } else if (!isStatic && field.getType() == MediaSessionCompat.class) {
                field.setAccessible(true);
                sessionField = field;
            }
        }
    }

    private static void warn(Exception error) {
        if (warned) return;
        warned = true;
        Log.w(TAG, "Can't find audio_service's media session: the Pause key may play", error);
    }
}
