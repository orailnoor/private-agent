package com.orailnoor.privateagent

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

object MacroAlarmScheduler {
    private const val TAG = "MacroAlarmScheduler"
    private const val PREFS_NAME = "PrivateAgentPrefs"

    fun canScheduleExactAlarms(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            return alarmManager?.canScheduleExactAlarms() ?: false
        }
        return true
    }

    private fun alarmKey(routineId: String, triggerId: String?): String {
        return if (!triggerId.isNullOrEmpty()) "${routineId}__$triggerId" else routineId
    }

    private fun recordAlarmKey(context: Context, routineId: String, key: String) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val prefKey = "alarm_keys_$routineId"
        val existing = prefs.getStringSet(prefKey, emptySet())?.toMutableSet() ?: mutableSetOf()
        existing.add(key)
        prefs.edit().putStringSet(prefKey, existing).apply()
    }

    fun scheduleRoutineAlarm(
        context: Context,
        routineId: String,
        delaySeconds: Long,
        triggerId: String? = null,
        triggerType: String? = null,
        triggerPayloadJson: String? = null
    ) {
        val key = alarmKey(routineId, triggerId)
        recordAlarmKey(context, routineId, key)

        val intent = Intent(context, MacroWakeReceiver::class.java).apply {
            action = "${context.packageName}.TRIGGER_ROUTINE"
            putExtra("routine_id", routineId)
            if (!triggerId.isNullOrEmpty()) putExtra("trigger_id", triggerId)
            if (!triggerType.isNullOrEmpty()) putExtra("trigger_type", triggerType)
            if (!triggerPayloadJson.isNullOrEmpty()) putExtra("trigger_payload_json", triggerPayloadJson)
        }

        scheduleBroadcastAlarm(
            context = context,
            requestCode = key.hashCode(),
            intent = intent,
            delaySeconds = delaySeconds,
            label = "routine $key"
        )
    }

    fun scheduleTriggerEventAlarm(
        context: Context,
        eventKey: String,
        triggerType: String,
        payloadJson: String,
        delaySeconds: Long
    ) {
        val intent = Intent(context, MacroWakeReceiver::class.java).apply {
            action = "${context.packageName}.TRIGGER_EVENT"
            putExtra("trigger_type", triggerType)
            putExtra("trigger_payload_json", payloadJson)
        }
        scheduleBroadcastAlarm(
            context = context,
            requestCode = eventKey.hashCode(),
            intent = intent,
            delaySeconds = delaySeconds,
            label = "event $triggerType ($eventKey)"
        )
    }

    private fun scheduleBroadcastAlarm(
        context: Context,
        requestCode: Int,
        intent: Intent,
        delaySeconds: Long,
        label: String
    ) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }

        val pendingIntent = PendingIntent.getBroadcast(context, requestCode, intent, flags)
        // Add 0-3000ms bounded random jitter for scheduled alarms so routines sharing
        // the same minute boundary do not contend for shared execution locks simultaneously.
        val jitterMs = if (delaySeconds > 0) kotlin.random.Random.nextLong(0L, 3001L) else 0L
        val triggerAtMillis = System.currentTimeMillis() + (delaySeconds * 1000L) + jitterMs

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (alarmManager.canScheduleExactAlarms()) {
                    alarmManager.setExactAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        triggerAtMillis,
                        pendingIntent
                    )
                    Log.d(TAG, "Scheduled exact alarm for $label in ${delaySeconds}s ($triggerAtMillis)")
                } else {
                    alarmManager.setAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        triggerAtMillis,
                        pendingIntent
                    )
                    Log.d(TAG, "Scheduled inexact-while-idle alarm for $label in ${delaySeconds}s (exact permission not granted)")
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                alarmManager.setExactAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    triggerAtMillis,
                    pendingIntent
                )
                Log.d(TAG, "Scheduled alarm for $label in ${delaySeconds}s")
            } else {
                alarmManager.setExact(
                    AlarmManager.RTC_WAKEUP,
                    triggerAtMillis,
                    pendingIntent
                )
                Log.d(TAG, "Scheduled exact alarm for $label in ${delaySeconds}s")
            }
        } catch (se: SecurityException) {
            Log.w(TAG, "SecurityException scheduling exact alarm. Falling back to setAndAllowWhileIdle: ${se.message}")
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    alarmManager.setAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        triggerAtMillis,
                        pendingIntent
                    )
                } else {
                    alarmManager.set(
                        AlarmManager.RTC_WAKEUP,
                        triggerAtMillis,
                        pendingIntent
                    )
                }
                Log.d(TAG, "Fallback alarm scheduled for $label in ${delaySeconds}s")
            } catch (fallbackEx: Exception) {
                Log.e(TAG, "Failed fallback alarm schedule: ${fallbackEx.message}", fallbackEx)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error scheduling alarm: ${e.message}", e)
        }
    }

    fun cancelRoutineAlarm(context: Context, routineId: String, triggerId: String? = null) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val prefKey = "alarm_keys_$routineId"

        val keysToCancel = if (!triggerId.isNullOrEmpty()) {
            listOf(alarmKey(routineId, triggerId))
        } else {
            val tracked = prefs.getStringSet(prefKey, emptySet())?.toMutableSet() ?: mutableSetOf()
            tracked.add(routineId)
            tracked.toList()
        }

        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_NO_CREATE
        }

        for (key in keysToCancel) {
            val intent = Intent(context, MacroWakeReceiver::class.java).apply {
                action = "${context.packageName}.TRIGGER_ROUTINE"
                putExtra("routine_id", routineId)
            }
            val pendingIntent = PendingIntent.getBroadcast(context, key.hashCode(), intent, flags)
            if (pendingIntent != null) {
                alarmManager.cancel(pendingIntent)
                pendingIntent.cancel()
                Log.d(TAG, "Cancelled alarm for $key")
            }
        }

        if (triggerId.isNullOrEmpty()) {
            prefs.edit().remove(prefKey).apply()
        } else {
            val tracked = prefs.getStringSet(prefKey, emptySet())?.toMutableSet()
            if (tracked != null && tracked.remove(alarmKey(routineId, triggerId))) {
                prefs.edit().putStringSet(prefKey, tracked).apply()
            }
        }
    }
}
