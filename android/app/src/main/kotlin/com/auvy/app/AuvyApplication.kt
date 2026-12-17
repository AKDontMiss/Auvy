package com.auvy.app

import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.auvy.enginehook.EngineHost
import com.ryanheise.audioservice.AudioService
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The app's own code on every Flutter engine, not only the one MainActivity
 * shows.
 *
 * audio_service runs main() in an engine of its own whenever its service starts
 * without a screen: Android Auto connecting, a headset button, a widget, the
 * system's media check. MainActivity's channels, the native player among them,
 * arrive only when a screen opens, so main() waits for one (see main.dart). That
 * left Android Auto with a spinner whenever Auvy wasn't open on the phone: the
 * car's requests queue in audio_service until the app registers its handler.
 *
 * AuvyEngineHook (packages/auvy_engine_hook) reports each engine here, and each
 * gets the `auvy/engine` channel:
 * - `carConnected`: whether Android Auto is projecting now. Only then does the
 *   app start without a screen; every other background start still waits.
 * - `attachPlayer`: the native player on this engine. MainActivity adds one again
 *   when a screen opens; the player itself is shared and the newest channel wins.
 * - `installMediaKeys`: see [LiteralMediaKeys].
 * An engine already waiting when the car connects is told so (`carConnected` on
 * `auvy/engine_lifecycle`).
 */
class AuvyApplication : Application(), EngineHost {

    /** Engines alive in this process. Main thread only. */
    private val engines = mutableSetOf<BinaryMessenger>()
    private val engineWidgetChannels = mutableMapOf<BinaryMessenger, MethodChannel>()
    @Volatile private var pendingMediaResumeAtMs = 0L
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate() {
        super.onCreate()
        // Install LiteralMediaKeys on the very first cold MediaSession (before Dart
        // boots) and wake any waiting headless engine when SystemUI media resumption
        // taps Play after the app was removed from Recents.
        AudioService.onSessionCreated = Runnable { LiteralMediaKeys.install() }
        AudioService.onHeadlessPlayRequested = Runnable { requestMediaResume() }
        watchCarConnection()
    }

    private fun requestMediaResume() {
        pendingMediaResumeAtMs = SystemClock.elapsedRealtime()
        mainHandler.post {
            Log.i(TAG, "Media resumption Play requested; telling ${engines.size} engine(s)")
            for (messenger in engines.toList()) {
                MethodChannel(messenger, LIFECYCLE_CHANNEL).invokeMethod("mediaResume", null)
            }
        }
    }

    private fun consumePendingMediaResume(): Boolean {
        val at = pendingMediaResumeAtMs
        pendingMediaResumeAtMs = 0L
        if (at <= 0L) return false
        val age = SystemClock.elapsedRealtime() - at
        return age in 0L..MEDIA_RESUME_TTL_MS
    }

    private fun currentAudioRoute(): String? {
        return try {
            val am = getSystemService(Context.AUDIO_SERVICE) as? android.media.AudioManager ?: return null
            fun label(type: Int): String? = when (type) {
                android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                android.media.AudioDeviceInfo.TYPE_HEARING_AID -> "bluetooth"
                android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET,
                android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES -> "headphones"
                android.media.AudioDeviceInfo.TYPE_USB_DEVICE,
                android.media.AudioDeviceInfo.TYPE_USB_HEADSET,
                android.media.AudioDeviceInfo.TYPE_USB_ACCESSORY -> "usb"
                android.media.AudioDeviceInfo.TYPE_HDMI,
                android.media.AudioDeviceInfo.TYPE_HDMI_ARC -> "hdmi"
                android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "speaker"
                else -> when {
                    Build.VERSION.SDK_INT >= 31 && (
                        type == android.media.AudioDeviceInfo.TYPE_BLE_HEADSET ||
                        type == android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER
                    ) -> "bluetooth"
                    Build.VERSION.SDK_INT >= 31 &&
                        type == android.media.AudioDeviceInfo.TYPE_HDMI_EARC -> "hdmi"
                    else -> null
                }
            }
            val outputs = am.getDevices(android.media.AudioManager.GET_DEVICES_OUTPUTS)
            for (wanted in listOf("bluetooth", "usb", "headphones", "hdmi", "speaker")) {
                for (device in outputs) {
                    if (label(device.type) == wanted) return wanted
                }
            }
            null
        } catch (_: Exception) {
            null
        }
    }

