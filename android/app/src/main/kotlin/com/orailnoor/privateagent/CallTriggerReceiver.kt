package com.orailnoor.privateagent

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.telephony.TelephonyManager
import android.util.Log

/**
 * Tracks phone state transitions (`RINGING` -> `OFFHOOK` / `IDLE`) to emit
 * deduplicated `incoming_call` trigger events for both `ringing` and `missed_call`.
 *
 * Handles Android 9+ dual `RINGING` broadcasts (where the first broadcast may omit
 * `EXTRA_INCOMING_NUMBER` and the second includes it when `READ_CALL_LOG` is granted),
 * while degrading gracefully to empty `phone_number` if `READ_CALL_LOG` is denied.
 */
class CallTriggerReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "CallTriggerReceiver"
        private const val PREFS_NAME = "PrivateAgentPrefs"
        private const val KEY_LAST_STATE = "call_last_state"
        private const val KEY_RINGING_NUMBER = "call_ringing_number"
        private const val KEY_WAS_OFFHOOK = "call_was_offhook"
        private const val KEY_RINGING_EMITTED = "call_ringing_emitted"
        private const val KEY_SESSION_TS = "call_session_ts"
        private const val SESSION_TTL_MS = 180_000L
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != TelephonyManager.ACTION_PHONE_STATE_CHANGED) return
        val appCtx = context.applicationContext
        if (!TriggerIndexPrefs.isTriggerTypeEnabled(appCtx, "incoming_call")) {
            return
        }

        val state = intent.getStringExtra(TelephonyManager.EXTRA_STATE) ?: return
        @Suppress("DEPRECATION")
        val incomingNumber = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER)?.trim()

        val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()
        val prevSessionTs = prefs.getLong(KEY_SESSION_TS, 0L)
        if (prevSessionTs > 0L && (now - prevSessionTs) > SESSION_TTL_MS) {
            prefs.edit()
                .remove(KEY_LAST_STATE)
                .remove(KEY_RINGING_NUMBER)
                .remove(KEY_WAS_OFFHOOK)
                .remove(KEY_RINGING_EMITTED)
                .remove(KEY_SESSION_TS)
                .apply()
        }

        val lastState = prefs.getString(KEY_LAST_STATE, TelephonyManager.EXTRA_STATE_IDLE)

        when (state) {
            TelephonyManager.EXTRA_STATE_RINGING -> {
                val isNewSession = lastState != TelephonyManager.EXTRA_STATE_RINGING
                val savedNumber = if (isNewSession) "" else (prefs.getString(KEY_RINGING_NUMBER, "") ?: "")
                val resolvedNumber = if (!incomingNumber.isNullOrEmpty()) incomingNumber else savedNumber
                val alreadyEmitted = !isNewSession && prefs.getBoolean(KEY_RINGING_EMITTED, false)

                prefs.edit()
                    .putString(KEY_LAST_STATE, TelephonyManager.EXTRA_STATE_RINGING)
                    .putString(KEY_RINGING_NUMBER, resolvedNumber)
                    .putBoolean(KEY_WAS_OFFHOOK, false)
                    .putLong(KEY_SESSION_TS, now)
                    .apply()

                if (alreadyEmitted) {
                    return
                }

                if (!incomingNumber.isNullOrEmpty()) {
                    emitCallEvent(appCtx, "ringing", incomingNumber)
                    prefs.edit().putBoolean(KEY_RINGING_EMITTED, true).apply()
                } else {
                    // Wait briefly for Android's paired RINGING broadcast carrying EXTRA_INCOMING_NUMBER
                    val pending = goAsync()
                    Handler(Looper.getMainLooper()).postDelayed({
                        try {
                            val latestEmitted = prefs.getBoolean(KEY_RINGING_EMITTED, false)
                            val latestState = prefs.getString(KEY_LAST_STATE, TelephonyManager.EXTRA_STATE_IDLE)
                            if (!latestEmitted && latestState == TelephonyManager.EXTRA_STATE_RINGING) {
                                val num = prefs.getString(KEY_RINGING_NUMBER, "") ?: ""
                                emitCallEvent(appCtx, "ringing", num)
                                prefs.edit().putBoolean(KEY_RINGING_EMITTED, true).apply()
                            }
                        } finally {
                            pending.finish()
                        }
                    }, 300L)
                }
            }

            TelephonyManager.EXTRA_STATE_OFFHOOK -> {
                prefs.edit()
                    .putString(KEY_LAST_STATE, TelephonyManager.EXTRA_STATE_OFFHOOK)
                    .putBoolean(KEY_WAS_OFFHOOK, true)
                    .putLong(KEY_SESSION_TS, now)
                    .apply()
            }

            TelephonyManager.EXTRA_STATE_IDLE -> {
                val wasOffhook = prefs.getBoolean(KEY_WAS_OFFHOOK, false)
                val ringingNumber = prefs.getString(KEY_RINGING_NUMBER, "") ?: ""
                if (lastState == TelephonyManager.EXTRA_STATE_RINGING && !wasOffhook) {
                    emitCallEvent(appCtx, "missed_call", ringingNumber)
                }
                prefs.edit()
                    .putString(KEY_LAST_STATE, TelephonyManager.EXTRA_STATE_IDLE)
                    .remove(KEY_RINGING_NUMBER)
                    .putBoolean(KEY_WAS_OFFHOOK, false)
                    .putBoolean(KEY_RINGING_EMITTED, false)
                    .remove(KEY_SESSION_TS)
                    .apply()
            }
        }
    }

    private fun emitCallEvent(context: Context, callEvent: String, phoneNumber: String) {
        val contactName = TriggerIndexPrefs.lookupContactName(context, phoneNumber)
        val payload = mapOf<String, Any>(
            "call_event" to callEvent,
            "phone_number" to phoneNumber,
            "contact_name" to contactName,
            "timestamp" to TriggerIndexPrefs.isoNow()
        )
        Log.d(TAG, "Forwarding incoming_call ($callEvent) trigger")
        MainActivity.dispatchTriggerEvent(context, "incoming_call", payload)
    }
}
