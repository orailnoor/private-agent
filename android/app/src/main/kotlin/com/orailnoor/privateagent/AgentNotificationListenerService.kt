package com.orailnoor.privateagent

import android.app.Notification
import android.content.Context
import android.os.Build
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log

/**
 * Listens for Android status bar notifications and emits structured `new_notification`
 * trigger events into [MainActivity.dispatchTriggerEvent] whenever enabled routines
 * subscribe to notifications from the posting package.
 */
class AgentNotificationListenerService : NotificationListenerService() {
    companion object {
        private const val TAG = "AgentNotifListener"
        private const val DEDUPE_WINDOW_MS = 2000L
        private val recentHashes = LinkedHashMap<String, Long>()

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
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        val pkg = sbn.packageName ?: return
        if (pkg == packageName) return

        val appCtx = applicationContext
        if (!TriggerIndexPrefs.isTriggerTypeEnabled(appCtx, "new_notification")) {
            return
        }
        if (!TriggerIndexPrefs.shouldAllowNotificationPackage(appCtx, pkg)) {
            return
        }

        val notification = sbn.notification ?: return
        val flags = notification.flags
        val isOngoing = (flags and Notification.FLAG_ONGOING_EVENT) != 0 ||
            (flags and Notification.FLAG_FOREGROUND_SERVICE) != 0
        val isGroupSummary = (flags and Notification.FLAG_GROUP_SUMMARY) != 0

        if (isOngoing && !TriggerIndexPrefs.includeOngoingNotifications(appCtx)) {
            return
        }
        if (isGroupSummary && !TriggerIndexPrefs.includeGroupSummaryNotifications(appCtx)) {
            return
        }

        val extras = notification.extras
        val title = extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val text = extras?.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val bigText = extras?.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim().orEmpty()
        val subText = extras?.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim().orEmpty()

        if (title.isEmpty() && text.isEmpty() && bigText.isEmpty()) {
            return
        }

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

        val appName = try {
            val ai = packageManager.getApplicationInfo(pkg, 0)
            packageManager.getApplicationLabel(ai).toString()
        } catch (_: Exception) {
            pkg
        }

        val channelId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            notification.channelId.orEmpty()
        } else {
            ""
        }

        val payload = mapOf<String, Any>(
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
            "is_group_summary" to isGroupSummary
        )

        Log.d(TAG, "Forwarding notification trigger from $pkg ($title)")
        MainActivity.dispatchTriggerEvent(appCtx, "new_notification", payload)
    }
}