    override fun onEngineAttached(binding: FlutterPlugin.FlutterPluginBinding) {
        val messenger = binding.binaryMessenger
        engines.add(messenger)
        var player: NativePlayerManager? = null
        MethodChannel(messenger, ENGINE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "carConnected" -> result.success(isCarConnected())
                "consumeMediaResume" -> result.success(consumePendingMediaResume())
                "clearResumeMetadata" -> {
                    AudioService.clearResumeMetadata(applicationContext)
                    result.success(null)
                }
                "attachPlayer" -> {
                    if (player == null) {
                        player = NativePlayerManager(this, MethodChannel(messenger, PLAYER_CHANNEL))
                        // Output route channel too so headless media resumption knows
                        // whether built-in speaker, Bluetooth, or Android Auto is active.
                        MethodChannel(messenger, "com.auvy.app/output").setMethodCallHandler { c, r ->
                            when (c.method) {
                                "route", "currentRoute" -> r.success(currentAudioRoute())
                                "carMode" -> r.success(isCarConnected())
                                else -> r.notImplemented()
                            }
                        }
                        // The widget channel too: only MainActivity set it up,
                        // so through a drive started by Android Auto (no
                        // screen) every widget push failed and the home-screen
                        // widget showed the song from before. MainActivity
                        // replaces it when it attaches.
                        val widget = MethodChannel(messenger, "com.auvy.app/widget")
                        widget.setMethodCallHandler { c, r ->
                            if (c.method == "update") {
                                (c.arguments as? Map<*, *>)?.let {
                                    WidgetBridge.handleUpdate(applicationContext, it)
                                }
                                r.success(null)
                            } else {
                                r.notImplemented()
                            }
                        }
                        engineWidgetChannels[messenger] = widget
                        if (WidgetBridge.channel == null) WidgetBridge.channel = widget
                    }
                    result.success(true)
                }
                "installMediaKeys" -> result.success(LiteralMediaKeys.install())
                "consumeRecentPlayFromUi" -> result.success(LiteralMediaKeys.consumeRecentPlayFromUi())
                else -> result.notImplemented()
            }
        }
    }

    override fun onEngineDetached(binding: FlutterPlugin.FlutterPluginBinding) {
        engines.remove(binding.binaryMessenger)
        val detachedWidget = engineWidgetChannels.remove(binding.binaryMessenger)
        if (detachedWidget != null && WidgetBridge.channel === detachedWidget) {
            WidgetBridge.channel = null
        }
        MethodChannel(binding.binaryMessenger, ENGINE_CHANNEL).setMethodCallHandler(null)
    }

    private fun isTrustedCarProvider(): Boolean = try {
        val info = packageManager.resolveContentProvider("androidx.car.app.connection", 0)
            ?: return false
        val pkg = info.packageName ?: return false
        val appInfo = info.applicationInfo
        val isSystem = appInfo != null &&
            (appInfo.flags and (android.content.pm.ApplicationInfo.FLAG_SYSTEM or
                android.content.pm.ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0
        if (isSystem) return true
        // Non-system Android Auto update from Play Store: verify it is signed by
        // the same Google certificate as Play Services (which must itself be system).
        val gms = packageManager.getApplicationInfo("com.google.android.gms", 0)
        val gmsIsSystem = (gms.flags and (android.content.pm.ApplicationInfo.FLAG_SYSTEM or
            android.content.pm.ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0
        @Suppress("DEPRECATION")
        gmsIsSystem && packageManager.checkSignatures(pkg, "com.google.android.gms") ==
            android.content.pm.PackageManager.SIGNATURE_MATCH
    } catch (_: Exception) {
        false
    }

    /**
     * Whether Android Auto is projecting, read the way androidx.car.app's
     * CarConnection reads it: from the car host's provider (2 = projection).
     * The manifest's <queries> makes the provider visible on Android 11+.
     */
    private fun isCarConnected(): Boolean = try {
        if (!isTrustedCarProvider()) false
        else contentResolver.query(CAR_CONNECTION_URI, arrayOf(CAR_CONNECTION_STATE), null, null, null)
            ?.use { c -> c.moveToFirst() && c.getInt(c.getColumnIndexOrThrow(CAR_CONNECTION_STATE)) == 2 }
            ?: false
    } catch (e: Exception) {
        // No car host installed, or it refused: not connected.
        false
    }

    /** Tells waiting engines when Android Auto connects. Once per process. */
    private fun watchCarConnection() {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (!isCarConnected()) return
                Log.i(TAG, "Android Auto connected; telling ${engines.size} engine(s)")
                for (messenger in engines.toList()) {
                    MethodChannel(messenger, LIFECYCLE_CHANNEL).invokeMethod("carConnected", null)
                }
            }
        }
        val filter = IntentFilter(ACTION_CAR_CONNECTION_UPDATED)
        try {
            // Sent by the car host, another app, so the receiver is exported.
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
            } else {
                registerReceiver(receiver, filter)
            }
        } catch (e: Exception) {
            Log.w(TAG, "car connection watch unavailable: $e")
        }
    }

    private companion object {
        const val TAG = "AuvyApplication"
        const val ENGINE_CHANNEL = "auvy/engine"
        const val LIFECYCLE_CHANNEL = "auvy/engine_lifecycle"
        const val PLAYER_CHANNEL = "com.auvy.app/native_player"
        val CAR_CONNECTION_URI: Uri = Uri.parse("content://androidx.car.app.connection")
        const val CAR_CONNECTION_STATE = "CarConnectionState"
        const val ACTION_CAR_CONNECTION_UPDATED = "androidx.car.app.connection.action.CAR_CONNECTION_UPDATED"
        const val MEDIA_RESUME_TTL_MS = 15000L
    }
}
