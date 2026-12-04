package com.orailnoor.privateagent

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import android.util.Log

/**
 * Captures incoming SMS messages, concatenates multi-part PDUs per sender,
 * optionally resolves contact names, and emits `new_sms` trigger events.
 */
class SmsTriggerReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "SmsTriggerReceiver"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val appCtx = context.applicationContext
        if (!TriggerIndexPrefs.isTriggerTypeEnabled(appCtx, "new_sms")) {
            return
        }

        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (messages.isNullOrEmpty()) return

        val grouped = LinkedHashMap<String, StringBuilder>()
        for (sms in messages) {
            val sender = sms.displayOriginatingAddress ?: sms.originatingAddress ?: ""
            val body = sms.displayMessageBody ?: sms.messageBody ?: ""
            val buf = grouped.getOrPut(sender) { StringBuilder() }
            buf.append(body)
        }

        val nowIso = TriggerIndexPrefs.isoNow()
        for ((sender, bodyBuf) in grouped) {
            val body = bodyBuf.toString().trim()
            val contactName = TriggerIndexPrefs.lookupContactName(appCtx, sender)
            val payload = mapOf<String, Any>(
                "sender" to sender,
                "contact_name" to contactName,
                "body" to body,
                "timestamp" to nowIso
            )
            Log.d(TAG, "Forwarding new_sms trigger from '$sender'")
            MainActivity.dispatchTriggerEvent(appCtx, "new_sms", payload)
        }
    }
}
