package com.orailnoor.privateagent

import android.app.Notification
import android.content.Context
import android.os.Build
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log

/**
 * Listens for Android status bar notifications, maintains a bounded recent/active
 * buffer for the `read_notifications` tool, and emits `new_notification` trigger
 * events into [MainActivity.dispatchTriggerEvent] whenever enabled routines
 * subscribe to notifications from the posting package.
 */
class AgentNotificationListenerService : NotificationListenerService() {
    companion object {
        private const val TAG = "AgentNotifListener"
        private const val DEDUPE_WINDOW_MS = 2000L
        private const val MAX_RECENT_NOTIFICATIONS = 50
        private val recentHashes = LinkedHashMap<String, Long>()
        private val recentBuffer = ArrayDeque<Map<String, Any?>>()
        @Volatile
        private var activeInstance: AgentNotificationListenerService? = null

        fun isEnabled(context: Context): Boolean {
            return try {
                val flat = Settings.Secure.getString(
                    context.contentResolver,
                    "enabled_notification_listeners"
                ) ?: return false
                val targetPkg = context.packageName
                flat.split(":").any { component ->
                    component.startsWith("$targetPkg/")
                }
            } catch (_: Exception) {
                false
            }
        }

        private fun recordInBuffer(entry: Map<String, Any?>) {
            val key = entry["notification_key"]?.toString().orEmpty()
            val title = entry["title"]?.toString().orEmpty()
            val text = entry["text"]?.toString().orEmpty()
            synchronized(recentBuffer) {
                recentBuffer.removeAll { existing ->
                    existing["notification_key"]?.toString().orEmpty() == key &&
                        existing["title"]?.toString().orEmpty() == title &&
                        existing["text"]?.toString().orEmpty() == text
                }
                recentBuffer.addFirst(entry)
                while (recentBuffer.size > MAX_RECENT_NOTIFICATIONS) {
                    recentBuffer.removeLast()
                }
            }
        }

        private fun extractEntry(
            context: Context,
            sbn: StatusBarNotification,
            isActive: Boolean
        ): Map<String, Any?>? {
            val pkg = sbn.packageName ?: return null
            if (pkg == context.packageName) return null
            val notification = sbn.notification ?: return null
            val flags = notification.flags
            val isOngoing = (flags and Notification.FLAG_ONGOING_EVENT) != 0 ||
                (flags and Notification.FLAG_FOREGROUND_SERVICE) != 0
            val isGroupSummary = (flags and Notification.FLAG_GROUP_SUMMARY) != 0

            val extras = notification.extras
            val title = extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
            val text = extras?.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty()
            val bigText = extras?.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim().orEmpty()
            val subText = extras?.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim().orEmpty()

            if (title.isEmpty() && text.isEmpty() && bigText.isEmpty()) {
                return null
            }

            val appName = try {
                val ai = context.packageManager.getApplicationInfo(pkg, 0)
                context.packageManager.getApplicationLabel(ai).toString()
            } catch (_: Exception) {
                pkg
            }

            val channelId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                notification.channelId.orEmpty()
            } else {
                ""
            }

            return mapOf(
                "package" to pkg,
                "app_name" to appName,
                "title" to title,
                "text" to text,
                "big_text" to bigText,
                "sub_text" to subText,
                "channel_id" to channelId,
                "notification_key" to (sbn.key ?: ""),
                "post_time" to sbn.postTime,
                "is_ongoing" to isOngoing,
                "is_group_summary" to isGroupSummary,
                "is_active" to isActive
            )
        }

        fun getRecentAndActiveNotifications(
            context: Context,
            packageFilter: String? = null,
            activeOnly: Boolean = true,
            limit: Int = 15
        ): Map<String, Any?> {
            val enabled = isEnabled(context)
            if (!enabled) {
                return mapOf(
                    "enabled" to false,
                    "notifications" to emptyList<Map<String, Any?>>(),
                    "error" to "Notification Access is not enabled. Enable it in Settings -> App Permissions -> Notification Access."
                )
            }

            val filter = packageFilter?.trim()?.lowercase().orEmpty()
            val cappedLimit = limit.coerceIn(1, 50)
            val combined = mutableListOf<Map<String, Any?>>()
            val seenKeys = mutableSetOf<String>()

            val service = activeInstance
            if (service != null) {
                try {
                    val activeList = service.activeNotifications ?: emptyArray()
                    for (sbn in activeList) {
                        val item = extractEntry(context, sbn, isActive = true) ?: continue
                        val uniqueKey = "${item["notification_key"]}|${item["post_time"]}"
                        if (seenKeys.add(uniqueKey)) {
                            combined.add(item)
                        }
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "Failed reading activeNotifications: ${e.message}")
                }
            }

            if (!activeOnly || service == null) {
                synchronized(recentBuffer) {
                    for (item in recentBuffer) {
                        val uniqueKey = "${item["notification_key"]}|${item["post_time"]}"
                        if (seenKeys.add(uniqueKey)) {
                            combined.add(item)
                        }
                    }
                }
            }

            val filtered = combined.filter { item ->
                if (filter.isEmpty()) {
                    true
                } else {
                    val pkg = item["package"]?.toString()?.lowercase().orEmpty()
                    val app = item["app_name"]?.toString()?.lowercase().orEmpty()
                    pkg.contains(filter) || app.contains(filter)
                }
            }.sortedByDescending { (it["post_time"] as? Long) ?: 0L }
                .take(cappedLimit)

            return mapOf(
                "enabled" to true,
                "count" to filtered.size,
                "notifications" to filtered
            )
        }
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        activeInstance = this
    }

    override fun onListenerDisconnected() {
        if (activeInstance === this) {
            activeInstance = null
        }
        super.onListenerDisconnected()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        val pkg = sbn.packageName ?: return
        if (pkg == packageName) return

        val appCtx = applicationContext
        val entry = extractEntry(appCtx, sbn, isActive = true) ?: return

        val title = entry["title"]?.toString().orEmpty()
        val text = entry["text"]?.toString().orEmpty()
        val bigText = entry["big_text"]?.toString().orEmpty()
        val isOngoing = entry["is_ongoing"] == true
        val isGroupSummary = entry["is_group_summary"] == true

        val dedupeKey = "${sbn.key}|$title|$text|$bigText"
        val now = System.currentTimeMillis()
        synchronized(recentHashes) {
            val lastSeen = recentHashes[dedupeKey]
            if (lastSeen != null && (now - lastSeen) < DEDUPE_WINDOW_MS) {
                return
            }
            recentHashes[dedupeKey] = now
            if (recentHashes.size > 60) {
                val oldestKey = recentHashes.entries.firstOrNull()?.key
                if (oldestKey != null) recentHashes.remove(oldestKey)
            }
        }

        if (!isGroupSummary) {
            recordInBuffer(entry)
        }

        if (!TriggerIndexPrefs.isTriggerTypeEnabled(appCtx, "new_notification")) {
            return
        }
        if (!TriggerIndexPrefs.shouldAllowNotificationPackage(appCtx, pkg)) {
            return
        }
        if (isOngoing && !TriggerIndexPrefs.includeOngoingNotifications(appCtx)) {
            return
        }
        if (isGroupSummary && !TriggerIndexPrefs.includeGroupSummaryNotifications(appCtx)) {
            return
        }

        val payload = HashMap<String, Any?>(entry).apply {
            remove("is_active")
        }

        Log.d(TAG, "Forwarding notification trigger from $pkg ($title)")
        MainActivity.dispatchTriggerEvent(appCtx, "new_notification", payload)
    }
}
