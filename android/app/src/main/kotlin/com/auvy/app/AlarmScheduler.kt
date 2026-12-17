package com.auvy.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import java.util.Calendar

/**
 * Wake-up alarm that starts music instead of a ringtone.
 *
 * Native because a Dart `Timer` dies with the process; only `AlarmManager`
 * survives Doze and the app being killed. Dart just says "wake me at 07:30
 * on these days".
 *
 * Flow: [AlarmScheduler.schedule] → exact alarm → [AlarmReceiver] → starts
 * [AlarmAudioService] (which plays immediately) and tries to show
 * MainActivity with EXTRA_ALARM → Dart reads it via the `alarm` channel's
 * `consumePendingAlarm` and takes over playback.
 */
object AlarmScheduler {
    private const val TAG = "AuvyAlarm"
    const val EXTRA_ALARM = "auvy_alarm_fired"

    /** One request code per weekday so each day can be scheduled independently. */
    private fun requestCode(weekday: Int) = 8800 + weekday

    private fun pendingIntent(context: Context, weekday: Int, mutable: Boolean): PendingIntent {
        val intent = Intent(context, AlarmReceiver::class.java).apply {
            action = "com.auvy.app.ALARM"
            putExtra("weekday", weekday)
        }
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        flags = flags or if (mutable) PendingIntent.FLAG_MUTABLE else PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getBroadcast(context, requestCode(weekday), intent, flags)
    }

    /**
     * Activity PendingIntent shown when the user taps the OS alarm-clock chip
     * in the status bar or Quick Settings. Passing the firing [AlarmReceiver]
     * broadcast PendingIntent as [AlarmManager.AlarmClockInfo.showIntent] would
     * immediately trigger the alarm when tapped!
     */
    internal fun showPendingIntent(context: Context): PendingIntent {
        val launch = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        return PendingIntent.getActivity(
            context,
            8899,
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /**
     * (Re)schedule the alarm. [days] holds `Calendar.MONDAY`…`Calendar.SUNDAY`
     * values; an EMPTY set means "once, at the next occurrence".
     *
     * Always cancels everything first, so this is idempotent — calling it twice
     * can't leave a stale alarm from a previous time behind.
     */
    fun schedule(
        context: Context,
        hour: Int,
        minute: Int,
        days: Set<Int>,
        minLeadMs: Long = 0L,
    ) {
        // Not the snooze. See [cancel]. Rescheduling happens on every settings
        // save, and a snooze in flight is not part of the schedule.
        cancel(context, includeSnooze = false)
        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

        // Android 12+ refuses exact alarms without the user's permission. Fall
        // back to an inexact alarm rather than throwing — a wake-up that may be a
        // few minutes late beats no alarm and a crash.
        val canExact = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            am.canScheduleExactAlarms()
        } else true

        val showPi = showPendingIntent(context)
        val targets = if (days.isEmpty()) setOf(-1) else days
        for (day in targets) {
            val trigger = nextTrigger(hour, minute, day, minLeadMs = minLeadMs)
            val pi = pendingIntent(context, if (day == -1) 0 else day, mutable = false)
            try {
                if (canExact) {
                    // setAlarmClock: the strongest guarantee Android offers — exempt
                    // from Doze batching AND surfaced in the status bar so the user
                    // can see an alarm is armed.
                    am.setAlarmClock(AlarmManager.AlarmClockInfo(trigger, showPi), pi)
                } else {
                    am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, trigger, pi)
                }
                Log.i(TAG, "armed day=$day at ${hour}:${minute} exact=$canExact")
            } catch (e: SecurityException) {
                Log.w(TAG, "exact alarm refused: ${e.message}")
                try {
                    am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, trigger, pi)
                } catch (_: Exception) {}
            }
        }
    }

    /**
     * Cancel the scheduled alarm.
     *
     * Request-code slot 8 is the snooze (the weekday loop only covers 1–7), so
     * it is cancelled too unless [includeSnooze] is false. [schedule] passes
     * false when it re-arms, so changing an alarm setting doesn't silently cancel
     * a snooze the user is waiting on.
     */
    fun cancel(context: Context, includeSnooze: Boolean = true) {
        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        // 0 covers the one-shot slot, 1..7 the weekdays.
        for (day in 0..7) {
            try {
                am.cancel(pendingIntent(context, day, mutable = false))
            } catch (_: Exception) {}
        }
        if (includeSnooze) {
            try { AlarmAudioService.cancelSnooze(context) } catch (_: Exception) {}
        }
        Log.i(TAG, "alarms cancelled (snooze included: $includeSnooze)")
    }

    /** True when the OS will honour an EXACT alarm (Android 12+ gates this). */
    fun canScheduleExact(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        return am.canScheduleExactAlarms()
    }

    /**
     * Next epoch-ms for [hour]:[minute]. [weekday] is a `Calendar` day, or -1 for
     * "the next time this clock time comes round".
     *
     * [minLeadMs] is added to "now" when deciding whether today's occurrence has
     * already passed — used by [AlarmReceiver.reArmRepeats] so an exact alarm
     * delivered a few milliseconds early never re-arms itself for today and
     * double-fires.
     */
    /** When a one-off alarm for [hour]:[minute] next rings (epoch ms). */
    fun nextOneOffTrigger(hour: Int, minute: Int): Long = nextTrigger(hour, minute, -1)

    private fun nextTrigger(
        hour: Int,
        minute: Int,
        weekday: Int,
        minLeadMs: Long = 0L,
    ): Long {
        val thresholdMs = System.currentTimeMillis() + minLeadMs
        val c = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        if (weekday in Calendar.SUNDAY..Calendar.SATURDAY) {
            // Walk forward to the requested weekday; if that lands in the past
            // (today, already gone), take next week's.
            val delta = (weekday - c.get(Calendar.DAY_OF_WEEK) + 7) % 7
            c.add(Calendar.DAY_OF_YEAR, delta)
            if (c.timeInMillis <= thresholdMs) c.add(Calendar.DAY_OF_YEAR, 7)
        } else if (c.timeInMillis <= thresholdMs) {
            c.add(Calendar.DAY_OF_YEAR, 1)
        }
        return c.timeInMillis
    }
}

