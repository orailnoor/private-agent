package com.orailnoor.privateagent

import android.app.ActivityOptions
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * Owns the single shared cached [FlutterEngine] for both interactive UI
 * ([MainActivity]) and headless background execution ([MacroForegroundService],
 * [MacroWakeReceiver], [BootReceiver]).
 *
 * Keeping one shared engine alive inside the foreground service ensures Telegram
 * requests, persona routing, TaskQueue serialization, and scheduled routines run
 * immediately even when the screen is off or [MainActivity] is closed.
 */
object AgentEngineManager {
    private const val TAG = "AgentEngineManager"
    const val ENGINE_ID = "private_agent_engine"

    @Volatile
    var cachedEngine: FlutterEngine? = null
        private set

    fun ensureEngineRunningAsync(context: Context) {
        val existing = FlutterEngineCache.getInstance().get(ENGINE_ID) ?: cachedEngine
        if (existing != null &&
            existing.dartExecutor.isExecutingDart &&
            MainActivity.channelSink != null
        ) {
            return
        }
        val appCtx = context.applicationContext
        Handler(Looper.getMainLooper()).post {
            try {
                getOrCreateEngine(appCtx)
            } catch (e: Exception) {
                Log.e(TAG, "Failed to boot shared FlutterEngine asynchronously: ${e.message}", e)
            }
        }
    }

    fun getOrCreateEngine(context: Context): FlutterEngine {
        val appCtx = context.applicationContext
        val existing = FlutterEngineCache.getInstance().get(ENGINE_ID)
        if (existing != null) {
            cachedEngine = existing
            MainActivity.registerAccessibilityChannelIfNeeded(existing, appCtx)
            if (!existing.dartExecutor.isExecutingDart) {
                ensureLoaderReady(appCtx)
                Log.d(TAG, "Starting Dart entrypoint on cached FlutterEngine")
                existing.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint.createDefault()
                )
            }
            return existing
        }

        ensureLoaderReady(appCtx)
        Log.d(TAG, "Creating persistent cached FlutterEngine ($ENGINE_ID)")
        val created = FlutterEngine(appCtx)
        FlutterEngineCache.getInstance().put(ENGINE_ID, created)
        cachedEngine = created
        MainActivity.registerAccessibilityChannelIfNeeded(created, appCtx)
        created.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint.createDefault()
        )
        return created
    }

    private fun ensureLoaderReady(appCtx: Context) {
        val loader = FlutterInjector.instance().flutterLoader()
        if (!loader.initialized()) {
            loader.startInitialization(appCtx)
        }
        loader.ensureInitializationComplete(appCtx, null)
    }

    /**
     * Launches an Activity reliably across foreground, AccessibilityService,
     * and Android 14+ Background Activity Launch (BAL) boundaries.
     */
    fun launchActivitySafely(context: Context, intent: Intent): Boolean {
        val appCtx = context.applicationContext
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        MainActivity.currentActivity?.let { act ->
            try {
                act.startActivity(intent)
                return true
            } catch (e: Exception) {
                Log.w(TAG, "Activity startActivity failed: ${e.message}")
            }
        }

        AgentAccessibilityService.instance?.let { acc ->
            try {
                acc.startActivity(intent)
                return true
            } catch (e: Exception) {
                Log.w(TAG, "AccessibilityService startActivity failed: ${e.message}")
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                val options = ActivityOptions.makeBasic().apply {
                    setPendingIntentBackgroundActivityStartMode(
                        ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                    )
                }
                val pi = PendingIntent.getActivity(
                    appCtx,
                    (System.currentTimeMillis() and 0x7FFF).toInt(),
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    options.toBundle()
                )
                pi.send()
                return true
            } catch (e: Exception) {
                Log.w(TAG, "BAL PendingIntent.send failed: ${e.message}")
            }
        }

        return try {
            appCtx.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.e(TAG, "Fallback startActivity failed: ${e.message}")
            false
        }
    }

    /**
     * Brings an Activity to foreground reliably even when PrivateAgent is
     * paused in the background under Android 12–16 BAL restrictions.
     */
    fun launchActivityFromBackground(context: Context, intent: Intent): Boolean {
        val appCtx = context.applicationContext
        intent.addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
        )

        AgentAccessibilityService.instance?.let { acc ->
            try {
                acc.startActivity(intent)
                return true
            } catch (e: Exception) {
                Log.w(TAG, "AccessibilityService foreground launch failed: ${e.message}")
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                val options = ActivityOptions.makeBasic().apply {
                    setPendingIntentBackgroundActivityStartMode(
                        ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                    )
                }
                val pi = PendingIntent.getActivity(
                    appCtx,
                    (System.currentTimeMillis() and 0x7FFF).toInt(),
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    options.toBundle()
                )
                pi.send()
                return true
            } catch (e: Exception) {
                Log.w(TAG, "BAL PendingIntent foreground launch failed: ${e.message}")
            }
        }

        return launchActivitySafely(appCtx, intent)
    }
}
