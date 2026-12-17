package com.auvy.app;

import android.content.Intent;
import android.os.SystemClock;
import android.support.v4.media.session.MediaSessionCompat;
import android.util.Log;
import android.view.KeyEvent;

import androidx.media.MediaSessionManager;

import com.ryanheise.audioservice.AudioService;

import java.lang.ref.WeakReference;
import java.lang.reflect.Field;
import java.util.Locale;

/**
 * Makes a hardware PAUSE pause and a hardware PLAY play, and distinguishes
 * deliberate on-screen media UI taps (notification shade, lock screen,
 * launcher media widgets) from Bluetooth/hardware media keys.
 *
 * audio_service turns PLAY, PAUSE, PLAY_PAUSE and the headset hook all into one
 * "click", which toggles, so a PAUSE from a Bluetooth headset started Auvy
 * whenever it was paused. Some headphones send PAUSE every so often with nothing
 * playing anywhere, and each one played Auvy for a moment. Android's own session
 * behaviour, and other players', is that only PLAY_PAUSE and the hook toggle.
 *
 * This is audio_service's own session callback with that one key path changed:
 * PLAY and PAUSE are answered literally, and every other key and every other
 * command go to audio_service as before. audio_service keeps its session
 * private, so the callback is swapped in by reflection (proguard-rules.pro keeps
 * audio_service's names), after AudioService.init, when the service exists.
 * Written in Java because subclassing an inner class needs `service.super()`.
 */
final class LiteralMediaKeys extends AudioService.MediaSessionCallback {
    private static final String TAG = "LiteralMediaKeys";

    /** How long an on-screen UI play flag stays valid for Dart to consume (covers cold boot). */
    private static final long UI_PLAY_FRESH_MS = 15000L;

    /** The session the callback was last installed on, so it goes in once. */
    private static WeakReference<MediaSessionCompat> installedOn = new WeakReference<>(null);

    /** One-shot origin of the most recent onPlay(), read by Dart on play(). */
    private static boolean lastPlayWasDirectUi = false;
    private static long lastPlayAtMs = 0L;

    private final MediaSessionCompat session;
    private boolean inMediaButtonEvent = false;
    private int currentMediaButtonKeyCode = KeyEvent.KEYCODE_UNKNOWN;

    private LiteralMediaKeys(AudioService service, MediaSessionCompat session) {
        service.super();
        this.session = session;
    }

    /**
     * Whether a MediaSession onPlay() came from an on-screen UI media
     * controller (notification shade, lock screen, launcher widget) rather than
     * a Bluetooth headset or generic hardware media-key dispatch.
     */
    static boolean isDirectUiController(String callerPkg, boolean fromMediaButton, int keyCode) {
        // audio_service builds its own notification Play PendingIntent with
        // KEYCODE_BYPASS_PLAY — a hardware button never produces this keycode.
        if (fromMediaButton && keyCode == AudioService.KEYCODE_BYPASS_PLAY) {
            return true;
        }
        if (callerPkg == null) return false;
        String pkg = callerPkg.trim();
        if (pkg.isEmpty()) return false;
        String lower = pkg.toLowerCase(Locale.ROOT);
        // MediaButtonReceiver (inside our own package) forwards raw hardware /
        // Bluetooth ACTION_MEDIA_BUTTON broadcasts with callerPkg=com.auvy.app
        // and KEYCODE_MEDIA_PLAY; audio_service's own notification Play action
        // uses KEYCODE_BYPASS_PLAY (already returned true above).
        if (fromMediaButton && lower.equals("com.auvy.app")) {
            return false;
        }
        if (lower.equals("android")
                || lower.equals("android.media.session.mediacontroller")
                || lower.equals("com.android.server.telecom")
                || lower.contains("bluetooth")) {
            return false;
        }
        return true;
    }

    /**
     * One-shot check called by Dart inside _shouldIgnoreExternalPlay(): true
     * when the play currently being handled came from an on-screen UI control.
     */
    static synchronized boolean consumeRecentPlayFromUi() {
        long age = SystemClock.elapsedRealtime() - lastPlayAtMs;
        boolean result = lastPlayWasDirectUi && age >= 0L && age <= UI_PLAY_FRESH_MS;
        lastPlayWasDirectUi = false;
        return result;
    }

