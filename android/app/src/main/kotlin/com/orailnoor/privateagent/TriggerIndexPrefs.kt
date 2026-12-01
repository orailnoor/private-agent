package com.orailnoor.privateagent

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.ContactsContract
import android.util.Log
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant

data class BootTriggerConfig(
    val routineId: String,
    val triggerId: String,
    val delaySeconds: Long
)

/**
 * Lightweight native cache of active Dart routine trigger subscriptions,
 * package allowlists, boot triggers, and active-user gating policies.
 */
object TriggerIndexPrefs {
    private const val TAG = "TriggerIndexPrefs"
    private const val PREFS_NAME = "PrivateAgentPrefs"
    private const val KEY_TRIGGER_INDEX = "active_trigger_index"

    fun saveIndex(context: Context, indexMap: Map<*, *>) {
        try {
            val json = JSONObject()
            val typesArr = JSONArray()
            (indexMap["enabled_event_types"] as? List<*>)?.forEach {
                it?.toString()?.let { t -> typesArr.put(t) }
            }
            json.put("enabled_event_types", typesArr)

            val pkgsArr = JSONArray()
            (indexMap["notification_packages"] as? List<*>)?.forEach {
                it?.toString()?.let { p -> pkgsArr.put(p.lowercase()) }
            }
            json.put("notification_packages", pkgsArr)
            json.put("notification_wildcard", indexMap["notification_wildcard"] == true)
            json.put("notification_include_ongoing", indexMap["notification_include_ongoing"] == true)
            json.put("notification_include_group_summary", indexMap["notification_include_group_summary"] == true)
            json.put("has_active_triggers", indexMap["has_active_triggers"] == true)

            val bootArr = JSONArray()
            (indexMap["boot_triggers"] as? List<*>)?.forEach { item ->
                if (item is Map<*, *>) {
                    val obj = JSONObject().apply {
                        put("routine_id", item["routine_id"]?.toString() ?: "")
                        put("trigger_id", item["trigger_id"]?.toString() ?: "")
                        put("delay_seconds", (item["delay_seconds"] as? Number)?.toLong() ?: 30L)
                    }
                    bootArr.put(obj)
                }
            }
            json.put("boot_triggers", bootArr)

            val policiesObj = JSONObject()
            (indexMap["routine_active_user_policies"] as? Map<*, *>)?.forEach { (k, v) ->
                if (k != null && v != null) {
                    policiesObj.put(k.toString(), v.toString())
                }
            }
            json.put("routine_active_user_policies", policiesObj)

            context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_TRIGGER_INDEX, json.toString())
                .commit()
        } catch (e: Exception) {
            Log.e(TAG, "Failed saving trigger index: ${e.message}")
        }
    }

    private fun readIndex(context: Context): JSONObject? {
        return try {
            val raw = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getString(KEY_TRIGGER_INDEX, null)
            if (raw.isNullOrEmpty()) null else JSONObject(raw)
        } catch (_: Exception) {
            null
        }
    }

    fun isTriggerTypeEnabled(context: Context, triggerType: String): Boolean {
        val obj = readIndex(context) ?: return false
        val arr = obj.optJSONArray("enabled_event_types") ?: return false
        for (i in 0 until arr.length()) {
            if (arr.optString(i) == triggerType) return true
        }
        return false
    }

    fun shouldAllowNotificationPackage(context: Context, packageName: String): Boolean {
        val obj = readIndex(context) ?: return false
        if (obj.optBoolean("notification_wildcard", false)) return true
        val arr = obj.optJSONArray("notification_packages") ?: return false
        val target = packageName.lowercase()
        for (i in 0 until arr.length()) {
            if (arr.optString(i).lowercase() == target) return true
        }
        return false
    }

    fun includeOngoingNotifications(context: Context): Boolean {
        return readIndex(context)?.optBoolean("notification_include_ongoing", false) ?: false
    }

    fun includeGroupSummaryNotifications(context: Context): Boolean {
        return readIndex(context)?.optBoolean("notification_include_group_summary", false) ?: false
    }

    fun hasAnyActiveTriggers(context: Context): Boolean {
        return readIndex(context)?.optBoolean("has_active_triggers", false) ?: false
    }

    fun getRoutineActiveUserPolicy(context: Context, routineId: String): String {
        val policies = readIndex(context)?.optJSONObject("routine_active_user_policies")
        return policies?.optString(routineId, "postpone5m") ?: "postpone5m"
    }

    fun getBootTriggers(context: Context): List<BootTriggerConfig> {
        val obj = readIndex(context) ?: return emptyList()
        val arr = obj.optJSONArray("boot_triggers") ?: return emptyList()
        val list = mutableListOf<BootTriggerConfig>()
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            val routineId = item.optString("routine_id", "")
            val triggerId = item.optString("trigger_id", "")
            val delay = item.optLong("delay_seconds", 30L).coerceIn(0L, 300L)
            if (routineId.isNotEmpty()) {
                list.add(BootTriggerConfig(routineId, triggerId, delay))
            }
        }
        return list
    }

    fun lookupContactName(context: Context, phoneNumber: String?): String {
        if (phoneNumber.isNullOrBlank()) return ""
        val hasPerm = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_CONTACTS
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasPerm) return ""

        return try {
            val uri = Uri.withAppendedPath(
                ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                Uri.encode(phoneNumber)
            )
            context.contentResolver.query(
                uri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    cursor.getString(0) ?: ""
                } else {
                    ""
                }
            } ?: ""
        } catch (e: Exception) {
            Log.w(TAG, "Contact lookup failed: ${e.message}")
            ""
        }
    }

    fun isoNow(): String = Instant.now().toString()

    fun jsonObjectToMap(obj: JSONObject?): Map<String, Any?> {
        if (obj == null) return emptyMap()
        val map = mutableMapOf<String, Any?>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val k = keys.next()
            map[k] = jsonValueToStandard(obj.opt(k))
        }
        return map
    }

    fun jsonValueToStandard(value: Any?): Any? {
        return when (value) {
            null, JSONObject.NULL -> null
            is JSONObject -> jsonObjectToMap(value)
            is JSONArray -> (0 until value.length()).map { i -> jsonValueToStandard(value.opt(i)) }
            else -> value
        }
    }
}
