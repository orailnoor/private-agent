package com.orailnoor.privateagent

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.app.KeyguardManager
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import android.graphics.PixelFormat
import android.graphics.Color
import android.view.Gravity
import android.view.WindowManager
import android.view.View
import android.widget.Button
import android.net.Uri

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.privateagent/accessibility"
    private val EVENT_CHANNEL = "com.privateagent/accessibility_events"
    private var eventSink: EventChannel.EventSink? = null
    private var overlayView: View? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        handleLockscreenFlags(keepAwake = hasPendingTriggers(this, intent))
        super.onCreate(savedInstanceState)
        currentActivity = this
        handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        currentActivity = this
        setIntent(intent)
        handleLockscreenFlags(keepAwake = hasPendingTriggers(this, intent))
        handleIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        currentActivity = this
        isActivityResumed = true
        MacroForegroundService.cancelWakeupNotification(applicationContext)
        if (hasPendingTriggers(this, intent)) {
            handleLockscreenFlags(keepAwake = true)
        } else if (!MacroForegroundService.isExecutingRoutine && !AgentAccessibilityService.hasKeepAwakeOwners()) {
            applyKeepScreenOn(false)
        }
    }

    override fun onPause() {
        isActivityResumed = false
        super.onPause()
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? {
        return AgentEngineManager.getOrCreateEngine(context.applicationContext)
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    private fun handleLockscreenFlags(keepAwake: Boolean = false) {
        if (keepAwake) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }
    }

    fun applyShowWhenLocked(enabled: Boolean) {
        runOnUiThread {
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O_MR1) {
                setShowWhenLocked(enabled)
            } else if (enabled) {
                @Suppress("DEPRECATION")
                window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
            } else {
                @Suppress("DEPRECATION")
                window.clearFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
            }
        }
    }

    fun applyKeepScreenOn(enabled: Boolean) {
        runOnUiThread {
            if (enabled) {
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
    }

    fun dismissKeyguardWithCallback(onComplete: (Boolean) -> Unit) {
        runOnUiThread {
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
                if (km == null || !km.isKeyguardLocked) {
                    onComplete(true)
                    return@runOnUiThread
                }
                var finished = false
                val handler = android.os.Handler(android.os.Looper.getMainLooper())
                val finishOnce = { success: Boolean ->
                    if (!finished) {
                        finished = true
                        handler.removeCallbacksAndMessages(null)
                        onComplete(success)
                    }
                }
                handler.postDelayed({ finishOnce(!km.isKeyguardLocked) }, 2500L)
                try {
                    km.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                        override fun onDismissSucceeded() {
                            android.util.Log.d("MainActivity", "Keyguard dismiss succeeded")
                            finishOnce(true)
                        }
                        override fun onDismissError() {
                            android.util.Log.e("MainActivity", "Keyguard dismiss error")
                            finishOnce(false)
                        }
                        override fun onDismissCancelled() {
                            android.util.Log.d("MainActivity", "Keyguard dismiss cancelled")
                            finishOnce(false)
                        }
                    })
                } catch (e: Exception) {
                    android.util.Log.e("MainActivity", "requestDismissKeyguard failed: ${e.message}")
                    finishOnce(false)
                }
            } else {
                onComplete(true)
            }
        }
    }

    // Let FlutterActivity forward back button / gesture events to Flutter's Navigator & PopScope.
    // Root screens (HomeScreen, OnboardingScreen) handle minimizing via moveTaskToBack.

    private fun handleIntent(intent: Intent?) {
        val routineId = intent?.getStringExtra("trigger_routine_id")
        if (!routineId.isNullOrEmpty()) {
            intent?.removeExtra("trigger_routine_id")
            deliverOrQueueRoutine(routineId)
        }

        val tgText = intent?.getStringExtra("telegram_text")
        val tgChatId = intent?.getStringExtra("telegram_chat_id")
        val tgMsgId = intent?.getStringExtra("telegram_msg_id") ?: ""
        val tgReplyToMsgId = intent?.getStringExtra("telegram_reply_to_msg_id") ?: ""
        if (!tgText.isNullOrEmpty() && !tgChatId.isNullOrEmpty()) {
            intent?.removeExtra("telegram_text")
            deliverOrQueueTelegram(tgChatId, tgText, tgMsgId, tgReplyToMsgId)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        currentActivity = this

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    AgentAccessibilityService.eventListener = { eventMap ->
                        runOnUiThread {
                            eventSink?.success(eventMap)
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    AgentAccessibilityService.eventListener = null
                }
            }
        )

        registerAccessibilityChannelIfNeeded(flutterEngine, applicationContext)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        if (activeEngine == flutterEngine && AgentEngineManager.cachedEngine !== flutterEngine) {
            isDartReady = false
            channelSink = null
            activeEngine = null
        }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        if (currentActivity == this) {
            currentActivity = null
        }
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == SAF_TREE_REQUEST_CODE) {
            val safResult = pendingSafTreeResult
            pendingSafTreeResult = null
            if (resultCode == RESULT_OK && data?.data != null) {
                try {
                    val info = NativeFileStorageHelper.addSafTreeUri(applicationContext, data.data!!)
                    safResult?.success(info)
                } catch (e: Exception) {
                    safResult?.error("SAF_ERROR", e.message, null)
                }
            } else {
                safResult?.success(null)
            }
        } else if (requestCode == FILE_PICKER_REQUEST_CODE) {
            val pickerResult = pendingFilePickerResult
            pendingFilePickerResult = null
            if (resultCode == RESULT_OK && data?.data != null) {
                try {
                    contentResolver.openInputStream(data.data!!)?.use { inputStream ->
                        val content = inputStream.bufferedReader().use { it.readText() }
                        pickerResult?.success(content)
                    } ?: run {
                        pickerResult?.error("READ_ERROR", "Could not open selected file", null)
                    }
                } catch (e: Exception) {
                    pickerResult?.error("READ_ERROR", e.message, null)
                }
            } else {
                pickerResult?.success(null)
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST_CODE) {
            val permResult = pendingPermissionResult
            pendingPermissionResult = null
            if (permResult != null) {
                val map = mutableMapOf<String, Boolean>()
                for (i in permissions.indices) {
                    val granted = i < grantResults.size &&
                        grantResults[i] == PackageManager.PERMISSION_GRANTED
                    map[permissions[i]] = granted
                }
                permResult.success(map)
            }
        }
    }

    companion object {
        var channelSink: MethodChannel? = null
        var currentActivity: MainActivity? = null
        var pendingFilePickerResult: MethodChannel.Result? = null
        var pendingSafTreeResult: MethodChannel.Result? = null
        var pendingPermissionResult: MethodChannel.Result? = null
        @Volatile
        var isActivityResumed: Boolean = false
        @Volatile
        var isDartReady: Boolean = false
        @Volatile
        var pendingStopRequested: Boolean = false
        @Volatile
        var pendingStopClearQueue: Boolean = false
        private var activeEngine: FlutterEngine? = null
        private val pendingRoutineTriggers = java.util.Collections.synchronizedList(mutableListOf<Map<String, String>>())
        private val pendingTriggerEvents = java.util.Collections.synchronizedList(mutableListOf<Map<String, Any?>>())
        private val pendingTelegramMessages = java.util.Collections.synchronizedList(mutableListOf<Map<String, String>>())
        private val seenTelegramMsgIds = java.util.Collections.synchronizedSet(mutableSetOf<String>())
        private val pendingTelegramCallbacks = java.util.Collections.synchronizedList(mutableListOf<Map<String, String>>())
        private val seenTelegramCallbackIds = java.util.Collections.synchronizedSet(mutableSetOf<String>())
        private const val PREFS_NAME = "PrivateAgentPrefs"
        private const val KEY_TELEGRAM_QUEUE = "pending_telegram_queue"
        private const val KEY_TELEGRAM_CB_QUEUE = "pending_telegram_cb_queue"
        private const val KEY_ROUTINE_QUEUE = "pending_routine_queue"
        private const val KEY_TRIGGER_EVENT_QUEUE = "pending_trigger_events"
        const val FILE_PICKER_REQUEST_CODE = 4123
        const val PERMISSION_REQUEST_CODE = 4124
        const val SAF_TREE_REQUEST_CODE = 4125

        fun hasPendingTriggers(context: android.content.Context, intent: Intent?): Boolean {
            loadPersistedQueues(context)
            val hasIntentTrigger = !(intent?.getStringExtra("telegram_text").isNullOrEmpty()) ||
                !(intent?.getStringExtra("trigger_routine_id").isNullOrEmpty())
            return hasIntentTrigger ||
                synchronized(pendingTelegramMessages) { pendingTelegramMessages.isNotEmpty() } ||
                synchronized(pendingTelegramCallbacks) { pendingTelegramCallbacks.isNotEmpty() } ||
                synchronized(pendingRoutineTriggers) { pendingRoutineTriggers.isNotEmpty() } ||
                synchronized(pendingTriggerEvents) { pendingTriggerEvents.isNotEmpty() }
        }

        private fun persistTelegramQueue(context: android.content.Context) {
            try {
                val arr = org.json.JSONArray()
                synchronized(pendingTelegramMessages) {
                    for (m in pendingTelegramMessages) {
                        val obj = org.json.JSONObject().apply {
                            put("chatId", m["chatId"] ?: "")
                            put("text", m["text"] ?: "")
                            put("messageId", m["messageId"] ?: "")
                            val replyTo = m["replyToMessageId"] ?: ""
                            if (replyTo.isNotEmpty()) put("replyToMessageId", replyTo)
                        }
                        arr.put(obj)
                    }
                }
                context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_TELEGRAM_QUEUE, arr.toString())
                    .commit()
            } catch (e: Exception) {
                android.util.Log.e("MainActivity", "Failed to persist telegram queue: ${e.message}")
            }
        }

        private fun persistTelegramCallbackQueue(context: android.content.Context) {
            try {
                val arr = org.json.JSONArray()
                synchronized(pendingTelegramCallbacks) {
                    for (cb in pendingTelegramCallbacks) {
                        val obj = org.json.JSONObject().apply {
                            put("callbackId", cb["callbackId"] ?: "")
                            put("chatId", cb["chatId"] ?: "")
                            put("messageId", cb["messageId"] ?: "")
                            put("data", cb["data"] ?: "")
                        }
                        arr.put(obj)
                    }
                }
                context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_TELEGRAM_CB_QUEUE, arr.toString())
                    .commit()
            } catch (e: Exception) {
                android.util.Log.e("MainActivity", "Failed to persist telegram callback queue: ${e.message}")
            }
        }

        private fun persistRoutineQueue(context: android.content.Context) {
            try {
                val arr = org.json.JSONArray()
                synchronized(pendingRoutineTriggers) {
                    for (item in pendingRoutineTriggers) {
                        val obj = org.json.JSONObject().apply {
                            put("routine_id", item["routine_id"] ?: "")
                            val tType = item["trigger_type"] ?: ""
                            if (tType.isNotEmpty()) put("trigger_type", tType)
                            val pJson = item["trigger_payload_json"] ?: ""
                            if (pJson.isNotEmpty()) put("trigger_payload_json", pJson)
                        }
                        arr.put(obj)
                    }
                }
                context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_ROUTINE_QUEUE, arr.toString())
                    .commit()
            } catch (e: Exception) {
                android.util.Log.e("MainActivity", "Failed to persist routine queue: ${e.message}")
            }
        }

        private fun persistTriggerEventQueue(context: android.content.Context) {
            try {
                val arr = org.json.JSONArray()
                synchronized(pendingTriggerEvents) {
                    for (evt in pendingTriggerEvents) {
                        val payloadObj = org.json.JSONObject()
                        (evt["payload"] as? Map<*, *>)?.forEach { (k, v) ->
                            if (k != null && v != null) {
                                payloadObj.put(k.toString(), v)
                            }
                        }
                        val obj = org.json.JSONObject().apply {
                            put("event_id", evt["event_id"]?.toString() ?: "")
                            put("trigger_type", evt["trigger_type"]?.toString() ?: "")
                            put("received_at", evt["received_at"]?.toString() ?: "")
                            put("payload", payloadObj)
                        }
                        arr.put(obj)
                    }
                }
                context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_TRIGGER_EVENT_QUEUE, arr.toString())
                    .commit()
            } catch (e: Exception) {
                android.util.Log.e("MainActivity", "Failed to persist trigger event queue: ${e.message}")
            }
        }

        private fun loadPersistedQueues(context: android.content.Context) {
            try {
                val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val tgJson = prefs.getString(KEY_TELEGRAM_QUEUE, null)
                if (!tgJson.isNullOrEmpty()) {
                    val arr = org.json.JSONArray(tgJson)
                    synchronized(pendingTelegramMessages) {
                        for (i in 0 until arr.length()) {
                            val obj = arr.optJSONObject(i) ?: continue
                            val cId = obj.optString("chatId", "")
                            val txt = obj.optString("text", "")
                            val mId = obj.optString("messageId", "")
                            val replyTo = obj.optString("replyToMessageId", "")
                            if (cId.isNotEmpty() && txt.isNotEmpty()) {
                                val exists = pendingTelegramMessages.any { it["messageId"] == mId && mId.isNotEmpty() }
                                if (!exists && (mId.isEmpty() || !seenTelegramMsgIds.contains(mId))) {
                                    pendingTelegramMessages.add(
                                        buildMap {
                                            put("chatId", cId)
                                            put("text", txt)
                                            put("messageId", mId)
                                            if (replyTo.isNotEmpty()) put("replyToMessageId", replyTo)
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
                val rJson = prefs.getString(KEY_ROUTINE_QUEUE, null)
                if (!rJson.isNullOrEmpty()) {
                    val arr = org.json.JSONArray(rJson)
                    synchronized(pendingRoutineTriggers) {
                        for (i in 0 until arr.length()) {
                            val obj = arr.optJSONObject(i)
                            if (obj != null) {
                                val id = obj.optString("routine_id", "")
                                val tType = obj.optString("trigger_type", "")
                                val pJson = obj.optString("trigger_payload_json", "")
                                if (id.isNotEmpty()) {
                                    val exists = pendingRoutineTriggers.any {
                                        it["routine_id"] == id &&
                                            (it["trigger_type"] ?: "") == tType &&
                                            (it["trigger_payload_json"] ?: "") == pJson
                                    }
                                    if (!exists) {
                                        pendingRoutineTriggers.add(
                                            buildMap<String, String> {
                                                put("routine_id", id)
                                                if (tType.isNotEmpty()) put("trigger_type", tType)
                                                if (pJson.isNotEmpty()) put("trigger_payload_json", pJson)
                                            }
                                        )
                                    }
                                }
                            } else {
                                val id = arr.optString(i, "")
                                if (id.isNotEmpty() && pendingRoutineTriggers.none { it["routine_id"] == id }) {
                                    pendingRoutineTriggers.add(mapOf("routine_id" to id))
                                }
                            }
                        }
                    }
                }
                val evtJson = prefs.getString(KEY_TRIGGER_EVENT_QUEUE, null)
                if (!evtJson.isNullOrEmpty()) {
                    val arr = org.json.JSONArray(evtJson)
                    synchronized(pendingTriggerEvents) {
                        for (i in 0 until arr.length()) {
                            val obj = arr.optJSONObject(i) ?: continue
                            val eventId = obj.optString("event_id", "")
                            val triggerType = obj.optString("trigger_type", "")
                            val receivedAt = obj.optString("received_at", "")
                            val payloadObj = obj.optJSONObject("payload")
                            val payloadMap = TriggerIndexPrefs.jsonObjectToMap(payloadObj)
                            if (triggerType.isNotEmpty()) {
                                val exists = eventId.isNotEmpty() &&
                                    pendingTriggerEvents.any { it["event_id"] == eventId }
                                if (!exists) {
                                    pendingTriggerEvents.add(
                                        mapOf(
                                            "event_id" to eventId,
                                            "trigger_type" to triggerType,
                                            "received_at" to receivedAt,
                                            "payload" to payloadMap
                                        )
                                    )
                                }
                            }
                        }
                    }
                }
                val cbJson = prefs.getString(KEY_TELEGRAM_CB_QUEUE, null)
                if (!cbJson.isNullOrEmpty()) {
                    val arr = org.json.JSONArray(cbJson)
                    synchronized(pendingTelegramCallbacks) {
                        for (i in 0 until arr.length()) {
                            val obj = arr.optJSONObject(i) ?: continue
                            val cbId = obj.optString("callbackId", "")
                            val cId = obj.optString("chatId", "")
                            val mId = obj.optString("messageId", "")
                            val data = obj.optString("data", "")
                            if (cbId.isNotEmpty() && cId.isNotEmpty() && data.isNotEmpty()) {
                                val exists = pendingTelegramCallbacks.any { it["callbackId"] == cbId }
                                if (!exists && !seenTelegramCallbackIds.contains(cbId)) {
                                    pendingTelegramCallbacks.add(
                                        mapOf(
                                            "callbackId" to cbId,
                                            "chatId" to cId,
                                            "messageId" to mId,
                                            "data" to data
                                        )
                                    )
                                }
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                android.util.Log.e("MainActivity", "Failed to load persisted queues: ${e.message}")
            }
        }

        private fun removePendingTelegramCallback(context: android.content.Context, callbackId: String) {
            synchronized(pendingTelegramCallbacks) {
                if (callbackId.isNotEmpty()) {
                    pendingTelegramCallbacks.removeAll { it["callbackId"] == callbackId }
                } else if (pendingTelegramCallbacks.isNotEmpty()) {
                    pendingTelegramCallbacks.removeAt(0)
                }
            }
            persistTelegramCallbackQueue(context)
        }

        private fun removePendingTelegramMessage(context: android.content.Context, messageId: String) {
            synchronized(pendingTelegramMessages) {
                if (messageId.isNotEmpty()) {
                    pendingTelegramMessages.removeAll { it["messageId"] == messageId }
                } else if (pendingTelegramMessages.isNotEmpty()) {
                    pendingTelegramMessages.removeAt(0)
                }
            }
            persistTelegramQueue(context)
        }

        private fun removePendingRoutineTrigger(
            context: android.content.Context,
            routineId: String,
            triggerType: String? = null,
            triggerPayloadJson: String? = null
        ) {
            synchronized(pendingRoutineTriggers) {
                val idx = pendingRoutineTriggers.indexOfFirst {
                    it["routine_id"] == routineId &&
                        (it["trigger_type"] ?: "") == (triggerType ?: "") &&
                        (it["trigger_payload_json"] ?: "") == (triggerPayloadJson ?: "")
                }
                if (idx >= 0) {
                    pendingRoutineTriggers.removeAt(idx)
                }
            }
            persistRoutineQueue(context)
        }

        private fun removePendingTriggerEvent(context: android.content.Context, eventId: String) {
            synchronized(pendingTriggerEvents) {
                if (eventId.isNotEmpty()) {
                    pendingTriggerEvents.removeAll { it["event_id"] == eventId }
                } else if (pendingTriggerEvents.isNotEmpty()) {
                    pendingTriggerEvents.removeAt(0)
                }
            }
            persistTriggerEventQueue(context)
        }

        fun dispatchTelegramMessage(
            context: android.content.Context,
            chatId: String,
            text: String,
            messageId: String,
            replyToMessageId: String? = null
        ) {
            val appCtx = context.applicationContext
            val msgMap = buildMap<String, String> {
                put("chatId", chatId)
                put("text", text)
                put("messageId", messageId)
                if (!replyToMessageId.isNullOrEmpty()) {
                    put("replyToMessageId", replyToMessageId)
                }
            }
            val alreadySeen = if (messageId.isNotEmpty()) !seenTelegramMsgIds.add(messageId) else false
            if (alreadySeen) {
                android.util.Log.d("MainActivity", "Skipping duplicate Telegram messageId=$messageId")
                return
            }

            // Always persist BEFORE attempting live push so freeze/kill can never lose the trigger
            synchronized(pendingTelegramMessages) {
                pendingTelegramMessages.add(msgMap)
            }
            persistTelegramQueue(appCtx)

            AgentEngineManager.ensureEngineRunningAsync(appCtx)

            if (isDartReady && channelSink != null) {
                android.util.Log.d("MainActivity", "Dart ready; pushing onTelegramMessageReceived headlessly with ACK")
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (isDartReady && channelSink != null) {
                        channelSink?.invokeMethod("onTelegramMessageReceived", msgMap, object : MethodChannel.Result {
                            override fun success(res: Any?) {
                                removePendingTelegramMessage(appCtx, messageId)
                            }
                            override fun error(code: String, msg: String?, details: Any?) {
                                android.util.Log.w("MainActivity", "Dart ACK error for telegram $messageId: $msg; kept in persisted queue")
                            }
                            override fun notImplemented() {
                                android.util.Log.w("MainActivity", "Dart handler notImplemented for telegram $messageId; kept in persisted queue")
                            }
                        })
                    }
                }
            } else {
                android.util.Log.d("MainActivity", "Booting persistent Dart engine for headless Telegram message $messageId")
            }
        }

        fun dispatchTelegramCallback(
            context: android.content.Context,
            callbackId: String,
            chatId: String,
            messageId: String,
            data: String
        ) {
            val appCtx = context.applicationContext
            if (callbackId.isNotEmpty() && !seenTelegramCallbackIds.add(callbackId)) {
                return
            }
            val cbMap = mapOf(
                "callbackId" to callbackId,
                "chatId" to chatId,
                "messageId" to messageId,
                "data" to data
            )
            synchronized(pendingTelegramCallbacks) {
                pendingTelegramCallbacks.add(cbMap)
            }
            persistTelegramCallbackQueue(appCtx)

            AgentEngineManager.ensureEngineRunningAsync(appCtx)

            if (isDartReady && channelSink != null) {
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (isDartReady && channelSink != null) {
                        channelSink?.invokeMethod("onTelegramCallbackReceived", cbMap, object : MethodChannel.Result {
                            override fun success(res: Any?) {
                                removePendingTelegramCallback(appCtx, callbackId)
                            }
                            override fun error(code: String, msg: String?, details: Any?) {
                                android.util.Log.w("MainActivity", "Dart ACK error for callback $callbackId: $msg")
                            }
                            override fun notImplemented() {
                                android.util.Log.w("MainActivity", "Dart handler notImplemented for callback $callbackId")
                            }
                        })
                    }
                }
            } else {
                android.util.Log.d("MainActivity", "Booting persistent Dart engine for headless callback $callbackId")
            }
        }

        fun dispatchEmergencyStop(context: android.content.Context, clearQueue: Boolean = false) {
            val appCtx = context.applicationContext
            MacroWakeReceiver.releaseWakeLock()
            MacroWakeReceiver.onRoutineStopCallback?.invoke()

            val sink = channelSink
            if (isDartReady && sink != null) {
                pendingStopRequested = false
                pendingStopClearQueue = false
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    sink.invokeMethod(
                        "onRoutineStopped",
                        mapOf("clearQueue" to clearQueue),
                        object : MethodChannel.Result {
                            override fun success(res: Any?) {
                                android.util.Log.d("MainActivity", "Emergency stop acknowledged by Dart (clearQueue=$clearQueue)")
                            }
                            override fun error(code: String, msg: String?, details: Any?) {
                                android.util.Log.w("MainActivity", "Emergency stop Dart error: $msg; queueing fallback")
                                pendingStopRequested = true
                                pendingStopClearQueue = pendingStopClearQueue || clearQueue
                                AgentAccessibilityService.clearAllKeepAwake()
                                MacroForegroundService.startListener(appCtx)
                            }
                            override fun notImplemented() {
                                android.util.Log.w("MainActivity", "Emergency stop notImplemented in Dart; clearing native execution mode")
                                pendingStopRequested = true
                                pendingStopClearQueue = pendingStopClearQueue || clearQueue
                                AgentAccessibilityService.clearAllKeepAwake()
                                MacroForegroundService.startListener(appCtx)
                            }
                        }
                    )
                }
            } else {
                android.util.Log.d("MainActivity", "Dart channel unavailable; recording pending emergency stop and releasing native locks")
                pendingStopRequested = true
                pendingStopClearQueue = pendingStopClearQueue || clearQueue
                AgentAccessibilityService.clearAllKeepAwake()
                MacroForegroundService.startListener(appCtx)
            }
        }

        fun dispatchRoutineTrigger(
            context: android.content.Context,
            routineId: String,
            triggerType: String? = null,
            triggerPayloadJson: String? = null
        ) {
            val appCtx = context.applicationContext
            val entry = buildMap<String, String> {
                put("routine_id", routineId)
                if (!triggerType.isNullOrEmpty()) put("trigger_type", triggerType)
                if (!triggerPayloadJson.isNullOrEmpty()) put("trigger_payload_json", triggerPayloadJson)
            }
            synchronized(pendingRoutineTriggers) {
                val exists = pendingRoutineTriggers.any {
                    it["routine_id"] == routineId &&
                        (it["trigger_type"] ?: "") == (triggerType ?: "") &&
                        (it["trigger_payload_json"] ?: "") == (triggerPayloadJson ?: "")
                }
                if (!exists) {
                    pendingRoutineTriggers.add(entry)
                }
            }
            persistRoutineQueue(appCtx)

            AgentEngineManager.ensureEngineRunningAsync(appCtx)

            if (isDartReady && channelSink != null) {
                android.util.Log.d("MainActivity", "Dart ready; pushing onRoutineTriggered headlessly with ACK")
                currentActivity?.applyKeepScreenOn(true)
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (isDartReady && channelSink != null) {
                        channelSink?.invokeMethod("onRoutineTriggered", entry, object : MethodChannel.Result {
                            override fun success(res: Any?) {
                                removePendingRoutineTrigger(appCtx, routineId, triggerType, triggerPayloadJson)
                            }
                            override fun error(code: String, msg: String?, details: Any?) {
                                android.util.Log.w("MainActivity", "Dart ACK error for routine $routineId: $msg")
                            }
                            override fun notImplemented() {
                                android.util.Log.w("MainActivity", "Dart handler notImplemented for routine $routineId")
                            }
                        })
                    }
                }
            } else {
                android.util.Log.d("MainActivity", "Booting persistent Dart engine for persisted routine $routineId")
            }
        }

        fun dispatchTriggerEvent(
            context: android.content.Context,
            triggerType: String,
            payload: Map<String, Any?>
        ) {
            if (triggerType.isEmpty()) return
            val appCtx = context.applicationContext
            val eventId = "evt_${triggerType}_${System.currentTimeMillis()}_${java.util.UUID.randomUUID().toString().take(8)}"
            val eventMap = mapOf<String, Any?>(
                "event_id" to eventId,
                "trigger_type" to triggerType,
                "received_at" to TriggerIndexPrefs.isoNow(),
                "payload" to payload
            )

            synchronized(pendingTriggerEvents) {
                pendingTriggerEvents.add(eventMap)
                while (pendingTriggerEvents.size > 50) {
                    pendingTriggerEvents.removeAt(0)
                }
            }
            persistTriggerEventQueue(appCtx)

            AgentEngineManager.ensureEngineRunningAsync(appCtx)

            if (isDartReady && channelSink != null) {
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (isDartReady && channelSink != null) {
                        channelSink?.invokeMethod("onTriggerEvent", eventMap, object : MethodChannel.Result {
                            override fun success(res: Any?) {
                                removePendingTriggerEvent(appCtx, eventId)
                            }
                            override fun error(code: String, msg: String?, details: Any?) {
                                android.util.Log.w("MainActivity", "Dart ACK error for trigger event $eventId: $msg")
                            }
                            override fun notImplemented() {
                                android.util.Log.w("MainActivity", "Dart handler notImplemented for trigger event $eventId")
                            }
                        })
                    }
                }
            } else {
                android.util.Log.d("MainActivity", "Booting persistent Dart engine for trigger event $triggerType ($eventId)")
            }
        }

        private fun deliverOrQueueRoutine(routineId: String) {
            val appCtx = currentActivity?.applicationContext ?: return
            dispatchRoutineTrigger(appCtx, routineId)
        }

        private fun deliverOrQueueTelegram(
            chatId: String,
            text: String,
            messageId: String,
            replyToMessageId: String? = null
        ) {
            if (messageId.isNotEmpty() && !seenTelegramMsgIds.add(messageId)) {
                return
            }
            val msgMap = buildMap<String, String> {
                put("chatId", chatId)
                put("text", text)
                put("messageId", messageId)
                if (!replyToMessageId.isNullOrEmpty()) {
                    put("replyToMessageId", replyToMessageId)
                }
            }
            val appCtx = currentActivity?.applicationContext
            if (appCtx != null) {
                synchronized(pendingTelegramMessages) {
                    pendingTelegramMessages.add(msgMap)
                }
                persistTelegramQueue(appCtx)
            }
            if (isDartReady && channelSink != null && appCtx != null) {
                channelSink?.invokeMethod("onTelegramMessageReceived", msgMap, object : MethodChannel.Result {
                    override fun success(res: Any?) {
                        removePendingTelegramMessage(appCtx, messageId)
                    }
                    override fun error(code: String, msg: String?, details: Any?) {}
                    override fun notImplemented() {}
                })
            }
        }

        fun registerAccessibilityChannelIfNeeded(flutterEngine: FlutterEngine, context: android.content.Context) {
            if (activeEngine === flutterEngine && channelSink != null) {
                return
            }
            registerAccessibilityChannel(flutterEngine, context.applicationContext)
        }

        fun registerAccessibilityChannel(flutterEngine: FlutterEngine, context: android.content.Context) {
            val appCtx = context.applicationContext
            val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.privateagent/accessibility")
            val sameEngine = (activeEngine === flutterEngine)
            channelSink = channel
            activeEngine = flutterEngine
            if (!sameEngine) {
                isDartReady = false
            }

            channel.setMethodCallHandler { call, result ->
                    android.util.Log.d("PrivateAgentKotlin", "Received method call: ${call.method}")
                    when (call.method) {
                        "ping" -> result.success(true)

                        "logToNative" -> {
                            val msg = call.argument<String>("message") ?: ""
                            android.util.Log.d("PrivateAgentDart", msg)
                            result.success(true)
                        }

                        "isServiceRunning" -> {
                            result.success(AgentAccessibilityService.isRunning())
                        }

                        "checkOverlayPermission" -> {
                            result.success(Settings.canDrawOverlays(context))
                        }

                        "requestOverlayPermission" -> {
                            val intent = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${context.packageName}"))
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            context.startActivity(intent)
                            result.success(true)
                        }

                        "showMacroOverlay" -> {
                            // Macro overlay requires an Activity context, so we just ignore or return error if called from background
                            result.error("NOT_SUPPORTED", "Macro overlay not supported from background", null)
                        }

                        "hideMacroOverlay" -> {
                            result.success(true)
                        }

                        "openAccessibilitySettings" -> {
                            val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            context.startActivity(intent)
                            result.success(true)
                        }

                        "dumpScreen" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                val nodes = service.dumpScreen()
                                result.success(nodes)
                            }
                        }

                        "takeScreenshot" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
                                    service.takeScreenshot { base64 ->
                                        if (base64 != null) {
                                            result.success(base64)
                                        } else {
                                            result.error("SCREENSHOT_FAILED", "Failed to capture screenshot", null)
                                        }
                                    }
                                } else {
                                    result.error("UNSUPPORTED_VERSION", "Screenshot requires Android 11 (API 30) or higher", null)
                                }
                            }
                        }

                        "clickByText" -> {
                            val text = call.argument<String>("text") ?: ""
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.clickByText(text))
                            }
                        }

                        "clickAt" -> {
                            val x = call.argument<Double>("x")?.toFloat() ?: 0f
                            val y = call.argument<Double>("y")?.toFloat() ?: 0f
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.clickAtCoordinates(x, y))
                            }
                        }

                        "typeText" -> {
                            val text = call.argument<String>("text") ?: ""
                            val hint = call.argument<String>("fieldHint")
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.typeText(text, hint))
                            }
                        }

                        "pressEnter" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.pressEnter())
                            }
                        }

                        "scroll" -> {
                            val direction = call.argument<String>("direction") ?: "down"
                            val target = call.argument<String>("target")
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.scroll(direction, target))
                            }
                        }

                        "showToast" -> {
                            val message = call.argument<String>("message") ?: ""
                            android.widget.Toast.makeText(context, message, android.widget.Toast.LENGTH_SHORT).show()
                            result.success(true)
                        }

                        "swipe" -> {
                            val startX = call.argument<Double>("startX")?.toFloat() ?: 0f
                            val startY = call.argument<Double>("startY")?.toFloat() ?: 0f
                            val endX = call.argument<Double>("endX")?.toFloat() ?: 0f
                            val endY = call.argument<Double>("endY")?.toFloat() ?: 0f
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.swipe(startX, startY, endX, endY))
                            }
                        }

                        "pressBack" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.pressBack())
                            }
                        }

                        "pressHome" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.pressHome())
                            }
                        }

                        "openNotifications" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.openNotifications())
                            }
                        }

                        "getCurrentPackage" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.getCurrentPackage())
                            }
                        }

                        "scheduleRoutineAlarm" -> {
                            val routineId = call.argument<String>("routineId") ?: ""
                            val delaySeconds = (call.argument<Number>("delaySeconds")?.toLong()) ?: 1800L
                            val triggerId = call.argument<String>("triggerId")
                            val triggerType = call.argument<String>("triggerType")
                            val triggerPayloadJson = call.argument<String>("triggerPayloadJson")
                            MacroAlarmScheduler.scheduleRoutineAlarm(
                                context = context,
                                routineId = routineId,
                                delaySeconds = delaySeconds,
                                triggerId = triggerId,
                                triggerType = triggerType,
                                triggerPayloadJson = triggerPayloadJson
                            )
                            result.success(true)
                        }

                        "cancelRoutineAlarm" -> {
                            val routineId = call.argument<String>("routineId") ?: ""
                            val triggerId = call.argument<String>("triggerId")
                            MacroAlarmScheduler.cancelRoutineAlarm(context, routineId, triggerId)
                            result.success(true)
                        }

                        "startRoutineForegroundService" -> {
                            val title = call.argument<String>("title") ?: "Running Routine"
                            MacroForegroundService.start(context, title)
                            result.success(true)
                        }

                        "stopRoutineForegroundService" -> {
                            val returnToListener = call.argument<Boolean>("returnToListener") ?: true
                            MacroForegroundService.endExecutionModeSync(appCtx)
                            if (returnToListener) {
                                MacroForegroundService.startListener(context)
                            } else {
                                MacroForegroundService.stop(context)
                            }
                            result.success(true)
                        }

                        "startBackgroundService" -> {
                            val status = call.argument<String>("status") ?: "Listening for Telegram commands & scheduled routines"
                            val botToken = call.argument<String>("botToken")
                            val telegramEnabled = call.argument<Boolean>("telegramEnabled") ?: false
                            MacroForegroundService.startListener(context, status, botToken, telegramEnabled)
                            result.success(true)
                        }

                        "stopBackgroundService" -> {
                            MacroForegroundService.stop(context)
                            MacroWakeReceiver.releaseWakeLock()
                            result.success(true)
                        }

                        "isBackgroundServiceRunning" -> {
                            result.success(MacroForegroundService.isRunning)
                        }

                        "requestIgnoreBatteryOptimizations" -> {
                            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M) {
                                try {
                                    val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                        data = Uri.parse("package:${context.packageName}")
                                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    }
                                    context.startActivity(intent)
                                    result.success(true)
                                } catch (e: Exception) {
                                    android.util.Log.e("MainActivity", "Failed to open battery optimization settings: ${e.message}")
                                    result.error("BATTERY_OPTI_ERROR", e.message, null)
                                }
                            } else {
                                result.success(true)
                            }
                        }

                        "isIgnoringBatteryOptimizations" -> {
                            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M) {
                                val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                                result.success(pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false)
                            } else {
                                result.success(true)
                            }
                        }

                        "markDartReady" -> {
                            isDartReady = true
                            android.util.Log.d("MainActivity", "Dart handler marked ready")
                            result.success(true)
                        }

                        "consumePendingStop" -> {
                            val requested = pendingStopRequested
                            val clearQueue = pendingStopClearQueue
                            pendingStopRequested = false
                            pendingStopClearQueue = false
                            result.success(
                                mapOf(
                                    "requested" to requested,
                                    "clearQueue" to clearQueue
                                )
                            )
                        }

                        "getPendingRoutine" -> {
                            loadPersistedQueues(context)
                            val rId = synchronized(pendingRoutineTriggers) {
                                if (pendingRoutineTriggers.isNotEmpty()) pendingRoutineTriggers.removeAt(0)["routine_id"] else null
                            }
                            persistRoutineQueue(context)
                            result.success(rId)
                        }

                        "getPendingRoutines" -> {
                            loadPersistedQueues(context)
                            val list = synchronized(pendingRoutineTriggers) {
                                val copy = pendingRoutineTriggers.mapNotNull { it["routine_id"] }
                                pendingRoutineTriggers.clear()
                                copy
                            }
                            persistRoutineQueue(context)
                            result.success(list)
                        }

                        "getPendingRoutineTriggers" -> {
                            loadPersistedQueues(context)
                            val list = synchronized(pendingRoutineTriggers) {
                                val copy = pendingRoutineTriggers.toList()
                                pendingRoutineTriggers.clear()
                                copy
                            }
                            persistRoutineQueue(context)
                            result.success(list)
                        }

                        "getPendingTriggerEvents" -> {
                            loadPersistedQueues(context)
                            val list = synchronized(pendingTriggerEvents) {
                                val copy = pendingTriggerEvents.toList()
                                pendingTriggerEvents.clear()
                                copy
                            }
                            persistTriggerEventQueue(context)
                            result.success(list)
                        }

                        "syncTriggerIndex" -> {
                            val index = call.argument<Map<*, *>>("index")
                            if (index != null) {
                                TriggerIndexPrefs.saveIndex(appCtx, index)
                            }
                            result.success(true)
                        }

                        "isNotificationAccessEnabled" -> {
                            result.success(AgentNotificationListenerService.isEnabled(appCtx))
                        }

                        "openNotificationAccessSettings" -> {
                            try {
                                val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                context.startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("NOTIF_SETTINGS_ERROR", e.message, null)
                            }
                        }

                        "checkNativePermissions" -> {
                            val perms = call.argument<List<*>>("permissions")?.mapNotNull { it?.toString() } ?: emptyList()
                            val statusMap = mutableMapOf<String, Boolean>()
                            for (p in perms) {
                                statusMap[p] = ContextCompat.checkSelfPermission(appCtx, p) == PackageManager.PERMISSION_GRANTED
                            }
                            result.success(statusMap)
                        }

                        "requestNativePermissions" -> {
                            val perms = call.argument<List<*>>("permissions")?.mapNotNull { it?.toString() } ?: emptyList()
                            val act = currentActivity
                            if (perms.isEmpty()) {
                                result.success(emptyMap<String, Boolean>())
                            } else if (act == null) {
                                val statusMap = perms.associateWith { p ->
                                    ContextCompat.checkSelfPermission(appCtx, p) == PackageManager.PERMISSION_GRANTED
                                }
                                result.success(statusMap)
                            } else {
                                pendingPermissionResult?.error("CANCELLED", "Superseded by newer permission request", null)
                                pendingPermissionResult = result
                                ActivityCompat.requestPermissions(act, perms.toTypedArray(), PERMISSION_REQUEST_CODE)
                            }
                        }

                        "getPendingTelegramMessage" -> {
                            loadPersistedQueues(context)
                            val msg = synchronized(pendingTelegramMessages) {
                                if (pendingTelegramMessages.isNotEmpty()) pendingTelegramMessages.removeAt(0) else null
                            }
                            persistTelegramQueue(context)
                            result.success(msg)
                        }

                        "getPendingTelegramMessages" -> {
                            loadPersistedQueues(context)
                            val list = synchronized(pendingTelegramMessages) {
                                val copy = pendingTelegramMessages.toList()
                                pendingTelegramMessages.clear()
                                copy
                            }
                            persistTelegramQueue(context)
                            result.success(list)
                        }

                        "getPendingTelegramCallbacks" -> {
                            loadPersistedQueues(context)
                            val list = synchronized(pendingTelegramCallbacks) {
                                val copy = pendingTelegramCallbacks.toList()
                                pendingTelegramCallbacks.clear()
                                copy
                            }
                            persistTelegramCallbackQueue(context)
                            result.success(list)
                        }

                        "reloadTelegramPoller" -> {
                            val botToken = call.argument<String>("botToken")
                            val telegramEnabled = call.argument<Boolean>("telegramEnabled")
                            MacroForegroundService.reloadTelegramPoller(botToken, telegramEnabled)
                            result.success(true)
                        }

                        "moveTaskToBack" -> {
                            currentActivity?.moveTaskToBack(true)
                            result.success(true)
                        }

                        "bringAppToForeground" -> {
                            val bringIntent = Intent(appCtx, MainActivity::class.java).apply {
                                addFlags(
                                    Intent.FLAG_ACTIVITY_NEW_TASK or
                                        Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                                        Intent.FLAG_ACTIVITY_SINGLE_TOP
                                )
                            }
                            result.success(AgentEngineManager.launchActivityFromBackground(appCtx, bringIntent))
                        }

                        "setKeepScreenOn" -> {
                            val enabled = call.argument<Boolean>("enabled") ?: false
                            currentActivity?.applyKeepScreenOn(enabled)
                            result.success(true)
                        }

                        "setShowWhenLocked" -> {
                            val enabled = call.argument<Boolean>("enabled") ?: true
                            currentActivity?.applyShowWhenLocked(enabled)
                            result.success(true)
                        }

                        "setTaskKeepAwake" -> {
                            val enabled = call.argument<Boolean>("enabled") ?: false
                            val owner = call.argument<String>("owner") ?: "task_executor"
                            if (enabled) {
                                AgentAccessibilityService.acquireKeepAwake(owner)
                                currentActivity?.applyKeepScreenOn(true)
                            } else {
                                AgentAccessibilityService.releaseKeepAwake(owner)
                                if (!AgentAccessibilityService.hasKeepAwakeOwners() && !MacroForegroundService.isExecutingRoutine) {
                                    currentActivity?.applyKeepScreenOn(false)
                                }
                            }
                            result.success(true)
                        }

                        "canUseFullScreenIntent" -> {
                            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? android.app.NotificationManager
                                result.success(nm?.canUseFullScreenIntent() ?: true)
                            } else {
                                result.success(true)
                            }
                        }

                        "requestFullScreenIntentPermission" -> {
                            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                                val intent = Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT).apply {
                                    data = Uri.parse("package:${context.packageName}")
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                context.startActivity(intent)
                                result.success(true)
                            } else {
                                result.success(true)
                            }
                        }

                        "launchPackage" -> {
                            val pkg = call.argument<String>("packageName") ?: ""
                            if (pkg.isEmpty()) {
                                result.success(false)
                            } else {
                                val launchIntent = context.packageManager.getLaunchIntentForPackage(pkg)
                                if (launchIntent != null) {
                                    launchIntent.addFlags(
                                        Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
                                    )
                                    result.success(AgentEngineManager.launchActivitySafely(context, launchIntent))
                                } else {
                                    result.success(false)
                                }
                            }
                        }

                        "dismissKeyguard" -> {
                            val act = currentActivity
                            if (act != null) {
                                act.dismissKeyguardWithCallback { dismissed ->
                                    result.success(dismissed)
                                }
                            } else {
                                val km = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
                                if (km?.isKeyguardLocked != true) {
                                    result.success(true)
                                } else {
                                    val appCtx = context.applicationContext
                                    MacroForegroundService.triggerFullScreenWakeup(appCtx, "PrivateAgent starting task")
                                    val wakeIntent = Intent(appCtx, MainActivity::class.java).apply {
                                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                                    }
                                    AgentEngineManager.launchActivitySafely(appCtx, wakeIntent)

                                    val handler = android.os.Handler(android.os.Looper.getMainLooper())
                                    var attempts = 0
                                    val pollRunnable = object : Runnable {
                                        override fun run() {
                                            val liveAct = currentActivity
                                            if (liveAct != null) {
                                                liveAct.dismissKeyguardWithCallback { dismissed ->
                                                    result.success(dismissed)
                                                }
                                                return
                                            }
                                            attempts++
                                            if (attempts >= 8) {
                                                result.success(!(km.isKeyguardLocked))
                                            } else {
                                                handler.postDelayed(this, 150L)
                                            }
                                        }
                                    }
                                    handler.postDelayed(pollRunnable, 150L)
                                }
                            }
                        }

                        "canScheduleExactAlarms" -> {
                            result.success(MacroAlarmScheduler.canScheduleExactAlarms(context))
                        }

                        "requestExactAlarmPermission" -> {
                            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.S) {
                                val intent = Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM).apply {
                                    data = Uri.parse("package:${context.packageName}")
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                context.startActivity(intent)
                                result.success(true)
                            } else {
                                result.success(true)
                            }
                        }

                        "openAppDetailsSettings" -> {
                            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.parse("package:${context.packageName}")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            context.startActivity(intent)
                            result.success(true)
                        }

                        "getAppVersionInfo" -> {
                            try {
                                val pkgInfo = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
                                    context.packageManager.getPackageInfo(
                                        context.packageName,
                                        PackageManager.PackageInfoFlags.of(0)
                                    )
                                } else {
                                    @Suppress("DEPRECATION")
                                    context.packageManager.getPackageInfo(context.packageName, 0)
                                }
                                val versionCode = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.P) {
                                    pkgInfo.longVersionCode
                                } else {
                                    @Suppress("DEPRECATION")
                                    pkgInfo.versionCode.toLong()
                                }
                                result.success(
                                    mapOf(
                                        "versionName" to (pkgInfo.versionName ?: ""),
                                        "versionCode" to versionCode.toString(),
                                        "packageName" to context.packageName
                                    )
                                )
                            } catch (e: Exception) {
                                result.error("APP_VERSION_ERROR", e.message, null)
                            }
                        }

                        "updateStopOverlay" -> {
                            val visible = call.argument<Boolean>("visible") ?: false
                            val label = call.argument<String>("label")
                            val queuedCount = call.argument<Int>("queuedCount") ?: 0
                            AgentAccessibilityService.updateStopOverlay(visible, label, queuedCount)
                            result.success(true)
                        }

                        "lockScreen" -> {
                            AgentAccessibilityService.clearAllKeepAwake()
                            currentActivity?.applyKeepScreenOn(false)
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.lockScreen())
                            }
                        }

                        "isKeyguardLocked" -> {
                            val km = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
                            result.success(km?.isKeyguardLocked ?: false)
                        }

                        "isScreenInteractive" -> {
                            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                            result.success(pm?.isInteractive ?: false)
                        }

                        "isUserInteracting" -> {
                            val windowMs = (call.argument<Number>("windowMs")?.toLong()) ?: 30000L
                            result.success(AgentAccessibilityService.isUserActivelyInteracting(appCtx, windowMs))
                        }

                        "wakeScreen" -> {
                            try {
                                val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                                @Suppress("DEPRECATION")
                                val wakeLock = pm?.newWakeLock(
                                    PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                                    "PrivateAgent:WakeScreen"
                                )
                                wakeLock?.acquire(3000L)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("WAKE_FAILED", e.message, null)
                            }
                        }

                        "acquireWakeLock" -> {
                            MacroWakeReceiver.acquireWakeLock(context)
                            result.success(true)
                        }

                        "releaseWakeLock" -> {
                            MacroWakeReceiver.releaseWakeLock()
                            result.success(true)
                        }

                        "pickJsonFile" -> {
                            val activity = currentActivity
                            if (activity == null) {
                                result.error("NO_ACTIVITY", "Cannot pick file without active activity", null)
                            } else {
                                pendingFilePickerResult = result
                                try {
                                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                        addCategory(Intent.CATEGORY_OPENABLE)
                                        type = "*/*"
                                        putExtra(
                                            Intent.EXTRA_MIME_TYPES,
                                            arrayOf("application/json", "text/plain", "application/octet-stream")
                                        )
                                    }
                                    activity.startActivityForResult(intent, FILE_PICKER_REQUEST_CODE)
                                } catch (e: Exception) {
                                    pendingFilePickerResult = null
                                    result.error("PICK_ERROR", e.message, null)
                                }
                            }
                        }

                        "saveJsonFileToDownloads" -> {
                            val fileName = call.argument<String>("fileName") ?: "private_agent_export.json"
                            val content = call.argument<String>("content") ?: ""
                            try {
                                var savedPath = ""
                                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
                                    val contentValues = android.content.ContentValues().apply {
                                        put(android.provider.MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                                        put(android.provider.MediaStore.MediaColumns.MIME_TYPE, "application/json")
                                        put(
                                            android.provider.MediaStore.MediaColumns.RELATIVE_PATH,
                                            android.os.Environment.DIRECTORY_DOWNLOADS
                                        )
                                    }
                                    val uri = context.contentResolver.insert(
                                        android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                                        contentValues
                                    )
                                    if (uri != null) {
                                        context.contentResolver.openOutputStream(uri)?.use { outputStream ->
                                            outputStream.write(content.toByteArray(Charsets.UTF_8))
                                        }
                                        savedPath = "Downloads/$fileName"
                                    } else {
                                        throw Exception("Failed to create download URI")
                                    }
                                } else {
                                    val dir = android.os.Environment.getExternalStoragePublicDirectory(
                                        android.os.Environment.DIRECTORY_DOWNLOADS
                                    )
                                    if (!dir.exists()) dir.mkdirs()
                                    val file = java.io.File(dir, fileName)
                                    file.writeText(content, Charsets.UTF_8)
                                    savedPath = file.absolutePath
                                }
                                result.success(savedPath)
                            } catch (e: Exception) {
                                android.util.Log.e("PrivateAgent", "Failed to save file to downloads", e)
                                result.error("SAVE_ERROR", e.message, null)
                            }
                        }

                        "queryDeviceMedia" -> {
                            val mediaType = call.argument<String>("mediaType") ?: "any"
                            val query = call.argument<String>("query")?.trim()?.lowercase() ?: ""
                            val limit = (call.argument<Number>("limit")?.toInt() ?: 8).coerceIn(1, 30)
                            Thread({
                                try {
                                    val results = mutableListOf<Map<String, Any>>()

                                    fun scanStore(contentUri: Uri, resolvedType: String) {
                                        val projection = arrayOf(
                                            android.provider.MediaStore.MediaColumns._ID,
                                            android.provider.MediaStore.MediaColumns.DISPLAY_NAME,
                                            android.provider.MediaStore.MediaColumns.MIME_TYPE,
                                            android.provider.MediaStore.MediaColumns.SIZE,
                                            android.provider.MediaStore.MediaColumns.DATE_ADDED
                                        )
                                        val sortOrder = "${android.provider.MediaStore.MediaColumns.DATE_ADDED} DESC"
                                        context.contentResolver.query(contentUri, projection, null, null, sortOrder)?.use { cursor ->
                                            val idCol = cursor.getColumnIndexOrThrow(android.provider.MediaStore.MediaColumns._ID)
                                            val nameCol = cursor.getColumnIndexOrThrow(android.provider.MediaStore.MediaColumns.DISPLAY_NAME)
                                            val mimeCol = cursor.getColumnIndexOrThrow(android.provider.MediaStore.MediaColumns.MIME_TYPE)
                                            val sizeCol = cursor.getColumnIndexOrThrow(android.provider.MediaStore.MediaColumns.SIZE)
                                            val dateCol = cursor.getColumnIndexOrThrow(android.provider.MediaStore.MediaColumns.DATE_ADDED)
                                            var scanned = 0
                                            while (cursor.moveToNext() && scanned < 150) {
                                                scanned++
                                                val id = cursor.getLong(idCol)
                                                val name = cursor.getString(nameCol) ?: ""
                                                if (query.isNotEmpty() && !name.lowercase().contains(query)) continue
                                                val mime = cursor.getString(mimeCol) ?: "application/octet-stream"
                                                val size = cursor.getLong(sizeCol)
                                                val dateAdded = cursor.getLong(dateCol)
                                                val itemUri = android.content.ContentUris.withAppendedId(contentUri, id)
                                                results.add(
                                                    mapOf(
                                                        "uri" to itemUri.toString(),
                                                        "name" to name,
                                                        "mimeType" to mime,
                                                        "sizeBytes" to size,
                                                        "dateAdded" to dateAdded,
                                                        "mediaType" to resolvedType
                                                    )
                                                )
                                                if (results.size >= limit * 2) break
                                            }
                                        }
                                    }

                                    if (mediaType == "photo" || mediaType == "image" || mediaType == "any") {
                                        scanStore(android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI, "photo")
                                    }
                                    if (mediaType == "video" || mediaType == "any") {
                                        scanStore(android.provider.MediaStore.Video.Media.EXTERNAL_CONTENT_URI, "video")
                                    }
                                    if (mediaType == "document" || mediaType == "file" || mediaType == "any") {
                                        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
                                            scanStore(android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, "document")
                                        } else {
                                            val dir = android.os.Environment.getExternalStoragePublicDirectory(
                                                android.os.Environment.DIRECTORY_DOWNLOADS
                                            )
                                            dir?.listFiles()?.sortedByDescending { it.lastModified() }?.take(50)?.forEach { f ->
                                                if (f.isFile && (query.isEmpty() || f.name.lowercase().contains(query))) {
                                                    results.add(
                                                        mapOf(
                                                            "uri" to f.absolutePath,
                                                            "name" to f.name,
                                                            "mimeType" to "application/octet-stream",
                                                            "sizeBytes" to f.length(),
                                                            "dateAdded" to (f.lastModified() / 1000L),
                                                            "mediaType" to "document"
                                                        )
                                                    )
                                                }
                                            }
                                        }
                                    }

                                    results.sortByDescending { (it["dateAdded"] as? Long) ?: 0L }
                                    val finalItems = results.take(limit)
                                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                                        result.success(finalItems)
                                    }
                                } catch (e: Exception) {
                                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                                        result.error("MEDIA_QUERY_ERROR", e.message, null)
                                    }
                                }
                            }, "MediaQueryThread").start()
                        }

                        "copyMediaToCache" -> {
                            val uriOrPath = call.argument<String>("uriOrPath") ?: ""
                            val fileName = call.argument<String>("fileName") ?: "media_${System.currentTimeMillis()}"
                            if (uriOrPath.isEmpty()) {
                                result.error("INVALID_ARG", "uriOrPath is required", null)
                            } else {
                                Thread({
                                    try {
                                        val safeName = fileName.replace(Regex("[^a-zA-Z0-9._-]"), "_")
                                        val outFile = java.io.File(context.cacheDir, "tg_media_${System.currentTimeMillis()}_$safeName")
                                        val maxBytes = 50L * 1024L * 1024L
                                        var total = 0L

                                        val inputStream = if (uriOrPath.startsWith("content://")) {
                                            context.contentResolver.openInputStream(Uri.parse(uriOrPath))
                                        } else {
                                            val f = java.io.File(uriOrPath)
                                            if (f.exists() && f.isFile) java.io.FileInputStream(f) else null
                                        }

                                        if (inputStream == null) {
                                            android.os.Handler(android.os.Looper.getMainLooper()).post {
                                                result.error("OPEN_FAILED", "Could not open media source", null)
                                            }
                                        } else {
                                            var exceededLimit = false
                                            inputStream.use { inp ->
                                                java.io.FileOutputStream(outFile).use { out ->
                                                    val buf = ByteArray(8192)
                                                    while (true) {
                                                        val n = inp.read(buf)
                                                        if (n <= 0) break
                                                        total += n
                                                        if (total > maxBytes) {
                                                            exceededLimit = true
                                                            break
                                                        }
                                                        out.write(buf, 0, n)
                                                    }
                                                }
                                            }
                                            if (exceededLimit) {
                                                outFile.delete()
                                                android.os.Handler(android.os.Looper.getMainLooper()).post {
                                                    result.error("FILE_TOO_LARGE", "Media exceeds Telegram 50MB Bot API upload limit", null)
                                                }
                                            } else {
                                                android.os.Handler(android.os.Looper.getMainLooper()).post {
                                                    result.success(outFile.absolutePath)
                                                }
                                            }
                                        }
                                    } catch (e: Exception) {
                                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                                            result.error("COPY_FAILED", e.message, null)
                                        }
                                    }
                                }, "MediaCopyThread").start()
                            }
                        }

                        else -> result.notImplemented()
                    }
                }

            registerDeviceToolsChannel(flutterEngine, appCtx)
        }

        private fun ensureForegroundForHardwareIfNeeded(appCtx: Context): Boolean {
            if (isActivityResumed && currentActivity != null) return false
            val bringIntent = Intent(appCtx, MainActivity::class.java).apply {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP
                )
            }
            MacroForegroundService.wakeScreenTemporarily(appCtx, 8000L)
            val launched = AgentEngineManager.launchActivityFromBackground(appCtx, bringIntent)
            if (!launched) {
                MacroForegroundService.triggerFullScreenWakeup(appCtx, "PrivateAgent hardware capture")
            }
            val deadline = System.currentTimeMillis() + 2500L
            while (System.currentTimeMillis() < deadline) {
                if (isActivityResumed) return true
                try {
                    Thread.sleep(80L)
                } catch (_: InterruptedException) {
                    break
                }
            }
            return isActivityResumed
        }

        private fun registerDeviceToolsChannel(flutterEngine: FlutterEngine, appCtx: Context) {
            val toolsChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.privateagent/device_tools")
            val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())

            fun runAsync(block: () -> Any?, result: MethodChannel.Result) {
                Thread({
                    try {
                        val value = block()
                        mainHandler.post { result.success(value) }
                    } catch (e: Exception) {
                        mainHandler.post { result.error("TOOL_ERROR", e.message, null) }
                    }
                }, "DeviceToolsWorker").start()
            }

            toolsChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "listFiles" -> {
                        val root = call.argument<String>("root") ?: "all"
                        val path = call.argument<String>("path") ?: ""
                        val query = call.argument<String>("query") ?: ""
                        val limit = (call.argument<Number>("limit")?.toInt() ?: 25).coerceIn(1, 60)
                        runAsync({ NativeFileStorageHelper.listFiles(appCtx, root, path, query, limit) }, result)
                    }
                    "fileExists" -> {
                        val path = call.argument<String>("path") ?: ""
                        runAsync({ NativeFileStorageHelper.fileExists(appCtx, path) }, result)
                    }
                    "readFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        val maxChars = call.argument<Number>("maxChars")?.toInt() ?: 12000
                        val offset = call.argument<Number>("offset")?.toInt() ?: 0
                        runAsync({ NativeFileStorageHelper.readFileText(appCtx, path, maxChars, offset) }, result)
                    }
                    "writeFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        val content = call.argument<String>("content") ?: ""
                        val mode = call.argument<String>("mode") ?: "overwrite"
                        val mimeType = call.argument<String>("mimeType")
                        runAsync({ NativeFileStorageHelper.writeFileText(appCtx, path, content, mode, mimeType) }, result)
                    }
                    "deleteFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        runAsync({ NativeFileStorageHelper.deleteFile(appCtx, path) }, result)
                    }
                    "queryDeviceMedia" -> {
                        val mediaType = call.argument<String>("mediaType") ?: "any"
                        val query = call.argument<String>("query")
                        val limit = (call.argument<Number>("limit")?.toInt() ?: 8).coerceIn(1, 30)
                        runAsync({ NativeFileStorageHelper.queryDeviceMedia(appCtx, mediaType, query, limit) }, result)
                    }
                    "copyMediaToCache" -> {
                        val uriOrPath = call.argument<String>("uriOrPath") ?: ""
                        val fileName = call.argument<String>("fileName")
                        runAsync({ NativeFileStorageHelper.copyMediaToCache(appCtx, uriOrPath, fileName) }, result)
                    }
                    "openFileWithSystem" -> {
                        val path = call.argument<String>("path") ?: ""
                        result.success(NativeFileStorageHelper.openFileWithSystem(appCtx, path))
                    }
                    "addSafFolder" -> {
                        val activity = currentActivity
                        if (activity == null) {
                            result.error("NO_ACTIVITY", "Open the PrivateAgent app to select a folder.", null)
                        } else {
                            pendingSafTreeResult?.success(null)
                            pendingSafTreeResult = result
                            try {
                                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                                    addFlags(
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                            Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                                    )
                                }
                                activity.startActivityForResult(intent, SAF_TREE_REQUEST_CODE)
                            } catch (e: Exception) {
                                pendingSafTreeResult = null
                                result.error("SAF_PICK_ERROR", e.message, null)
                            }
                        }
                    }
                    "getSafFolders" -> {
                        runAsync({ NativeFileStorageHelper.getSafFolders(appCtx) }, result)
                    }
                    "removeSafFolder" -> {
                        val idOrAlias = call.argument<String>("idOrAlias") ?: ""
                        result.success(NativeFileStorageHelper.removeSafTreeFolder(appCtx, idOrAlias))
                    }
                    "takePhoto" -> {
                        val lens = call.argument<String>("lens") ?: "back"
                        val flash = call.argument<String>("flash") ?: "auto"
                        val quality = call.argument<Number>("quality")?.toInt() ?: 90
                        val allowBgFallback = call.argument<Boolean>("allowBackgroundFallback") ?: true
                        runAsync({
                            var res = NativeCameraHelper.takePhoto(appCtx, lens, flash, quality).toMutableMap()
                            if (res["success"] != true &&
                                res["errorCode"] == "BACKGROUND_RESTRICTED" &&
                                allowBgFallback
                            ) {
                                val brought = ensureForegroundForHardwareIfNeeded(appCtx)
                                if (brought) {
                                    res = NativeCameraHelper.takePhoto(appCtx, lens, flash, quality).toMutableMap()
                                    res["broughtToForeground"] = true
                                }
                            }
                            res
                        }, result)
                    }
                    "recordAudio" -> {
                        val duration = call.argument<Number>("durationSeconds")?.toInt() ?: 10
                        val allowBgFallback = call.argument<Boolean>("allowBackgroundFallback") ?: true
                        runAsync({
                            var res = NativeHardwareHelper.recordAudio(appCtx, duration).toMutableMap()
                            if (res["success"] != true &&
                                res["errorCode"] == "BACKGROUND_RESTRICTED" &&
                                allowBgFallback
                            ) {
                                val brought = ensureForegroundForHardwareIfNeeded(appCtx)
                                if (brought) {
                                    res = NativeHardwareHelper.recordAudio(appCtx, duration).toMutableMap()
                                    res["broughtToForeground"] = true
                                }
                            }
                            res
                        }, result)
                    }
                    "stopAudioRecording" -> {
                        result.success(NativeHardwareHelper.stopAudioRecording())
                    }
                    "toggleFlashlight" -> {
                        val state = call.argument<String>("state") ?: "toggle"
                        result.success(NativeHardwareHelper.toggleFlashlight(appCtx, state))
                    }
                    "getDeviceStatus" -> {
                        runAsync({ NativeHardwareHelper.getDeviceStatus(appCtx) }, result)
                    }
                    "getLocation" -> {
                        val accuracy = call.argument<String>("accuracy") ?: "high"
                        val includeAddress = call.argument<Boolean>("includeAddress") ?: true
                        runAsync({ NativeHardwareHelper.getLocation(appCtx, accuracy, includeAddress) }, result)
                    }
                    "clipboardRead" -> {
                        runAsync({ NativeHardwareHelper.clipboardRead(appCtx) }, result)
                    }
                    "clipboardWrite" -> {
                        val text = call.argument<String>("text") ?: ""
                        runAsync({ NativeHardwareHelper.clipboardWrite(appCtx, text) }, result)
                    }
                    "setRingerMode" -> {
                        val mode = call.argument<String>("mode") ?: "normal"
                        result.success(NativeHardwareHelper.setRingerMode(appCtx, mode))
                    }
                    "setDnd" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        result.success(NativeHardwareHelper.setDnd(appCtx, enabled))
                    }
                    "isNotificationPolicyAccessGranted" -> {
                        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? android.app.NotificationManager
                        result.success(nm?.isNotificationPolicyAccessGranted ?: false)
                    }
                    "openNotificationPolicySettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            AgentEngineManager.launchActivitySafely(appCtx, intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "openWifiPanel" -> {
                        try {
                            val intent = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
                                Intent(Settings.Panel.ACTION_WIFI)
                            } else {
                                Intent(Settings.ACTION_WIFI_SETTINGS)
                            }
                            AgentEngineManager.launchActivitySafely(appCtx, intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "openBluetoothSettings" -> {
                        try {
                            AgentEngineManager.launchActivitySafely(appCtx, Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "readNotifications" -> {
                        val packageFilter = call.argument<String>("packageName")
                        val activeOnly = call.argument<Boolean>("activeOnly") ?: true
                        val limit = call.argument<Number>("limit")?.toInt() ?: 15
                        runAsync({
                            AgentNotificationListenerService.getRecentAndActiveNotifications(
                                appCtx,
                                packageFilter = packageFilter,
                                activeOnly = activeOnly,
                                limit = limit
                            )
                        }, result)
                    }
                    "readSms" -> {
                        val query = call.argument<String>("query")
                        val limit = call.argument<Number>("limit")?.toInt() ?: 10
                        runAsync({ NativeCommsQueryHelper.readSms(appCtx, query, limit) }, result)
                    }
                    "readCallLog" -> {
                        val query = call.argument<String>("query")
                        val type = call.argument<String>("type") ?: "all"
                        val limit = call.argument<Number>("limit")?.toInt() ?: 10
                        runAsync({ NativeCommsQueryHelper.readCallLog(appCtx, query, type, limit) }, result)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }
}

class BackgroundEngineReceiver : android.content.BroadcastReceiver() {
    override fun onReceive(context: android.content.Context, intent: android.content.Intent) {
        if (MainActivity.isDartReady && MainActivity.channelSink != null) {
            android.util.Log.d("PrivateAgent", "Foreground Dart channel already ready; skipping cached engine overwrite")
            return
        }
        val engine = io.flutter.embedding.engine.FlutterEngineCache
            .getInstance()
            .get("myCachedEngine")
        if (engine == null) {
            android.util.Log.e("PrivateAgent", "Background engine myCachedEngine was not found")
            return
        }

        android.util.Log.d(
            "PrivateAgent",
            "Registering accessibility channel on myCachedEngine " +
                "(engine=${System.identityHashCode(engine)}, " +
                "dartExecuting=${engine.dartExecutor.isExecutingDart})"
        )
        MainActivity.registerAccessibilityChannel(engine, context.applicationContext)
    }
}