    @Override
    public void onPlay() {
        String pkg = null;
        try {
            MediaSessionManager.RemoteUserInfo info = session.getCurrentControllerInfo();
            if (info != null) {
                pkg = info.getPackageName();
            }
        } catch (RuntimeException ignored) {
            // No active controller info in this callback context.
        }
        boolean directUi = isDirectUiController(pkg, inMediaButtonEvent, currentMediaButtonKeyCode);
        synchronized (LiteralMediaKeys.class) {
            lastPlayWasDirectUi = directUi;
            lastPlayAtMs = SystemClock.elapsedRealtime();
        }
        Log.i(TAG, "onPlay: caller=" + (pkg == null ? "null" : pkg)
                + " directUi=" + directUi
                + (inMediaButtonEvent ? " key=" + currentMediaButtonKeyCode : " transport"));
        if (!AudioService.isDartHandlerReady()
                && (directUi || (inMediaButtonEvent && currentMediaButtonKeyCode == KeyEvent.KEYCODE_MEDIA_PLAY))) {
            boolean hasListener = AudioService.hasListener();
            Log.i(TAG, "onPlay: Dart handler not ready (hasListener=" + hasListener
                    + ") — waking headless engine for media resumption");
            AudioService.requestHeadlessPlay(!hasListener);
            if (!hasListener) return;
        }
        super.onPlay();
    }

    @Override
    @SuppressWarnings("deprecation") // getParcelableExtra(String, Class) needs API 33
    public boolean onMediaButtonEvent(Intent mediaButtonEvent) {
        if (mediaButtonEvent == null) return false;
        KeyEvent event;
        try {
            event = mediaButtonEvent.getParcelableExtra(Intent.EXTRA_KEY_EVENT);
        } catch (RuntimeException e) {
            Log.w(TAG, "ignored malformed media button intent");
            return false;
        }
        if (event == null) return false;
        int code = event.getKeyCode();
        inMediaButtonEvent = true;
        currentMediaButtonKeyCode = code;
        try {
            if (code == KeyEvent.KEYCODE_MEDIA_PAUSE || code == KeyEvent.KEYCODE_MEDIA_PLAY) {
                if (event.getAction() == KeyEvent.ACTION_DOWN && event.getRepeatCount() == 0) {
                    Log.i(TAG, (code == KeyEvent.KEYCODE_MEDIA_PAUSE ? "PAUSE" : "PLAY")
                            + " key: answered as itself, not as a toggle");
                    if (code == KeyEvent.KEYCODE_MEDIA_PAUSE) {
                        onPause();
                    } else {
                        onPlay();
                    }
                }
                return true;
            }
            return super.onMediaButtonEvent(mediaButtonEvent);
        } finally {
            inMediaButtonEvent = false;
            currentMediaButtonKeyCode = KeyEvent.KEYCODE_UNKNOWN;
        }
    }

    /**
     * Puts this callback on the running service's session. False when there is
     * no service yet, or audio_service's internals changed (then keys stay as
     * audio_service maps them).
     */
    static synchronized boolean install() {
        try {
            Field instanceField = AudioService.class.getDeclaredField("instance");
            instanceField.setAccessible(true);
            AudioService service = (AudioService) instanceField.get(null);
            if (service == null) return false;
            Field sessionField = AudioService.class.getDeclaredField("mediaSession");
            sessionField.setAccessible(true);
            MediaSessionCompat session = (MediaSessionCompat) sessionField.get(service);
            if (session == null) return false;
            if (installedOn.get() == session) return true;
            session.setCallback(new LiteralMediaKeys(service, session));
            installedOn = new WeakReference<>(session);
            // Re-install automatically if Android destroys and recreates AudioService
            // while the FlutterEngine stays alive.
            AudioService.onSessionCreated = LiteralMediaKeys::install;
            return true;
        } catch (ReflectiveOperationException | RuntimeException e) {
            Log.w(TAG, "media keys left to audio_service: " + e);
            return false;
        }
    }
}
