package com.orailnoor.privateagent

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import android.util.Log
import org.json.JSONObject

class MacroWakeReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "MacroWakeReceiver"
        var wakeLock: PowerManager.WakeLock? = null
        var onRoutineTriggerCallback: ((String) -> Unit)? = null
        var onRoutineStopCallback: (() -> Unit)? = null

        fun acquireWakeLock(context: Context, timeoutMs: Long = 180_000L) {
            try {
                if (wakeLock == null || wakeLock?.isHeld == false) {
                    val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                    wakeLock = pm?.newWakeLock(
                        PowerManager.PARTIAL_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                        "PrivateAgent:RoutineExecutionLock"
                    )
                    wakeLock?.setReferenceCounted(false)
                }
                wakeLock?.acquire(timeoutMs)
                Log.d(TAG, "WakeLock acquired for routine execution (${timeoutMs}ms)")
            } catch (e: Exception) {
                Log.e(TAG, "Error acquiring wake lock: ${e.message}")
            }
        }

        fun releaseWakeLock() {
            try {
                if (wakeLock?.isHeld == true) {
                    wakeLock?.release()
                    Log.d(TAG, "WakeLock released")
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error releasing wake lock: ${e.message}")
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        Log.d(TAG, "Received action: $action")

        when {
            action.endsWith(".TRIGGER_ROUTINE") -> {
                val routineId = intent.getStringExtra("routine_id") ?: ""
                val triggerId = intent.getStringExtra("trigger_id")
                val triggerType = intent.getStringExtra("trigger_type")
                val triggerPayloadJson = intent.getStringExtra("trigger_payload_json")
                Log.d(TAG, "Triggering routine: $routineId (type=$triggerType)")

                val policy = TriggerIndexPrefs.getRoutineActiveUserPolicy(context, routineId)
                val userActive = AgentAccessibilityService.isUserActivelyInteracting(context, 30_000L)

                if (userActive && policy == "postpone5m") {
                    Log.d(TAG, "User actively using phone. Postponing routine $routineId by 5 minutes (preserving payload)")
                    MacroAlarmScheduler.scheduleRoutineAlarm(
                        context = context,
                        routineId = routineId,
                        delaySeconds = 300L,
                        triggerId = triggerId,
                        triggerType = triggerType,
                        triggerPayloadJson = triggerPayloadJson
                    )
                    return
                }

                if (userActive && policy == "skip") {
                    // Dispatch silently so Dart logs 'skipped' without waking or flashing execution UI
                    AgentEngineManager.ensureEngineRunningAsync(context)
                    onRoutineTriggerCallback?.invoke(routineId)
                    MainActivity.dispatchRoutineTrigger(
                        context,
                        routineId,
                        triggerType = triggerType,
                        triggerPayloadJson = triggerPayloadJson
                    )
                    return
                }

                // Acquire WakeLock
                acquireWakeLock(context)

                // Wake screen
                MacroForegroundService.wakeScreenTemporarily(context, 6000L)

                // Start Foreground Service in execution mode
                MacroForegroundService.startExecution(context, "Executing scheduled routine...")

                // Boot/ensure persistent Dart engine and dispatch via race-free queue/channel bridge
                AgentEngineManager.ensureEngineRunningAsync(context)
                onRoutineTriggerCallback?.invoke(routineId)
                MainActivity.dispatchRoutineTrigger(
                    context,
                    routineId,
                    triggerType = triggerType,
                    triggerPayloadJson = triggerPayloadJson
                )
            }

            action.endsWith(".TRIGGER_EVENT") -> {
                val triggerType = intent.getStringExtra("trigger_type") ?: ""
                val payloadJson = intent.getStringExtra("trigger_payload_json")
                if (triggerType.isNotEmpty()) {
                    val payloadMap = if (!payloadJson.isNullOrEmpty()) {
                        try {
                            TriggerIndexPrefs.jsonObjectToMap(JSONObject(payloadJson))
                        } catch (_: Exception) {
                            emptyMap()
                        }
                    } else {
                        emptyMap()
                    }
                    acquireWakeLock(context, 60_000L)
                    MainActivity.dispatchTriggerEvent(context, triggerType, payloadMap)
                }
            }

            action.endsWith(".STOP_ROUTINE") -> {
                Log.d(TAG, "Stop routine requested by user")
                MainActivity.dispatchEmergencyStop(context, clearQueue = false)
                MacroForegroundService.startListener(context)
            }

            action.endsWith(".STOP_BACKGROUND_SERVICE") -> {
                Log.d(TAG, "Stop background listener requested by user")
                releaseWakeLock()
                MacroForegroundService.stop(context)
                MainActivity.channelSink?.invokeMethod("onBackgroundServiceStopped", null)
            }
        }
    }
}
