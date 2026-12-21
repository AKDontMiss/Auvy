package com.auvy.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent
import android.view.WindowManager
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Dedicated, standalone lock-screen wake-up alarm Activity.
 *
 * Lives in its own non-exported, excluded-from-Recents task (`com.auvy.app.alarm`)
 * so the alarm operates independently of Auvy's main app ([MainActivity]), just
 * like Samsung Clock / Google Clock:
 *  • Pops up over a locked/sleeping screen when the alarm actually rings.
 *  • Never appears when the user opens Auvy manually.
 *  • Never hijacks or leaves Auvy's main app sitting in Recents after Stop/Snooze.
 *  • Runs a minimal Flutter engine (`auvyAlarmMain`) with NO plugin registrant,
 *    so it boots instantly and never collides with MainActivity's plugins.
 *  • Hardware shortcuts follow Samsung One UI & Apple Clock defaults:
 *    Volume Up/Down and Power/Side button snooze the ringing alarm.
 */
class AlarmActivity : FlutterActivity() {

    private var screenWakeLock: PowerManager.WakeLock? = null
    private var interactiveSinceMs: Long = 0L
    private var screenOffReceiver: BroadcastReceiver? = null
    private var stoppedListener: (() -> Unit)? = null
    private var closing = false

    override fun getDartEntrypointFunctionName(): String = "auvyAlarmMain"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // Deliberately do NOT call super.configureFlutterEngine(flutterEngine):
        // skipping GeneratedPluginRegistrant keeps this alarm window completely
        // isolated from MainActivity's AudioService / Firebase / Sqflite plugins.
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.auvy.app/alarm_ui")
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "snapshot" -> result.success(AlarmAudioService.uiSnapshot(applicationContext))
                "stop" -> {
                    AlarmAudioService.stop(applicationContext)
                    closeCleanly()
                    result.success(true)
                }
                "snooze" -> {
                    AlarmAudioService.snoozeAndStop(applicationContext)
                    closeCleanly()
                    result.success(true)
                }
                "dismiss" -> {
                    closeCleanly()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!verifyLiveAlarm(intent)) {
            closeCleanly()
            return
        }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        showOverLockscreen(true)
        registerPowerButtonSnooze()
        val listener = { runOnUiThread { closeCleanly() } }
        stoppedListener = listener
        AlarmAudioService.onStoppedListener = listener
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (!verifyLiveAlarm(intent)) {
            closeCleanly()
            return
        }
        showOverLockscreen(true)
    }

    override fun onResume() {
        super.onResume()
        markInteractiveIfAwake()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) markInteractiveIfAwake()
    }

    private fun verifyLiveAlarm(launchIntent: Intent?): Boolean {
        val fromAlarm = launchIntent?.getBooleanExtra(AlarmScheduler.EXTRA_ALARM, false) == true
        if (fromAlarm && AlarmAudioService.alarmIsLive()) return true
        if (AlarmAudioService.isRinging) return true
        Log.w(TAG, "AlarmActivity ignored launch with no live alarm")
        return false
    }

    private fun markInteractiveIfAwake() {
        if (interactiveSinceMs != 0L) return
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            if (pm.isInteractive) {
                interactiveSinceMs = SystemClock.elapsedRealtime()
            }
        } catch (_: Exception) {}
    }

    private fun showOverLockscreen(on: Boolean) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                setShowWhenLocked(on)
                setTurnScreenOn(on)
            } else {
                @Suppress("DEPRECATION")
                val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
                if (on) window.addFlags(flags) else window.clearFlags(flags)
            }
            if (on) {
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                try {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    if (!pm.isInteractive) {
                        @Suppress("DEPRECATION")
                        val wl = screenWakeLock ?: pm.newWakeLock(
                            PowerManager.SCREEN_BRIGHT_WAKE_LOCK or
                                PowerManager.ACQUIRE_CAUSES_WAKEUP or
                                PowerManager.ON_AFTER_RELEASE,
                            "Auvy:AlarmScreenWake",
                        ).apply { setReferenceCounted(false) }.also { screenWakeLock = it }
                        wl.acquire(4_000L)
                    } else if (interactiveSinceMs == 0L) {
                        interactiveSinceMs = SystemClock.elapsedRealtime()
                    }
                } catch (_: Exception) {}
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                try {
                    if (screenWakeLock?.isHeld == true) screenWakeLock?.release()
                } catch (_: Exception) {}
            }
        } catch (e: Exception) {
            Log.w(TAG, "lockscreen flags failed: ${e.message}")
        }
    }

    /**
     * Power / Side button shortcut (Samsung One UI Clock & Apple iOS Clock standard):
     * once the alarm screen has been awake on-screen, pressing Power/Side turns the
     * display off (`ACTION_SCREEN_OFF`) and snoozes the ringing alarm cleanly.
     */
    private fun registerPowerButtonSnooze() {
        if (screenOffReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent?) {
                if (intent?.action != Intent.ACTION_SCREEN_OFF) return
                if (!AlarmAudioService.isRinging || closing) return
                val awakeFor = if (interactiveSinceMs > 0L) {
                    SystemClock.elapsedRealtime() - interactiveSinceMs
                } else {
                    0L
                }
                if (awakeFor < POWER_BUTTON_ARM_DELAY_MS) return
                Log.i(TAG, "power button snoozed the alarm")
                AlarmAudioService.snoozeAndStop(applicationContext)
                closeCleanly()
            }
        }
        screenOffReceiver = receiver
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
    }

    /**
     * Volume Up / Volume Down shortcut (Samsung One UI Clock & Apple iOS Clock standard):
     * snoozes the ringing alarm safely instead of permanently dismissing it.
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (AlarmAudioService.isRinging &&
            (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
                event.keyCode == KeyEvent.KEYCODE_VOLUME_UP)
        ) {
            if (event.action == KeyEvent.ACTION_DOWN) {
                Log.i(TAG, "volume key snoozed the alarm")
                AlarmAudioService.snoozeAndStop(applicationContext)
                closeCleanly()
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun closeCleanly() {
        if (closing) return
        closing = true
        showOverLockscreen(false)
        try {
            finishAndRemoveTask()
        } catch (_: Exception) {
            try { finish() } catch (_: Exception) {}
        }
    }

    override fun onDestroy() {
        screenOffReceiver?.let {
            try { unregisterReceiver(it) } catch (_: Exception) {}
        }
        screenOffReceiver = null
        try {
            if (screenWakeLock?.isHeld == true) screenWakeLock?.release()
        } catch (_: Exception) {}
        screenWakeLock = null
        if (AlarmAudioService.onStoppedListener === stoppedListener) {
            AlarmAudioService.onStoppedListener = null
        }
        stoppedListener = null
        super.onDestroy()
    }

    companion object {
        private const val TAG = "AuvyAlarm"
        private const val POWER_BUTTON_ARM_DELAY_MS = 1_500L
    }
}