/**
 * Fires at the alarm time and brings Auvy to the foreground with
 * [AlarmScheduler.EXTRA_ALARM] set. Dart takes it from there.
 *
 * Also re-arms after a reboot (BOOT_COMPLETED) — Android drops every alarm on
 * restart, so without this an alarm silently stops working the first time the
 * phone reboots, which is exactly when a user would rely on it.
 */
class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: ""

        // "Cancel snooze", tapped on the snoozed-alarm notification. Handled here
        // rather than in AlarmAudioService because that service is not running at
        // this point, and Android 12+ refuses a background service start — a
        // broadcast receiver has no such restriction.
        if (action == AlarmAudioService.ACTION_CANCEL_SNOOZE) {
            AlarmAudioService.cancelSnooze(context)
            return
        }

        val rebooted = action == Intent.ACTION_BOOT_COMPLETED ||
            action == "android.intent.action.QUICKBOOT_POWERON"
        // The alarm is armed for a moment in time worked out from the local
        // clock, so a new time zone (travel) or a changed clock leaves it at the
        // wrong hour: 07:30 must stay 07:30 where the phone now is.
        val clockChanged = action == Intent.ACTION_TIME_CHANGED ||
            action == Intent.ACTION_TIMEZONE_CHANGED
        if (rebooted || clockChanged) {
            // Re-arming needs the saved config, which lives in Dart's prefs. Read
            // the same SharedPreferences file directly — launching Flutter just to
            // reschedule would be far heavier than this.
            try {
                val prefs = context.getSharedPreferences(
                    "FlutterSharedPreferences", Context.MODE_PRIVATE)
                // A reboot drops EVERY alarm, the snooze one-shot included, so its
                // recorded fire time is now a lie. Cleared before the early return
                // below, because it is wrong whether or not the alarm is enabled.
                // A clock change keeps the snooze: it is a span from when it was
                // set, not a time of day, and its alarm is still armed.
                // A reboot drops the snooze's alarm too: arm it again for its time,
                // or ring now if it came due while the phone was off (up to ten
                // minutes late; older than that, the moment has passed).
                if (rebooted) {
                    val key = "flutter.${AlarmAudioService.PREF_SNOOZE_AT}"
                    val snoozeAt = try { prefs.getLong(key, 0L) } catch (_: Exception) { 0L }
                    val now = System.currentTimeMillis()
                    when {
                        snoozeAt > now -> AlarmAudioService.armSnoozeAt(context, snoozeAt)
                        snoozeAt > now - 10 * 60_000L ->
                            AlarmAudioService.armSnoozeAt(context, now + 5_000L)
                        else -> prefs.edit().remove(key).apply()
                    }
                }
                val enabled = prefs.getBoolean("flutter.auvy_alarm_enabled", false)
                if (!enabled) return
                val hour = prefs.getLong("flutter.auvy_alarm_hour", 7L).toInt()
                val minute = prefs.getLong("flutter.auvy_alarm_minute", 30L).toInt()
                val daysCsv = prefs.getString("flutter.auvy_alarm_days", "") ?: ""
                val days = parseDartDaysToCalendarDays(daysCsv)
                // A one-off alarm whose scheduled time has already passed must
                // NOT be re-armed for tomorrow on reboot or time-zone change.
                if (days.isEmpty()) {
                    val onceAt = prefs.getLong("flutter.auvy_alarm_once_at", 0L)
                    if (onceAt in 1L..System.currentTimeMillis()) {
                        prefs.edit()
                            .putBoolean("flutter.auvy_alarm_enabled", false)
                            .remove("flutter.auvy_alarm_once_at")
                            .apply()
                        Log.i("AuvyAlarm", "one-off alarm already passed — cleared instead of re-arming")
                        return
                    }
                }
                AlarmScheduler.schedule(context, hour, minute, days)
                // A one-off alarm now rings at its local time on the new clock:
                // record that moment, or the app (which switches a one-off off
                // once its recorded time has passed) would show it off while it
                // is still armed for later.
                if (days.isEmpty()) {
                    prefs.edit()
                        .putLong("flutter.auvy_alarm_once_at",
                            AlarmScheduler.nextOneOffTrigger(hour, minute))
                        .apply()
                }
                Log.i("AuvyAlarm", if (rebooted) "re-armed after boot" else "re-armed for the new clock")
            } catch (e: Exception) {
                Log.w("AuvyAlarm", "boot re-arm failed: ${e.message}")
            }
            return
        }

        Log.i("AuvyAlarm", "alarm fired — starting alarm audio")

        // Start the sound first: AlarmAudioService plays on its own, so everything
        // below is only about showing the app. Receiving your own exact alarm
        // (setAlarmClock) is an allowed exemption for starting a foreground service
        // from the background.
        AlarmAudioService.firedAtElapsedMs = android.os.SystemClock.elapsedRealtime()
        // Keep the CPU awake across the BroadcastReceiver → ForegroundService handoff
        // so Doze cannot pause the process before startForeground posts the full-screen intent.
        AlarmAudioService.acquireBootWakeLock(context)
        AlarmAudioService.start(context)

        // setAlarmClock is one-shot, so a repeating alarm must be re-armed after
        // each fire or that weekday would never ring again. Done natively because
        // the app is usually not running at alarm time. The whole week is re-armed
        // (each day has its own PendingIntent, so this just replaces identical ones),
        // which also heals any day that was lost.
        reArmRepeats(context)

        val launch = Intent(context, AlarmActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_NO_USER_ACTION,
            )
            putExtra(AlarmScheduler.EXTRA_ALARM, true)
        }

        // Best-effort launch of the alarm screen. Starting an activity from a
        // background receiver is blocked on Android 10+, so this only works when
        // Auvy is already in the foreground; otherwise the service's notification
        // carries the full-screen intent. singleTop avoids a duplicate activity.
        try {
            context.startActivity(launch)
        } catch (e: Exception) {
            Log.i("AuvyAlarm", "direct start unavailable (expected in background): ${e.message}")
        }
    }

    /**
     * Re-arm a repeating alarm after one of its days has fired.
     *
     * Reads the same SharedPreferences file the boot path does, since launching
     * Flutter just to reschedule would be much heavier.
     *
     * A one-shot alarm (no days selected) is not re-armed.
     */
    private fun reArmRepeats(context: Context) {
        try {
            val prefs = context.getSharedPreferences(
                "FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (!prefs.getBoolean("flutter.auvy_alarm_enabled", false)) return
            val daysCsv = prefs.getString("flutter.auvy_alarm_days", "") ?: ""
            val days = parseDartDaysToCalendarDays(daysCsv)
            if (days.isEmpty()) {
                // One-shot alarm has fired: turn it off in prefs immediately so
                // a reboot or clock/timezone change never resurrects it tomorrow.
                prefs.edit()
                    .putBoolean("flutter.auvy_alarm_enabled", false)
                    .remove("flutter.auvy_alarm_once_at")
                    .apply()
                return
            }
            val hour = prefs.getLong("flutter.auvy_alarm_hour", 7L).toInt()
            val minute = prefs.getLong("flutter.auvy_alarm_minute", 30L).toInt()
            // 60 s safety margin: if Android delivered this alarm a few ms
            // before :00.000, advance to next week instead of double-firing today.
            AlarmScheduler.schedule(context, hour, minute, days, minLeadMs = 60_000L)
            Log.i("AuvyAlarm", "re-armed ${days.size} repeating day(s) after firing")
        } catch (e: Exception) {
            Log.w("AuvyAlarm", "re-arm after firing FAILED: ${e.message} — this alarm will not ring again on this day until the app is opened")
        }
    }

    /**
     * Dart stores `auvy_alarm_days` using `DateTime.monday = 1 .. DateTime.sunday = 7`,
     * whereas [AlarmScheduler.schedule] expects `java.util.Calendar` constants
     * (`Calendar.SUNDAY = 1 .. Calendar.SATURDAY = 7`).
     */
    private fun parseDartDaysToCalendarDays(csv: String): Set<Int> =
        csv.split(',')
            .mapNotNull { it.trim().toIntOrNull() }
            .filter { it in 1..7 }
            .map { d -> if (d == 7) Calendar.SUNDAY else d + 1 }
            .toSet()
}
