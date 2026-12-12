package com.orailnoor.privateagent

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.HardwareBuffer
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Base64
import android.util.TypedValue
import android.view.Display
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.annotation.RequiresApi
import java.io.ByteArrayOutputStream
import kotlin.math.abs

class AgentAccessibilityService : AccessibilityService() {

    private val ownPackageName get() = packageName ?: "com.orailnoor.privateagent"
    private var keepAwakeOverlayView: View? = null
    private var stopOverlayView: View? = null
    private var stopOverlayParams: WindowManager.LayoutParams? = null
    private var stopOverlayExpanded: Boolean = false
    private var stopOverlayStopping: Boolean = false
    private var stopOverlayDockedRight: Boolean = true
    private var stopOverlayY: Int = -1
    private val stopOverlayHandler = Handler(Looper.getMainLooper())
    private var autoCollapseRunnable: Runnable? = null
    private var stoppingResetRunnable: Runnable? = null
    private var renderedOverlayExpanded: Boolean? = null
    private var renderedOverlayStopping: Boolean? = null
    private var renderedOverlayQueuedCount: Int = -1
    private var renderedOverlayDockedRight: Boolean? = null
    private var lastRenderedTaskLabel: String? = null
    private var screenStateReceiver: BroadcastReceiver? = null

    companion object {
        private const val SYSTEM_UI_PACKAGE = "com.android.systemui"
        private const val AGENT_ACTION_SUPPRESSION_MS = 2000L

        var instance: AgentAccessibilityService? = null
            private set

        var eventListener: ((Map<String, Any>) -> Unit)? = null
        @Volatile
        private var lastUserInteractionElapsedMs: Long = 0L
        @Volatile
        private var agentActionSuppressUntilElapsedMs: Long = 0L
        private val keepAwakeOwners = java.util.Collections.synchronizedSet(mutableSetOf<String>())
        @Volatile
        private var stopOverlayExplicitVisible: Boolean = false
        @Volatile
        private var stopOverlayLabel: String? = null
        @Volatile
        private var stopOverlayQueuedCount: Int = 0

        fun isRunning(): Boolean = instance != null

        fun clearUserInteractionState() {
            lastUserInteractionElapsedMs = 0L
        }

        private fun markAgentAction(gestureDurationMs: Long = 0L) {
            val until = SystemClock.elapsedRealtime() +
                gestureDurationMs.coerceAtLeast(0L) +
                AGENT_ACTION_SUPPRESSION_MS
            if (until > agentActionSuppressUntilElapsedMs) {
                agentActionSuppressUntilElapsedMs = until
            }
        }

        private fun isAgentAutomationEvent(): Boolean {
            if (hasKeepAwakeOwners() || MacroForegroundService.isExecutingRoutine) {
                return true
            }
            return SystemClock.elapsedRealtime() < agentActionSuppressUntilElapsedMs
        }

        private fun isDeviceInteractiveAndUnlocked(context: Context): Boolean {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            if (pm?.isInteractive != true) return false
            val km = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            if (km?.isKeyguardLocked == true) return false
            return true
        }

        fun isUserActivelyInteracting(windowMs: Long = 30000L): Boolean {
            return isUserActivelyInteracting(instance, windowMs)
        }

        fun isUserActivelyInteracting(context: Context?, windowMs: Long = 30000L): Boolean {
            if (windowMs <= 0L) return false
            val ctx = context ?: instance ?: return false
            if (instance == null) return false
            if (!isDeviceInteractiveAndUnlocked(ctx)) return false
            val lastInteraction = lastUserInteractionElapsedMs
            if (lastInteraction <= 0L) return false
            val elapsed = SystemClock.elapsedRealtime() - lastInteraction
            return elapsed in 0L until windowMs
        }

        fun updateStopOverlay(visible: Boolean, label: String? = null, queuedCount: Int = 0) {
            stopOverlayExplicitVisible = visible
            stopOverlayLabel = label
            stopOverlayQueuedCount = queuedCount
            if (!visible) {
                synchronized(keepAwakeOwners) {
                    keepAwakeOwners.remove("task_executor")
                    keepAwakeOwners.remove("routine_executor")
                    keepAwakeOwners.remove("routine_scheduler")
                    if (!MacroForegroundService.isExecutingRoutine) {
                        keepAwakeOwners.remove("fgs_execution")
                    }
                }
            }
            val shouldShow = visible || hasKeepAwakeOwners()
            instance?.setKeepScreenAwakeOverlay(hasKeepAwakeOwners())
            instance?.renderStopOverlay(shouldShow, label, queuedCount)
        }

        fun acquireKeepAwake(owner: String) {
            val shouldEnable = synchronized(keepAwakeOwners) {
                keepAwakeOwners.add(owner)
                keepAwakeOwners.isNotEmpty()
            }
            if (shouldEnable) {
                instance?.setKeepScreenAwakeOverlay(true)
                instance?.renderStopOverlay(true, stopOverlayLabel, stopOverlayQueuedCount)
            }
        }

        fun releaseKeepAwake(owner: String) {
            val shouldKeep = synchronized(keepAwakeOwners) {
                keepAwakeOwners.remove(owner)
                keepAwakeOwners.isNotEmpty()
            }
            instance?.setKeepScreenAwakeOverlay(shouldKeep)
            val showStop = shouldKeep || stopOverlayExplicitVisible
            instance?.renderStopOverlay(showStop, stopOverlayLabel, stopOverlayQueuedCount)
        }

        fun hasKeepAwakeOwners(): Boolean = synchronized(keepAwakeOwners) { keepAwakeOwners.isNotEmpty() }

        fun clearAllKeepAwake() {
            synchronized(keepAwakeOwners) {
                keepAwakeOwners.clear()
            }
            stopOverlayExplicitVisible = false
            stopOverlayLabel = null
            stopOverlayQueuedCount = 0
            instance?.setKeepScreenAwakeOverlay(false)
            instance?.renderStopOverlay(false, null, 0)
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        clearUserInteractionState()
        registerScreenStateReceiver()
        if (MacroForegroundService.isExecutingRoutine) {
            acquireKeepAwake("fgs_execution")
            renderStopOverlay(true, stopOverlayLabel, stopOverlayQueuedCount)
        } else if (hasKeepAwakeOwners() || stopOverlayExplicitVisible) {
            if (hasKeepAwakeOwners()) {
                setKeepScreenAwakeOverlay(true)
            }
            renderStopOverlay(true, stopOverlayLabel, stopOverlayQueuedCount)
        }
    }

    private fun registerScreenStateReceiver() {
        if (screenStateReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == Intent.ACTION_SCREEN_OFF) {
                    clearUserInteractionState()
                }
            }
        }
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                registerReceiver(receiver, filter)
            }
            screenStateReceiver = receiver
        } catch (e: Exception) {
            android.util.Log.w("AgentAccessibility", "Failed to register screen state receiver: ${e.message}")
        }
    }

    private fun unregisterScreenStateReceiver() {
        val receiver = screenStateReceiver ?: return
        screenStateReceiver = null
        try {
            unregisterReceiver(receiver)
        } catch (_: Exception) {}
    }

    private fun isEditableTextChangeEvent(event: AccessibilityEvent): Boolean {
        val source = event.source
        if (source != null) {
            return try {
                source.isEditable
            } finally {
                source.recycle()
            }
        }
        val cls = event.className?.toString().orEmpty()
        return cls.contains("EditText", ignoreCase = true)
    }

    private fun trackUserInteractionIfGenuine(event: AccessibilityEvent, pkg: String) {
        val isSystemUi = pkg == SYSTEM_UI_PACKAGE
        val candidateEvent = when (event.eventType) {
            AccessibilityEvent.TYPE_VIEW_CLICKED,
            AccessibilityEvent.TYPE_VIEW_LONG_CLICKED -> true

            AccessibilityEvent.TYPE_VIEW_SCROLLED -> !isSystemUi

            AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED -> !isSystemUi

            else -> false
        }
        if (!candidateEvent) return
        if (isAgentAutomationEvent()) return
        if (!isDeviceInteractiveAndUnlocked(this)) return
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED &&
            !isEditableTextChangeEvent(event)
        ) {
            return
        }

        lastUserInteractionElapsedMs = SystemClock.elapsedRealtime()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return

        val pkg = event.packageName?.toString()
        // Track recent interactions from other apps to detect active phone usage
        if (!pkg.isNullOrEmpty() && pkg != ownPackageName) {
            trackUserInteractionIfGenuine(event, pkg)
        }

        val listener = eventListener ?: return

        // Filter out events from our own app so we don't record the Stop Overlay button clicks
        if (pkg == ownPackageName) return
        
        when (event.eventType) {
            AccessibilityEvent.TYPE_VIEW_CLICKED -> {
                val node = event.source
                var text = node?.text?.toString() ?: node?.contentDescription?.toString() ?: ""
                if (text.isEmpty() && event.text.isNotEmpty()) {
                    text = event.text.joinToString(" ")
                }
                
                val rect = Rect()
                node?.getBoundsInScreen(rect)
                val cx = rect.centerX()
                val cy = rect.centerY()
                
                // Only record if we have valid text or valid coordinates
                if (text.isNotEmpty() || (cx != 0 || cy != 0)) {
                    val map = mapOf(
                        "type" to "click",
                        "text" to text,
                        "x" to cx,
                        "y" to cy
                    )
                    listener(map)
                }
                node?.recycle()
            }
            AccessibilityEvent.TYPE_VIEW_SCROLLED -> {
                val map = mapOf("type" to "scroll")
                listener(map)
            }
        }
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        unregisterScreenStateReceiver()
        clearUserInteractionState()
        setKeepScreenAwakeOverlay(false)
        renderStopOverlay(false, null, 0)
        super.onDestroy()
        instance = null
    }

    // ─── Screen Reading ──────────────────────────────────────────

    /** Dump the current screen as a flat list of UI elements */
    fun dumpScreen(): List<Map<String, Any?>> {
        val nodes = mutableListOf<Map<String, Any?>>()
        val allWindows = windows
        if (allWindows == null || allWindows.isEmpty()) {
            val root = rootInActiveWindow ?: return emptyList()
            if (root.packageName?.toString() != ownPackageName) {
                traverseNode(root, nodes, 0)
            }
            root.recycle()
            return nodes
        }
        
        for (window in allWindows) {
            val root = window.root ?: continue
            if (root.packageName?.toString() == ownPackageName) {
                root.recycle()
                continue
            }
            traverseNode(root, nodes, 0)
            root.recycle()
        }
        return nodes
    }

    private fun traverseNode(
        node: AccessibilityNodeInfo,
        nodes: MutableList<Map<String, Any?>>,
        depth: Int
    ) {
        val rect = Rect()
        node.getBoundsInScreen(rect)

        val text = node.text?.toString() ?: ""
        val contentDesc = node.contentDescription?.toString() ?: ""
        val className = node.className?.toString() ?: ""
        val viewId = node.viewIdResourceName ?: ""

        // Filter out completely hidden or zero-size nodes (like scrolled-out WebView elements)
        val isZeroSize = rect.width() <= 0 || rect.height() <= 0
        if (!node.isVisibleToUser || isZeroSize) {
            for (i in 0 until node.childCount) {
                val child = node.getChild(i) ?: continue
                traverseNode(child, nodes, depth + 1)
                child.recycle()
            }
            return
        }

        // Only include nodes that have text/description or are interactive
        if (text.isNotEmpty() || contentDesc.isNotEmpty() ||
            node.isClickable || node.isEditable || node.isScrollable
        ) {
            nodes.add(
                mapOf(
                    "index" to nodes.size,
                    "text" to text,
                    "contentDescription" to contentDesc,
                    "className" to className.substringAfterLast('.'),
                    "viewId" to viewId,
                    "isClickable" to node.isClickable,
                    "isEditable" to node.isEditable,
                    "isScrollable" to node.isScrollable,
                    "isCheckable" to node.isCheckable,
                    "isChecked" to node.isChecked,
                    "isFocused" to node.isFocused,
                    "bounds" to mapOf(
                        "left" to rect.left,
                        "top" to rect.top,
                        "right" to rect.right,
                        "bottom" to rect.bottom
                    ),
                    "depth" to depth
                )
            )
        }

        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            traverseNode(child, nodes, depth + 1)
            child.recycle()
        }
    }

    /** Capture screenshot as Base64 string */
    @RequiresApi(Build.VERSION_CODES.R)
    fun takeScreenshot(callback: (String?) -> Unit) {
        takeScreenshot(
            Display.DEFAULT_DISPLAY,
            mainExecutor,
            object : TakeScreenshotCallback {
                override fun onSuccess(screenshotResult: ScreenshotResult) {
                    val hardwareBuffer = screenshotResult.hardwareBuffer
                    val bitmap = Bitmap.wrapHardwareBuffer(hardwareBuffer, screenshotResult.colorSpace)
                        ?.copy(Bitmap.Config.ARGB_8888, false)
                    
                    hardwareBuffer.close()

                    if (bitmap != null) {
                        // Compress to lower quality JPEG to save bytes for the API
                        val byteArrayOutputStream = ByteArrayOutputStream()
                        bitmap.compress(Bitmap.CompressFormat.JPEG, 60, byteArrayOutputStream)
                        val byteArray = byteArrayOutputStream.toByteArray()
                        val base64String = Base64.encodeToString(byteArray, Base64.NO_WRAP)
                        callback(base64String)
                    } else {
                        callback(null)
                    }
                }

                override fun onFailure(errorCode: Int) {
                    callback(null)
                }
            }
        )
    }

    // ─── Actions ─────────────────────────────────────────────────

    /** Find and click a node by its text content */
    fun clickByText(targetText: String): Boolean {
        for (window in windows) {
            val root = window.root ?: continue
            if (root.packageName?.toString() == ownPackageName) {
                root.recycle()
                continue
            }
            // Prefer an actual suggestion/button over an editable search field
            // that contains the same query. Editables remain the final fallback
            // so the agent can still focus a search box by its label.
            val result = findAndClickNode(root, targetText, true, true)
                || findAndClickNode(root, targetText, false, true)
                || findAndClickNode(root, targetText, true, false)
                || findAndClickNode(root, targetText, false, false)
            root.recycle()
            if (result) return true
        }
        return false
    }

    private fun findAndClickNode(
        node: AccessibilityNodeInfo,
        targetText: String,
        exactOnly: Boolean,
        skipEditable: Boolean
    ): Boolean {
        val text = node.text?.toString() ?: ""
        val desc = node.contentDescription?.toString() ?: ""

        val exactMatch = text.equals(targetText, ignoreCase = true)
            || desc.equals(targetText, ignoreCase = true)
        val rawContainsMatch = text.contains(targetText, ignoreCase = true)
            || desc.contains(targetText, ignoreCase = true)
        // Guard: when searching partially for "Send", never accidentally tap
        // "Send a voice message" / voice / mic buttons after a text message was sent.
        val isVoiceControl = text.contains("voice", ignoreCase = true) ||
            desc.contains("voice", ignoreCase = true) ||
            desc.contains("audio", ignoreCase = true)
        val containsMatch = rawContainsMatch &&
            !(targetText.equals("send", ignoreCase = true) && isVoiceControl)
        val matches = if (exactOnly) exactMatch else containsMatch

        if (matches && (!skipEditable || !node.isEditable) && clickNodeOrParent(node)) {
            return true
        }

        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            if (findAndClickNode(child, targetText, exactOnly, skipEditable)) {
                child.recycle()
                return true
            }
            child.recycle()
        }
        return false
    }

    private fun clickNodeOrParent(node: AccessibilityNodeInfo): Boolean {
        var clickTarget: AccessibilityNodeInfo? = node
        while (clickTarget != null && !clickTarget.isClickable) {
            clickTarget = clickTarget.parent
        }
        if (clickTarget != null) {
            markAgentAction()
            if (clickTarget.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                return true
            }
        }

        val rect = Rect()
        node.getBoundsInScreen(rect)
        return !rect.isEmpty && clickAtCoordinates(
            rect.centerX().toFloat(),
            rect.centerY().toFloat()
        )
    }

    /** Click at specific coordinates using gesture */
    fun clickAtCoordinates(x: Float, y: Float): Boolean {
        val path = Path()
        path.moveTo(x, y)
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, 100))
            .build()
        markAgentAction(100L)
        return dispatchGesture(gesture, null, null)
    }

    fun typeText(text: String, fieldHint: String? = null): Boolean {
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        val orderedWindows = windows.sortedByDescending { it.isFocused }

        for (window in orderedWindows) {
            if (window.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD) continue
            val root = window.root ?: continue
            if (root.packageName?.toString() == ownPackageName) {
                root.recycle()
                continue
            }

            // 1. Prefer an explicit hint match on visible editable nodes.
            val hintedNode = if (!fieldHint.isNullOrEmpty()) {
                findEditableNode(root, fieldHint, requireVisible = true)
            } else {
                null
            }
            if (hintedNode != null && trySetTextOnNode(hintedNode, args)) {
                root.recycle()
                return true
            }

            // 2. Otherwise prefer the currently focused input field in this window.
            val focusedNode = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            if (focusedNode != null) {
                val ok = focusedNode.isEditable &&
                    focusedNode.isVisibleToUser &&
                    trySetTextOnNode(focusedNode, args)
                focusedNode.recycle()
                if (ok) {
                    root.recycle()
                    return true
                }
            }

            // 3. Fallback: first visible editable node in the window, then any editable.
            val fallbackNode = findEditableNode(root, null, requireVisible = true)
                ?: findEditableNode(root, null, requireVisible = false)
            if (fallbackNode != null && trySetTextOnNode(fallbackNode, args)) {
                root.recycle()
                return true
            }
            root.recycle()
        }
        return false
    }

    private fun trySetTextOnNode(node: AccessibilityNodeInfo, args: Bundle): Boolean {
        markAgentAction()
        if (!node.isFocused) {
            node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        }
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    /** Submit the focused field through the IME, with keyboard-aware fallbacks. */
    fun pressEnter(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            for (window in windows) {
                val root = window.root ?: continue
                if (root.packageName?.toString() == ownPackageName) {
                    root.recycle()
                    continue
                }
                val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                if (focused != null) {
                    markAgentAction()
                }
                val submitted = focused?.performAction(
                    AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id
                ) == true
                focused?.recycle()
                root.recycle()
                if (submitted) return true
            }
        }

        for (window in windows) {
            val root = window.root ?: continue
            val actionNode = findKeyboardActionNode(root)
            val submitted = actionNode != null && clickNodeOrParent(actionNode)
            actionNode?.recycle()
            root.recycle()
            if (submitted) return true
        }

        // Tap inside the actual IME window, avoiding the navigation bar.
        for (window in windows) {
            if (window.type != AccessibilityWindowInfo.TYPE_INPUT_METHOD) continue
            val bounds = Rect()
            window.getBoundsInScreen(bounds)
            if (!bounds.isEmpty) {
                val x = bounds.right - (bounds.width() * 0.10f)
                val y = bounds.bottom - (bounds.height() * 0.14f)
                return clickAtCoordinates(x, y)
            }
        }
        return false
    }

    private fun findKeyboardActionNode(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        val label = (node.text?.toString().orEmpty().ifEmpty {
            node.contentDescription?.toString().orEmpty()
        }).trim().lowercase()
        val actionLabels = setOf("search", "enter", "go", "done", "send", "next")
        if (node.isClickable && (label in actionLabels || label.endsWith(" search"))) {
            return AccessibilityNodeInfo.obtain(node)
        }

        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = findKeyboardActionNode(child)
            child.recycle()
            if (found != null) return found
        }
        return null
    }

    private fun findEditableNode(
        node: AccessibilityNodeInfo,
        hint: String?,
        requireVisible: Boolean = true
    ): AccessibilityNodeInfo? {
        if (node.isEditable && (!requireVisible || node.isVisibleToUser)) {
            if (hint.isNullOrEmpty()) return node
            val text = node.text?.toString() ?: ""
            val desc = node.contentDescription?.toString() ?: ""
            val hintText = node.hintText?.toString() ?: ""
            if (text.contains(hint, ignoreCase = true) ||
                desc.contains(hint, ignoreCase = true) ||
                hintText.contains(hint, ignoreCase = true)
            ) {
                return node
            }
        }

        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = findEditableNode(child, hint, requireVisible)
            if (found != null) return found
            child.recycle()
        }
        return null
    }

    /** Scroll forward on the first scrollable element, or a specific one by text */
    fun scroll(direction: String, targetText: String? = null): Boolean {
        for (window in windows) {
            val root = window.root ?: continue
            if (root.packageName?.toString() == ownPackageName) {
                root.recycle()
                continue
            }
            val scrollNode = findScrollableNode(root, targetText)
            if (scrollNode != null) {
                markAgentAction()
                val action = when (direction.lowercase()) {
                    "down", "forward" -> AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
                    "up", "backward" -> AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
                    else -> AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
                }
                val success = scrollNode.performAction(action)
                root.recycle()
                return success
            }
            root.recycle()
        }
        return false
    }

    private fun findScrollableNode(
        node: AccessibilityNodeInfo,
        targetText: String?
    ): AccessibilityNodeInfo? {
        if (node.isScrollable) {
            if (targetText == null) return node
            val text = node.text?.toString() ?: ""
            val desc = node.contentDescription?.toString() ?: ""
            if (text.contains(targetText, ignoreCase = true) ||
                desc.contains(targetText, ignoreCase = true)
            ) {
                return node
            }
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = findScrollableNode(child, targetText)
            if (found != null) return found
            child.recycle()
        }
        return null
    }

    /** Press the global back button */
    fun pressBack(): Boolean {
        markAgentAction()
        return performGlobalAction(GLOBAL_ACTION_BACK)
    }

    /** Press the global home button */
    fun pressHome(): Boolean {
        markAgentAction()
        return performGlobalAction(GLOBAL_ACTION_HOME)
    }

    /** Open recent apps */
    fun openRecents(): Boolean {
        markAgentAction()
        return performGlobalAction(GLOBAL_ACTION_RECENTS)
    }

    /** Open notifications */
    fun openNotifications(): Boolean {
        markAgentAction()
        return performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
    }

    /** Attach or remove an invisible 1x1 FLAG_KEEP_SCREEN_ON overlay so Android never times out or locks mid-task */
    fun setKeepScreenAwakeOverlay(enabled: Boolean) {
        Handler(Looper.getMainLooper()).post {
            try {
                val wm = getSystemService(WINDOW_SERVICE) as? WindowManager ?: return@post
                if (enabled) {
                    if (keepAwakeOverlayView != null) return@post
                    val view = View(this).apply {
                        setBackgroundColor(android.graphics.Color.TRANSPARENT)
                        isClickable = false
                        isFocusable = false
                    }
                    val overlayType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) {
                        WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
                    } else {
                        @Suppress("DEPRECATION")
                        WindowManager.LayoutParams.TYPE_SYSTEM_OVERLAY
                    }
                    val params = WindowManager.LayoutParams(
                        1,
                        1,
                        overlayType,
                        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                            WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or
                            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                        PixelFormat.TRANSLUCENT
                    ).apply {
                        gravity = Gravity.TOP or Gravity.START
                        x = 0
                        y = 0
                        // Keep alpha = 1.0f with transparent background so OEM WindowManagers always honor FLAG_KEEP_SCREEN_ON
                        title = "PrivateAgentKeepAwake"
                    }
                    wm.addView(view, params)
                    keepAwakeOverlayView = view
                    android.util.Log.d("AgentAccessibility", "Attached invisible FLAG_KEEP_SCREEN_ON overlay")
                } else {
                    val view = keepAwakeOverlayView ?: return@post
                    keepAwakeOverlayView = null
                    try {
                        wm.removeViewImmediate(view)
                        android.util.Log.d("AgentAccessibility", "Removed invisible FLAG_KEEP_SCREEN_ON overlay")
                    } catch (_: Exception) {
                        try { wm.removeView(view) } catch (_: Exception) {}
                    }
                }
            } catch (e: Exception) {
                android.util.Log.e("AgentAccessibility", "Keep-awake overlay error: ${e.message}")
            }
        }
    }

    /**
     * Show, update, or hide the collapsible edge-docked Stop handle across all apps.
     * Starts as a slim edge tab so it doesn't cover app buttons or intercept agent
     * click_at gestures, and expands cleanly on tap to reveal Stop / Stop All buttons.
     */
    fun renderStopOverlay(visible: Boolean, label: String? = null, queuedCount: Int = 0) {
        stopOverlayHandler.post {
            try {
                val wm = getSystemService(WINDOW_SERVICE) as? WindowManager ?: return@post
                if (!visible) {
                    removeStopOverlayViews(wm, resetState = true)
                    return@post
                }

                val queueAdvanced = renderedOverlayQueuedCount >= 0 &&
                    queuedCount < renderedOverlayQueuedCount
                if (label != lastRenderedTaskLabel || queueAdvanced) {
                    stopOverlayStopping = false
                    stoppingResetRunnable?.let { stopOverlayHandler.removeCallbacks(it) }
                    stoppingResetRunnable = null
                    lastRenderedTaskLabel = label
                }

                if (stopOverlayView != null &&
                    renderedOverlayExpanded == stopOverlayExpanded &&
                    renderedOverlayStopping == stopOverlayStopping &&
                    renderedOverlayQueuedCount == queuedCount &&
                    renderedOverlayDockedRight == stopOverlayDockedRight
                ) {
                    stopOverlayView?.contentDescription =
                        if (!label.isNullOrBlank()) "Stop task: $label" else "Stop active task"
                    return@post
                }

                removeStopOverlayViews(wm, resetState = false)

                val density = resources.displayMetrics.density
                val screenWidth = resources.displayMetrics.widthPixels
                val screenHeight = resources.displayMetrics.heightPixels
                val minY = (48 * density).toInt()
                val maxY = (screenHeight - (140 * density).toInt()).coerceAtLeast(minY + 1)
                if (stopOverlayY < 0) {
                    stopOverlayY = (screenHeight * 0.36f).toInt().coerceIn(minY, maxY)
                } else {
                    stopOverlayY = stopOverlayY.coerceIn(minY, maxY)
                }

                val overlayType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) {
                    WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
                } else {
                    @Suppress("DEPRECATION")
                    WindowManager.LayoutParams.TYPE_SYSTEM_OVERLAY
                }

                val gravityHorizontal = if (stopOverlayDockedRight) Gravity.END else Gravity.START
                val params = WindowManager.LayoutParams(
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    overlayType,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = Gravity.TOP or gravityHorizontal
                    x = if (stopOverlayExpanded) (10 * density).toInt() else 0
                    y = stopOverlayY
                    title = "PrivateAgentStopPill"
                }

                val view: View = if (stopOverlayExpanded) {
                    buildExpandedStopBar(label, queuedCount, density)
                } else {
                    buildCollapsedEdgeHandle(label, queuedCount, density, screenWidth, minY, maxY, params, wm)
                }

                wm.addView(view, params)
                stopOverlayView = view
                stopOverlayParams = params
                renderedOverlayExpanded = stopOverlayExpanded
                renderedOverlayStopping = stopOverlayStopping
                renderedOverlayQueuedCount = queuedCount
                renderedOverlayDockedRight = stopOverlayDockedRight

                if (stopOverlayExpanded) {
                    scheduleAutoCollapse(label, queuedCount)
                }
            } catch (e: Exception) {
                android.util.Log.e("AgentAccessibility", "Floating Stop overlay error: ${e.message}")
            }
        }
    }

    private fun removeStopOverlayViews(wm: WindowManager, resetState: Boolean) {
        autoCollapseRunnable?.let { stopOverlayHandler.removeCallbacks(it) }
        autoCollapseRunnable = null
        if (resetState) {
            stoppingResetRunnable?.let { stopOverlayHandler.removeCallbacks(it) }
            stoppingResetRunnable = null
            stopOverlayExpanded = false
            stopOverlayStopping = false
            lastRenderedTaskLabel = null
        }
        renderedOverlayExpanded = null
        renderedOverlayStopping = null
        renderedOverlayQueuedCount = -1
        renderedOverlayDockedRight = null
        stopOverlayParams = null

        val existing = stopOverlayView ?: return
        stopOverlayView = null
        try {
            wm.removeViewImmediate(existing)
        } catch (_: Exception) {
            try { wm.removeView(existing) } catch (_: Exception) {}
        }
    }

    private fun scheduleAutoCollapse(label: String?, queuedCount: Int) {
        autoCollapseRunnable?.let { stopOverlayHandler.removeCallbacks(it) }
        val runnable = Runnable {
            if (stopOverlayExpanded && !stopOverlayStopping) {
                stopOverlayExpanded = false
                renderStopOverlay(
                    visible = stopOverlayExplicitVisible || hasKeepAwakeOwners(),
                    label = label ?: stopOverlayLabel,
                    queuedCount = stopOverlayQueuedCount
                )
            }
        }
        autoCollapseRunnable = runnable
        stopOverlayHandler.postDelayed(runnable, 4500L)
    }

    private fun buildCollapsedEdgeHandle(
        label: String?,
        queuedCount: Int,
        density: Float,
        screenWidth: Int,
        minY: Int,
        maxY: Int,
        params: WindowManager.LayoutParams,
        wm: WindowManager
    ): View {
        val innerRadius = 14f * density
        val radii = if (stopOverlayDockedRight) {
            floatArrayOf(innerRadius, innerRadius, 0f, 0f, 0f, 0f, innerRadius, innerRadius)
        } else {
            floatArrayOf(0f, 0f, innerRadius, innerRadius, innerRadius, innerRadius, 0f, 0f)
        }
        val bgColor = if (stopOverlayStopping) {
            Color.parseColor("#E6DC2626")
        } else {
            Color.parseColor("#CC991B1B")
        }
        val bg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadii = radii
            setColor(bgColor)
            setStroke((1f * density).toInt().coerceAtLeast(1), Color.parseColor("#88FFFFFF"))
        }

        val iconView = TextView(this).apply {
            text = if (stopOverlayStopping) "⏳" else "⏹"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            includeFontPadding = false
        }

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            background = bg
            elevation = 6f * density
            minimumWidth = (24 * density).toInt()
            minimumHeight = (54 * density).toInt()
            val padH = (6 * density).toInt()
            val padV = (10 * density).toInt()
            setPadding(padH, padV, padH, padV)
            contentDescription =
                if (!label.isNullOrBlank()) "Open stop controls for: $label" else "Open stop controls"
            addView(iconView)
            if (queuedCount > 0 && !stopOverlayStopping) {
                addView(
                    TextView(this@AgentAccessibilityService).apply {
                        text = "+$queuedCount"
                        setTextColor(Color.WHITE)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 9.5f)
                        typeface = Typeface.DEFAULT_BOLD
                        gravity = Gravity.CENTER
                        includeFontPadding = false
                        setPadding(0, (2 * density).toInt(), 0, 0)
                    }
                )
            }
        }

        val dragSlop = maxOf(ViewConfiguration.get(this).scaledTouchSlop, (10 * density).toInt())
        var initialX = params.x
        var initialY = params.y
        var initialTouchX = 0f
        var initialTouchY = 0f
        var moved = false

        container.setOnTouchListener { v, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    initialX = params.x
                    initialY = params.y
                    initialTouchX = event.rawX
                    initialTouchY = event.rawY
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - initialTouchX
                    val dy = event.rawY - initialTouchY
                    if (abs(dx) > dragSlop || abs(dy) > dragSlop) {
                        moved = true
                    }
                    if (moved) {
                        params.x = if (stopOverlayDockedRight) {
                            (initialX - dx.toInt()).coerceAtLeast(0)
                        } else {
                            (initialX + dx.toInt()).coerceAtLeast(0)
                        }
                        params.y = (initialY + dy.toInt()).coerceIn(minY, maxY)
                        try {
                            wm.updateViewLayout(v, params)
                        } catch (_: Exception) {}
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!moved) {
                        stopOverlayExpanded = true
                        renderStopOverlay(
                            visible = stopOverlayExplicitVisible || hasKeepAwakeOwners(),
                            label = stopOverlayLabel ?: label,
                            queuedCount = stopOverlayQueuedCount
                        )
                    } else {
                        stopOverlayDockedRight = event.rawX >= (screenWidth / 2f)
                        stopOverlayY = params.y
                        renderedOverlayDockedRight = null
                        renderStopOverlay(
                            visible = stopOverlayExplicitVisible || hasKeepAwakeOwners(),
                            label = stopOverlayLabel ?: label,
                            queuedCount = stopOverlayQueuedCount
                        )
                    }
                    true
                }
                MotionEvent.ACTION_CANCEL -> {
                    if (moved) {
                        params.x = 0
                        try { wm.updateViewLayout(v, params) } catch (_: Exception) {}
                    }
                    true
                }
                else -> false
            }
        }

        return container
    }

    private fun buildExpandedStopBar(label: String?, queuedCount: Int, density: Float): View {
        val barBg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = 22f * density
            setColor(Color.parseColor("#F01E293B"))
            setStroke((1.5f * density).toInt().coerceAtLeast(1), Color.parseColor("#88EF4444"))
        }

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = barBg
            elevation = 12f * density
            val pad = (6 * density).toInt()
            setPadding(pad, pad, pad, pad)
            contentDescription =
                if (!label.isNullOrBlank()) "Stop controls: $label" else "Stop task controls"
        }

        val stopBtn = createActionChip(
            text = if (stopOverlayStopping) "⏹ Stopping..." else "⏹ Stop",
            bgHex = "#DC2626",
            density = density
        ) {
            triggerEmergencyStopFromOverlay(clearQueue = false)
        }
        container.addView(stopBtn)

        if (queuedCount > 0 && !stopOverlayStopping) {
            val stopAllBtn = createActionChip(
                text = "🗑 All (+$queuedCount)",
                bgHex = "#D97706",
                density = density
            ) {
                triggerEmergencyStopFromOverlay(clearQueue = true)
            }.apply {
                val lp = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                )
                lp.marginStart = (6 * density).toInt()
                layoutParams = lp
            }
            container.addView(stopAllBtn)
        }

        val collapseBtn = createActionChip(
            text = "✕",
            bgHex = "#475569",
            density = density
        ) {
            stopOverlayExpanded = false
            renderStopOverlay(
                visible = stopOverlayExplicitVisible || hasKeepAwakeOwners(),
                label = stopOverlayLabel ?: label,
                queuedCount = stopOverlayQueuedCount
            )
        }.apply {
            val lp = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
            lp.marginStart = (6 * density).toInt()
            layoutParams = lp
        }
        container.addView(collapseBtn)

        return container
    }

    private fun createActionChip(
        text: String,
        bgHex: String,
        density: Float,
        onClick: () -> Unit
    ): TextView {
        val chipBg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = 16f * density
            setColor(Color.parseColor(bgHex))
        }
        return TextView(this).apply {
            this.text = text
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            typeface = Typeface.DEFAULT_BOLD
            isSingleLine = true
            background = chipBg
            val padH = (12 * density).toInt()
            val padV = (7 * density).toInt()
            setPadding(padH, padV, padH, padV)
            setOnClickListener { onClick() }
        }
    }

    private fun triggerEmergencyStopFromOverlay(clearQueue: Boolean) {
        android.util.Log.d("AgentAccessibility", "Stop overlay triggered by user (clearQueue=$clearQueue)")
        stopOverlayHandler.post {
            autoCollapseRunnable?.let { stopOverlayHandler.removeCallbacks(it) }
            autoCollapseRunnable = null
            stoppingResetRunnable?.let { stopOverlayHandler.removeCallbacks(it) }
            stoppingResetRunnable = null

            val noMoreQueued = clearQueue || stopOverlayQueuedCount <= 0
            Toast.makeText(
                this,
                if (clearQueue) "🛑 Stopping task & clearing queue..." else "⏹ Stopping active task...",
                Toast.LENGTH_SHORT
            ).show()

            MainActivity.dispatchEmergencyStop(this, clearQueue = clearQueue)

            if (noMoreQueued || !MainActivity.isDartReady || MainActivity.channelSink == null) {
                clearAllKeepAwake()
                MacroForegroundService.startListener(this)
            } else {
                stopOverlayStopping = true
                renderStopOverlay(
                    visible = true,
                    label = stopOverlayLabel,
                    queuedCount = stopOverlayQueuedCount
                )
                val resetRunnable = Runnable {
                    if (stopOverlayStopping) {
                        stopOverlayStopping = false
                        stopOverlayExpanded = false
                        renderStopOverlay(
                            visible = stopOverlayExplicitVisible || hasKeepAwakeOwners(),
                            label = stopOverlayLabel,
                            queuedCount = stopOverlayQueuedCount
                        )
                    }
                }
                stoppingResetRunnable = resetRunnable
                stopOverlayHandler.postDelayed(resetRunnable, 2500L)
            }
        }
    }

    /** Lock device screen (requires Android 9+ / API 28) */
    fun lockScreen(): Boolean {
        clearAllKeepAwake()
        clearUserInteractionState()
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            markAgentAction()
            performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
        } else {
            false
        }
    }

    /** Swipe gesture */
    fun swipe(startX: Float, startY: Float, endX: Float, endY: Float, durationMs: Long = 300): Boolean {
        val path = Path()
        path.moveTo(startX, startY)
        path.lineTo(endX, endY)
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, durationMs))
            .build()
        markAgentAction(durationMs)
        return dispatchGesture(gesture, null, null)
    }

    /** Long press at coordinates */
    fun longPressAt(x: Float, y: Float): Boolean {
        val path = Path()
        path.moveTo(x, y)
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, 1000))
            .build()
        markAgentAction(1000L)
        return dispatchGesture(gesture, null, null)
    }

    /** Get the currently focused app's package name */
    fun getCurrentPackage(): String? {
        var ownApplicationSeen = false
        var fallbackApplication: String? = null

        for (window in windows) {
            val root = window.root ?: continue
            val pkg = root.packageName?.toString()
            root.recycle()

            if (pkg == null || window.type != AccessibilityWindowInfo.TYPE_APPLICATION) {
                continue
            }

            // An active PrivateAgent application window is the main Flutter app.
            // Return it so TaskExecutor can press Home before taking its first dump.
            // The floating overlay is a system overlay, not an application window.
            if (window.isActive || window.isFocused) {
                return pkg
            }

            if (pkg == ownPackageName) {
                ownApplicationSeen = true
            } else if (fallbackApplication == null) {
                fallbackApplication = pkg
            }
        }

        return fallbackApplication ?: if (ownApplicationSeen) ownPackageName else null
    }
}
