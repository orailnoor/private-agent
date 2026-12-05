package com.orailnoor.privateagent

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import org.json.JSONObject

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        Log.d("BootReceiver", "Received boot/package intent: $action")
        val appCtx = context.applicationContext

        val isDeviceBoot = action == Intent.ACTION_BOOT_COMPLETED ||
            action == "android.intent.action.QUICKBOOT_POWERON"
        val isPackageReplaced = action == Intent.ACTION_MY_PACKAGE_REPLACED

        if (!isDeviceBoot && !isPackageReplaced) return

        val prefs = appCtx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val bgEnabled = prefs.getBoolean("flutter.background_service_enabled", true)
        val telegramEnabled = prefs.getBoolean("flutter.telegram_enabled", false)
        val hasTriggers = TriggerIndexPrefs.hasAnyActiveTriggers(appCtx)

        if (bgEnabled || telegramEnabled || hasTriggers) {
            Log.d("BootReceiver", "Starting MacroForegroundService & booting Dart engine for schedule recovery")
            MacroForegroundService.startListener(
                appCtx,
                "Listening for Telegram commands & scheduled routines"
            )
            AgentEngineManager.ensureEngineRunningAsync(appCtx)
        }

        // Dispatch boot_completed triggers ONLY on actual device boot (never on app updates)
        if (isDeviceBoot) {
            val bootTriggers = TriggerIndexPrefs.getBootTriggers(appCtx)
            if (bootTriggers.isNotEmpty()) {
                val bootPayload = JSONObject().apply {
                    put("boot_action", action)
                    put("timestamp", TriggerIndexPrefs.isoNow())
                }
                for (bt in bootTriggers) {
                    val payloadWithDelay = JSONObject(bootPayload.toString()).apply {
                        put("delay_seconds", bt.delaySeconds)
                    }
                    Log.d(
                        "BootReceiver",
                        "Scheduling boot_completed trigger for ${bt.routineId} in ${bt.delaySeconds}s"
                    )
                    MacroAlarmScheduler.scheduleTriggerEventAlarm(
                        context = appCtx,
                        eventKey = "boot_${bt.routineId}_${bt.triggerId}",
                        triggerType = "boot_completed",
                        payloadJson = payloadWithDelay.toString(),
                        delaySeconds = bt.delaySeconds
                    )
                }
            }
        }
    }
}
