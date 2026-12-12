package com.orailnoor.privateagent

import android.app.ActivityOptions
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

class MacroForegroundService : Service() {
    companion object {
        private const val TAG = "MacroForegroundService"
        const val CHANNEL_ID = "privateagent_routine_fgs_channel"
        const val EXECUTION_CHANNEL_ID = "privateagent_execution_channel"
        const val NOTIFICATION_ID = 2001
        const val WAKEUP_NOTIFICATION_ID = 2002

        const val ACTION_START_LISTENER = "START_LISTENER"
        const val ACTION_START_EXECUTION = "START_EXECUTION"
        const val ACTION_STOP_SERVICE = "STOP_SERVICE"

        var isRunning = false
            private set
        var isExecutingRoutine = false
            private set

        private var instance: MacroForegroundService? = null

        fun endExecutionModeSync(context: Context) {
            val appCtx = context.applicationContext
            isExecutingRoutine = false
            cancelWakeupNotification(appCtx)
            AgentAccessibilityService.releaseKeepAwake("fgs_execution")
            AgentAccessibilityService.releaseKeepAwake("routine_executor")
            AgentAccessibilityService.releaseKeepAwake("routine_scheduler")
            MainActivity.currentActivity?.applyKeepScreenOn(false)
            instance?.releaseScreenBrightLock()
            MacroWakeReceiver.releaseWakeLock()
        }

        fun startListener(
            context: Context,
            statusText: String = "Listening for Telegram commands & scheduled routines",
            botToken: String? = null,
            telegramEnabled: Boolean = false
        ) {
            endExecutionModeSync(context)
            val intent = Intent(context, MacroForegroundService::class.java).apply {
                action = ACTION_START_LISTENER
                putExtra("status_text", statusText)
                if (botToken != null) putExtra("telegram_bot_token", botToken)
                putExtra("telegram_enabled", telegramEnabled)
            }
            startServiceCompat(context, intent)
        }

        fun startExecution(context: Context, routineTitle: String) {
            val intent = Intent(context, MacroForegroundService::class.java).apply {
                action = ACTION_START_EXECUTION
                putExtra("routine_title", routineTitle)
            }
            startServiceCompat(context, intent)
        }

        fun start(context: Context, routineTitle: String) {
            startExecution(context, routineTitle)
        }

        fun stop(context: Context) {
            endExecutionModeSync(context)
            val intent = Intent(context, MacroForegroundService::class.java).apply {
                action = ACTION_STOP_SERVICE
            }
            context.stopService(intent)
        }

        fun reloadTelegramPoller(botToken: String? = null, telegramEnabled: Boolean? = null) {
            instance?.let { service ->
                val prefs = service.getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
                val prevToken = prefs.getString("telegram_bot_token", null)
                val prevEnabled = prefs.getBoolean("telegram_enabled", false)
                val nextToken = botToken ?: prevToken
                val nextEnabled = telegramEnabled ?: prevEnabled
                val configChanged = (botToken != null && botToken != prevToken) ||
                    (telegramEnabled != null && telegramEnabled != prevEnabled)

                if (botToken != null || telegramEnabled != null) {
                    prefs.edit().apply {
                        botToken?.let { putString("telegram_bot_token", it) }
                        telegramEnabled?.let { putBoolean("telegram_enabled", it) }
                        apply()
                    }
                }

                if (!nextEnabled || nextToken.isNullOrEmpty()) {
                    service.stopTelegramPoller()
                    return
                }
                if (configChanged || !service.isPollingTelegram || service.pollingThread?.isAlive != true) {
                    service.stopTelegramPoller()
                    service.startTelegramPoller()
                } else {
                    Log.d(TAG, "Telegram poller already active with matching config; skipping redundant restart")
                }
            }
        }

        fun wakeScreenTemporarily(context: Context, durationMs: Long = 10000L) {
            try {
                val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                @Suppress("DEPRECATION")
                val screenLock = pm?.newWakeLock(
                    PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                    "PrivateAgent:ScreenWakeTelegram"
                )
                screenLock?.acquire(durationMs)
                Log.d(TAG, "Screen temporarily woken for $durationMs ms")
            } catch (e: Exception) {
                Log.e(TAG, "Error waking screen: ${e.message}")
            }
        }

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val listenerChannel = NotificationChannel(
                    CHANNEL_ID,
                    "PrivateAgent Background Service",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Keeps PrivateAgent active in the background for Telegram remote control and autonomous routines."
                    setShowBadge(false)
                }

                val executionChannel = NotificationChannel(
                    EXECUTION_CHANNEL_ID,
                    "PrivateAgent Task Wakeup & Execution",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Wakes the screen over the lockscreen when an autonomous routine or remote Telegram task starts."
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    setSound(null, null)
                    enableVibration(false)
                    setShowBadge(true)
                }

                val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                manager?.createNotificationChannel(listenerChannel)
                manager?.createNotificationChannel(executionChannel)
            }
        }

        /**
         * Posts a fresh high-priority notification with a BAL-opted-in fullScreenIntent
         * so Android 10-16 wakes and surfaces MainActivity over lockscreen when keyguard
         * dismissal is needed. Cancels automatically when MainActivity resumes or task ends.
         */
        fun triggerFullScreenWakeup(context: Context, title: String = "PrivateAgent starting task") {
            try {
                val appCtx = context.applicationContext
                ensureChannels(appCtx)
                val openIntent = Intent(appCtx, MainActivity::class.java).apply {
                    addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP
                    )
                }
                val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pendingIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    val opts = ActivityOptions.makeBasic().apply {
                        setPendingIntentBackgroundActivityStartMode(
                            ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                        )
                    }
                    PendingIntent.getActivity(appCtx, WAKEUP_NOTIFICATION_ID, openIntent, flags, opts.toBundle())
                } else {
                    PendingIntent.getActivity(appCtx, WAKEUP_NOTIFICATION_ID, openIntent, flags)
                }

                val notif = NotificationCompat.Builder(appCtx, EXECUTION_CHANNEL_ID)
                    .setContentTitle("PrivateAgent Executing")
                    .setContentText(title)
                    .setSmallIcon(R.mipmap.ic_launcher)
                    .setPriority(NotificationCompat.PRIORITY_MAX)
                    .setCategory(NotificationCompat.CATEGORY_ALARM)
                    .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                    .setAutoCancel(true)
                    .setContentIntent(pendingIntent)
                    .setFullScreenIntent(pendingIntent, true)
                    .build()

                val manager = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                manager?.notify(WAKEUP_NOTIFICATION_ID, notif)
            } catch (e: Exception) {
                Log.w(TAG, "Full-screen wakeup notification error: ${e.message}")
            }
        }

        fun cancelWakeupNotification(context: Context) {
            try {
                val manager = context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                manager?.cancel(WAKEUP_NOTIFICATION_ID)
            } catch (_: Exception) {}
        }

        private fun startServiceCompat(context: Context, intent: Intent) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start service: ${e.message}")
            }
        }
    }

    private var partialWakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var screenBrightWakeLock: PowerManager.WakeLock? = null

    @Volatile
    private var isPollingTelegram = false
    @Volatile
    private var pollerGeneration: Long = 0L
    @Volatile
    private var activePollConnection: HttpURLConnection? = null
    private var pollingThread: Thread? = null
    @Volatile
    private var lastUpdateId: Long = 0
    @Volatile
    private var lastDispatchedUpdateId: Long = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        lastDispatchedUpdateId = getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
            .getLong("last_dispatched_update_id", 0L)
        if (lastDispatchedUpdateId > lastUpdateId) {
            lastUpdateId = lastDispatchedUpdateId
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_START_LISTENER
        createNotificationChannel()

        when (action) {
            ACTION_STOP_SERVICE -> {
                Log.d(TAG, "Stopping service via ACTION_STOP_SERVICE")
                isRunning = false
                isExecutingRoutine = false
                cancelWakeupNotification(this)
                AgentAccessibilityService.clearAllKeepAwake()
                MainActivity.currentActivity?.applyKeepScreenOn(false)
                releaseScreenBrightLock()
                stopTelegramPoller()
                releaseLocks()
                stopForeground(true)
                stopSelf()
                return START_NOT_STICKY
            }

            ACTION_START_EXECUTION -> {
                Log.d(TAG, "Starting execution mode")
                isRunning = true
                isExecutingRoutine = true
                AgentEngineManager.ensureEngineRunningAsync(applicationContext)
                acquireLocks()
                acquireScreenBrightLock()
                AgentAccessibilityService.acquireKeepAwake("fgs_execution")
                MainActivity.currentActivity?.applyKeepScreenOn(true)
                val title = intent?.getStringExtra("routine_title") ?: "Running Autonomous Routine..."
                val notification = buildExecutionNotification(title)
                startForeground(NOTIFICATION_ID, notification)
            }

            else -> { // ACTION_START_LISTENER
                Log.d(TAG, "Starting listener mode")
                isRunning = true
                isExecutingRoutine = false
                cancelWakeupNotification(this)
                AgentAccessibilityService.releaseKeepAwake("fgs_execution")
                MainActivity.currentActivity?.applyKeepScreenOn(false)
                releaseScreenBrightLock()
                acquireLocks()
                AgentEngineManager.ensureEngineRunningAsync(applicationContext)

                // Save credentials passed in intent if present and restart poller if config changed
                val tokenExtra = intent?.getStringExtra("telegram_bot_token")
                val enabledExtra = intent?.getBooleanExtra("telegram_enabled", false) ?: false
                if (tokenExtra != null) {
                    val prefs = getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
                    val prevToken = prefs.getString("telegram_bot_token", null)
                    val prevEnabled = prefs.getBoolean("telegram_enabled", false)
                    val changed = (tokenExtra != prevToken) || (enabledExtra != prevEnabled)
                    prefs.edit()
                        .putString("telegram_bot_token", tokenExtra)
                        .putBoolean("telegram_enabled", enabledExtra)
                        .apply()
                    if (changed) {
                        stopTelegramPoller()
                    }
                }

                startTelegramPoller()
                val statusText = intent?.getStringExtra("status_text") ?: "Listening for Telegram commands & scheduled routines"
                val notification = buildListenerNotification(statusText)
                startForeground(NOTIFICATION_ID, notification)
            }
        }

        return START_STICKY
    }

    override fun onDestroy() {
        Log.d(TAG, "MacroForegroundService onDestroy")
        isRunning = false
        isExecutingRoutine = false
        AgentAccessibilityService.releaseKeepAwake("fgs_execution")
        releaseScreenBrightLock()
        stopTelegramPoller()
        releaseLocks()
        if (instance == this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun acquireLocks() {
        try {
            if (partialWakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                partialWakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "PrivateAgent:BackgroundListenerWakeLock")
                partialWakeLock?.setReferenceCounted(false)
            }
            if (partialWakeLock?.isHeld == false) {
                partialWakeLock?.acquire()
                Log.d(TAG, "Acquired PARTIAL_WAKE_LOCK for background listener")
            }

            if (wifiLock == null) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                @Suppress("DEPRECATION")
                wifiLock = wm?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "PrivateAgent:BackgroundWifiLock")
                wifiLock?.setReferenceCounted(false)
            }
            if (wifiLock?.isHeld == false) {
                wifiLock?.acquire()
                Log.d(TAG, "Acquired WifiLock for background listener")
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error acquiring locks: ${e.message}")
        }
    }

    private fun releaseLocks() {
        try {
            if (partialWakeLock?.isHeld == true) {
                partialWakeLock?.release()
                Log.d(TAG, "Released PARTIAL_WAKE_LOCK")
            }
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
                Log.d(TAG, "Released WifiLock")
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error releasing locks: ${e.message}")
        }
    }

    private fun acquireScreenBrightLock() {
        try {
            if (screenBrightWakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                @Suppress("DEPRECATION")
                screenBrightWakeLock = pm?.newWakeLock(
                    PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                    "PrivateAgent:ExecutionScreenBrightLock"
                )
                screenBrightWakeLock?.setReferenceCounted(false)
            }
            // Refresh bright wake lock up to 60 minutes (matching max routine timeout guardrail)
            screenBrightWakeLock?.acquire(3_600_000L)
            Log.d(TAG, "Acquired/refreshed SCREEN_BRIGHT_WAKE_LOCK for routine execution")
        } catch (e: Exception) {
            Log.e(TAG, "Error acquiring screen bright lock: ${e.message}")
        }
    }

    private fun releaseScreenBrightLock() {
        try {
            if (screenBrightWakeLock?.isHeld == true) {
                screenBrightWakeLock?.release()
                Log.d(TAG, "Released SCREEN_BRIGHT_WAKE_LOCK")
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error releasing screen bright lock: ${e.message}")
        }
    }

    @Synchronized
    private fun startTelegramPoller() {
        val ownPrefs = getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
        val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

        val enabled = ownPrefs.getBoolean(
            "telegram_enabled",
            flutterPrefs.getBoolean("flutter.telegram_enabled", false)
        )
        val token = ownPrefs.getString("telegram_bot_token", null)
            ?: flutterPrefs.getString("flutter.telegram_bot_token", "") ?: ""

        if (!enabled || token.isEmpty()) {
            Log.d(TAG, "Telegram poller not started: enabled=$enabled, tokenEmpty=${token.isEmpty()}")
            stopTelegramPoller()
            return
        }

        val lastToken = ownPrefs.getString("last_poller_token", null)
        if (lastToken != null && lastToken != token) {
            lastUpdateId = 0L
            lastDispatchedUpdateId = 0L
            ownPrefs.edit().putLong("last_dispatched_update_id", 0L).apply()
        }
        if (lastToken != token) {
            ownPrefs.edit().putString("last_poller_token", token).apply()
        }

        if (isPollingTelegram && pollingThread?.isAlive == true) return
        val generation = ++pollerGeneration
        isPollingTelegram = true

        pollingThread = Thread({
            Log.d(TAG, "Native Telegram background poller thread started (gen=$generation)")
            while (isPollingTelegram && pollerGeneration == generation) {
                try {
                    val currentPrefs = getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
                    val flPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

                    val currentToken = currentPrefs.getString("telegram_bot_token", null)
                        ?: flPrefs.getString("flutter.telegram_bot_token", "") ?: token
                    val isStillEnabled = currentPrefs.getBoolean(
                        "telegram_enabled",
                        flPrefs.getBoolean("flutter.telegram_enabled", false)
                    )

                    if (!isStillEnabled || currentToken.isEmpty()) {
                        Log.d(TAG, "Telegram polling disabled or token removed. Stopping.")
                        break
                    }

                    pollTelegramUpdates(currentToken, generation)
                } catch (e: Exception) {
                    if (isPollingTelegram && pollerGeneration == generation) {
                        Log.e(TAG, "Telegram polling cycle error: ${e.message}")
                        try { Thread.sleep(3000) } catch (_: InterruptedException) { break }
                    }
                }
            }
            if (pollerGeneration == generation) {
                isPollingTelegram = false
            }
            Log.d(TAG, "Native Telegram background poller thread stopped (gen=$generation)")
        }, "TelegramPollerThread-$generation").apply {
            isDaemon = true
            start()
        }
    }

    @Synchronized
    private fun stopTelegramPoller() {
        pollerGeneration++
        isPollingTelegram = false
        try {
            activePollConnection?.disconnect()
        } catch (_: Exception) {}
        activePollConnection = null
        pollingThread?.interrupt()
        pollingThread = null
    }

    private fun pollTelegramUpdates(token: String, generation: Long) {
        var connection: HttpURLConnection? = null
        try {
            val url = URL("https://api.telegram.org/bot$token/getUpdates")
            connection = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 30000
                readTimeout = 35000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
            activePollConnection = connection

            val body = JSONObject().apply {
                if (lastUpdateId > 0) {
                    put("offset", lastUpdateId + 1)
                }
                put("timeout", 20)
                put("allowed_updates", JSONArray().put("message").put("callback_query"))
            }.toString()

            connection.outputStream.use { os ->
                os.write(body.toByteArray(Charsets.UTF_8))
            }

            if (!isPollingTelegram || pollerGeneration != generation) return

            val responseCode = connection.responseCode
            if (responseCode == 200) {
                val responseText = connection.inputStream.bufferedReader().use { it.readText() }
                val json = JSONObject(responseText)
                if (json.optBoolean("ok", false)) {
                    val results = json.optJSONArray("result")
                    if (results != null && results.length() > 0) {
                        for (i in 0 until results.length()) {
                            val update = results.getJSONObject(i)
                            val updateId = update.optLong("update_id", 0)
                            if (updateId > lastUpdateId) {
                                lastUpdateId = updateId
                            }
                            val message = update.optJSONObject("message")
                            if (message != null) {
                                val text = message.optString("text", "")
                                val chat = message.optJSONObject("chat")
                                val chatId = chat?.optLong("id", 0)?.toString() ?: ""
                                val replyToMsgId = message.optJSONObject("reply_to_message")
                                    ?.optLong("message_id", 0L)
                                    ?.takeIf { it > 0L }
                                    ?.toString()
                                if (text.isNotEmpty() && chatId.isNotEmpty()) {
                                    onIncomingTelegramMessage(chatId, text, token, updateId, replyToMsgId)
                                }
                            }
                            val callbackQuery = update.optJSONObject("callback_query")
                            if (callbackQuery != null) {
                                val callbackId = callbackQuery.optString("id", "")
                                val data = callbackQuery.optString("data", "")
                                val cbMsg = callbackQuery.optJSONObject("message")
                                val cbChat = cbMsg?.optJSONObject("chat")
                                val cbFrom = callbackQuery.optJSONObject("from")
                                val cbChatId = (cbChat?.optLong("id", 0L)?.takeIf { it != 0L }
                                    ?: cbFrom?.optLong("id", 0L)
                                    ?: 0L).toString()
                                val cbMsgId = cbMsg?.optLong("message_id", 0L)?.toString() ?: ""
                                if (callbackId.isNotEmpty() && cbChatId != "0" && data.isNotEmpty()) {
                                    onIncomingTelegramCallback(callbackId, cbChatId, cbMsgId, data, token, updateId)
                                }
                            }
                        }
                    }
                }
            } else if (responseCode == 409) {
                Log.w(TAG, "Telegram 409 Conflict: waiting before retry...")
                Thread.sleep(3000)
            } else {
                Log.w(TAG, "Telegram getUpdates HTTP $responseCode")
                Thread.sleep(2000)
            }
        } catch (e: Exception) {
            if (isPollingTelegram && pollerGeneration == generation) {
                Log.w(TAG, "Network issue during Telegram polling: ${e.message}")
                Thread.sleep(2000)
            }
        } finally {
            if (activePollConnection === connection) {
                activePollConnection = null
            }
            connection?.disconnect()
        }
    }

    private fun onIncomingTelegramMessage(
        chatId: String,
        text: String,
        token: String,
        updateId: Long,
        replyToMessageId: String? = null
    ) {
        if (updateId > 0 && updateId <= lastDispatchedUpdateId) {
            Log.d(TAG, "Skipping duplicate updateId=$updateId")
            return
        }
        if (updateId > lastDispatchedUpdateId) {
            lastDispatchedUpdateId = updateId
            getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
                .edit()
                .putLong("last_dispatched_update_id", lastDispatchedUpdateId)
                .apply()
        }

        Log.d(TAG, "Incoming Telegram message (updateId=$updateId, replyTo=${replyToMessageId ?: "none"}): '$text' from chat $chatId")

        // Save last active chat ID in preferences
        getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .edit()
            .putString("flutter.telegram_last_chat_id", chatId)
            .apply()
        getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
            .edit()
            .putString("telegram_last_chat_id", chatId)
            .apply()

        // Handle emergency stop directly (/stop, /stop all, or natural-language stop commands)
        // Quote-replies (replyToMessageId != null) must reach Dart so replying "cancel" to a specific
        // HITL prompt cancels/resolves only that prompt instead of triggering global stop.
        val normalizedCmd = text.trim().lowercase()
        val slashCmd = normalizedCmd.split(Regex("\\s+")).firstOrNull()?.split("@")?.firstOrNull() ?: ""
        val isExplicitSlashStop = slashCmd == "/stop"
        val isStopAllCmd = normalizedCmd == "/stop all" ||
            normalizedCmd == "stop all" ||
            normalizedCmd == "clear queue"
        val isStopCurrentCmd = !isStopAllCmd && (
            isExplicitSlashStop ||
            normalizedCmd == "stop" ||
            normalizedCmd == "stop task" ||
            normalizedCmd == "stop current" ||
            normalizedCmd == "stop current task" ||
            normalizedCmd == "cancel" ||
            normalizedCmd == "cancel task" ||
            normalizedCmd == "abort" ||
            normalizedCmd == "abort task"
        )

        if ((replyToMessageId.isNullOrEmpty() || isExplicitSlashStop) && (isStopAllCmd || isStopCurrentCmd)) {
            Log.d(TAG, "Telegram stop requested (clearQueue=$isStopAllCmd): '$text'")
            if (!(MainActivity.isDartReady && MainActivity.channelSink != null)) {
                MainActivity.dispatchEmergencyStop(this, clearQueue = isStopAllCmd)
                AgentAccessibilityService.releaseKeepAwake("fgs_execution")
                sendTelegramMessageDirectly(
                    token,
                    chatId,
                    if (isStopAllCmd) {
                        "🛑 Emergency stop & clear-queue signal received."
                    } else {
                        "🛑 Emergency stop signal received."
                    }
                )
                return
            }
            val msgId = if (updateId > 0) "${updateId}_${chatId}" else "${System.currentTimeMillis()}_${chatId}"
            MainActivity.dispatchTelegramMessage(this, chatId, text, msgId, replyToMessageId)
            return
        }

        // Keep CPU & Wi-Fi active and ensure the persistent headless Dart engine is alive
        // so Persona routing & Telegram responses execute immediately even while locked/closed.
        isRunning = true
        acquireLocks()
        AgentEngineManager.ensureEngineRunningAsync(applicationContext)

        // Avoid flipping into execution mode / full-screen notification for quote-replies
        // answering an existing HITL prompt; TaskQueue resume handles execution mode when needed.
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        if (pm?.isInteractive == true && replyToMessageId.isNullOrEmpty()) {
            isExecutingRoutine = true
            AgentAccessibilityService.acquireKeepAwake("fgs_execution")
            val preview = if (text.length > 40) "${text.take(40)}..." else text
            val execNotification = buildExecutionNotification("Telegram: $preview")
            startForeground(NOTIFICATION_ID, execNotification)
        }

        // Dispatch via persistent queue/channel bridge with ACK guarantee
        val msgId = if (updateId > 0) "${updateId}_${chatId}" else "${System.currentTimeMillis()}_${chatId}"
        MainActivity.dispatchTelegramMessage(this, chatId, text, msgId, replyToMessageId)
    }

    private fun onIncomingTelegramCallback(
        callbackId: String,
        chatId: String,
        messageId: String,
        data: String,
        token: String,
        updateId: Long
    ) {
        if (updateId > 0 && updateId <= lastDispatchedUpdateId) {
            Log.d(TAG, "Skipping duplicate callback updateId=$updateId")
            return
        }
        if (updateId > lastDispatchedUpdateId) {
            lastDispatchedUpdateId = updateId
            getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
                .edit()
                .putLong("last_dispatched_update_id", lastDispatchedUpdateId)
                .apply()
        }

        Log.d(TAG, "Incoming Telegram callback (updateId=$updateId): data='$data' from chat $chatId")
        if (chatId.isNotEmpty()) {
            getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .edit()
                .putString("flutter.telegram_last_chat_id", chatId)
                .apply()
            getSharedPreferences("PrivateAgentPrefs", Context.MODE_PRIVATE)
                .edit()
                .putString("telegram_last_chat_id", chatId)
                .apply()
        }
        acquireLocks()
        AgentEngineManager.ensureEngineRunningAsync(applicationContext)
        answerCallbackQueryDirectly(token, callbackId)
        MainActivity.dispatchTelegramCallback(this, callbackId, chatId, messageId, data)
    }

    private fun answerCallbackQueryDirectly(token: String, callbackId: String) {
        if (token.isEmpty() || callbackId.isEmpty()) return
        Thread({
            var conn: HttpURLConnection? = null
            try {
                val url = URL("https://api.telegram.org/bot$token/answerCallbackQuery")
                conn = (url.openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 8000
                    readTimeout = 8000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json")
                }
                val body = JSONObject().apply {
                    put("callback_query_id", callbackId)
                }.toString()
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                conn.responseCode
            } catch (e: Exception) {
                Log.w(TAG, "Direct answerCallbackQuery failed: ${e.message}")
            } finally {
                conn?.disconnect()
            }
        }, "TelegramAnswerCallbackThread").start()
    }

    private fun sendTelegramMessageDirectly(token: String, chatId: String, text: String) {
        Thread({
            var conn: HttpURLConnection? = null
            try {
                val url = URL("https://api.telegram.org/bot$token/sendMessage")
                conn = (url.openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 15000
                    readTimeout = 15000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json")
                }
                val body = JSONObject().apply {
                    put("chat_id", chatId)
                    put("text", text)
                }.toString()
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                conn.responseCode
            } catch (e: Exception) {
                Log.e(TAG, "Failed to send direct telegram reply: ${e.message}")
            } finally {
                conn?.disconnect()
            }
        }, "TelegramSendDirectThread").start()
    }

    private fun buildListenerNotification(statusText: String): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPendingIntent = PendingIntent.getActivity(
            this,
            1001,
            openIntent,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
        )

        val stopIntent = Intent(this, MacroWakeReceiver::class.java).apply {
            action = "${packageName}.STOP_BACKGROUND_SERVICE"
        }
        val stopPendingIntent = PendingIntent.getBroadcast(
            this,
            1002,
            stopIntent,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("PrivateAgent Active")
            .setContentText(statusText)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(openPendingIntent)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop Service", stopPendingIntent)
            .build()
    }

    private fun buildExecutionNotification(routineTitle: String): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPendingIntent = PendingIntent.getActivity(
            this,
            1003,
            openIntent,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
        )

        val stopIntent = Intent(this, MacroWakeReceiver::class.java).apply {
            action = "${packageName}.STOP_ROUTINE"
        }
        val stopPendingIntent = PendingIntent.getBroadcast(
            this,
            NOTIFICATION_ID,
            stopIntent,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
        )

        return NotificationCompat.Builder(this, EXECUTION_CHANNEL_ID)
            .setContentTitle("PrivateAgent Loop Active")
            .setContentText(routineTitle)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentIntent(openPendingIntent)
            .setFullScreenIntent(openPendingIntent, true)
            .addAction(android.R.drawable.ic_media_pause, "Emergency Stop", stopPendingIntent)
            .build()
    }

    private fun createNotificationChannel() {
        ensureChannels(this)
    }
}
