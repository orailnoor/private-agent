package com.orailnoor.privateagent

import android.Manifest
import android.app.ActivityManager
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.location.Geocoder
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.media.AudioManager
import android.media.MediaRecorder
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.provider.Settings
import androidx.core.content.ContextCompat
import java.io.File
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Hardware & telemetry bridge: audio clip capture, torch/flashlight,
 * GPS/network location + reverse geocoding, clipboard read/write,
 * ringer/DND controls, and live device telemetry snapshot.
 */
object NativeHardwareHelper {
    @Volatile
    private var isTorchOn = false
    @Volatile
    private var torchCallbackRegistered = false
    private val torchLock = Any()

    private val recordingLock = Any()
    @Volatile
    private var activeRecordingLatch: CountDownLatch? = null
    @Volatile
    private var activeRecordingAborted = false

    // ─── Flashlight / Torch ──────────────────────────────────────────────

    private fun ensureTorchCallback(cameraManager: CameraManager) {
        if (torchCallbackRegistered) return
        synchronized(torchLock) {
            if (torchCallbackRegistered) return
            try {
                cameraManager.registerTorchCallback(object : CameraManager.TorchCallback() {
                    override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
                        isTorchOn = enabled
                    }
                }, Handler(Looper.getMainLooper()))
                torchCallbackRegistered = true
            } catch (_: Exception) {}
        }
    }

    fun toggleFlashlight(context: Context, state: String = "toggle"): Map<String, Any?> {
        val appCtx = context.applicationContext
        val cm = appCtx.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
            ?: return mapOf("success" to false, "error" to "CameraManager unavailable.")
        ensureTorchCallback(cm)

        var targetCamId: String? = null
        try {
            for (id in cm.cameraIdList) {
                val chars = cm.getCameraCharacteristics(id)
                val hasFlash = chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
                if (!hasFlash) continue
                val facing = chars.get(CameraCharacteristics.LENS_FACING)
                if (facing == CameraCharacteristics.LENS_FACING_BACK) {
                    targetCamId = id
                    break
                }
                if (targetCamId == null) targetCamId = id
            }
        } catch (e: Exception) {
            return mapOf("success" to false, "error" to "Failed querying flashlight: ${e.message}")
        }

        val camId = targetCamId
            ?: return mapOf("success" to false, "error" to "No camera flash unit found on this device.")

        val desired = when (state.trim().lowercase()) {
            "on", "true", "enable" -> true
            "off", "false", "disable" -> false
            else -> !isTorchOn
        }

        return try {
            cm.setTorchMode(camId, desired)
            isTorchOn = desired
            mapOf("success" to true, "enabled" to desired)
        } catch (e: Exception) {
            mapOf("success" to false, "error" to "Failed setting flashlight mode: ${e.message}")
        }
    }

    // ─── Audio Recording ─────────────────────────────────────────────────

    fun recordAudio(context: Context, durationSeconds: Int = 10): Map<String, Any?> {
        val appCtx = context.applicationContext
        if (ContextCompat.checkSelfPermission(appCtx, Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return mapOf(
                "success" to false,
                "errorCode" to "PERMISSION_DENIED",
                "error" to "Microphone (RECORD_AUDIO) permission is not granted."
            )
        }

        val clampedSec = durationSeconds.coerceIn(1, 120)
        val audioDir = File(NativeFileStorageHelper.getWorkspaceRoot(appCtx), "audio").apply {
            if (!exists()) mkdirs()
        }
        val fileName = "REC_${System.currentTimeMillis()}.m4a"
        val outFile = File(audioDir, fileName)

        var recorder: MediaRecorder? = null
        val stopLatch = CountDownLatch(1)
        synchronized(recordingLock) {
            activeRecordingLatch?.countDown()
            activeRecordingAborted = false
            activeRecordingLatch = stopLatch
        }

        val startMs = System.currentTimeMillis()
        return try {
            recorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(appCtx)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
            recorder.apply {
                setAudioSource(MediaRecorder.AudioSource.MIC)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                setAudioEncodingBitRate(128000)
                setAudioSamplingRate(44100)
                setOutputFile(outFile.absolutePath)
                prepare()
                start()
            }

            stopLatch.await(clampedSec.toLong(), TimeUnit.SECONDS)

            try { recorder.stop() } catch (_: Exception) {}
            try { recorder.reset() } catch (_: Exception) {}
            try { recorder.release() } catch (_: Exception) {}
            recorder = null

            val elapsedSec = ((System.currentTimeMillis() - startMs) / 1000.0).coerceAtLeast(0.1)
            if (activeRecordingAborted && (!outFile.exists() || outFile.length() == 0L)) {
                return mapOf("success" to false, "errorCode" to "CANCELLED", "error" to "Audio recording cancelled.")
            }
            if (!outFile.exists() || outFile.length() == 0L) {
                return mapOf("success" to false, "errorCode" to "EMPTY_RECORDING", "error" to "Recorded audio file is empty.")
            }
            mapOf(
                "success" to true,
                "path" to outFile.absolutePath,
                "fileName" to fileName,
                "durationSeconds" to String.format(Locale.US, "%.1f", elapsedSec).toDouble(),
                "sizeBytes" to outFile.length()
            )
        } catch (se: SecurityException) {
            mapOf(
                "success" to false,
                "errorCode" to "BACKGROUND_RESTRICTED",
                "error" to "Android blocked microphone capture in background: ${se.message}"
            )
        } catch (e: Exception) {
            mapOf(
                "success" to false,
                "errorCode" to "RECORD_ERROR",
                "error" to "Audio recording failed: ${e.message}"
            )
        } finally {
            try { recorder?.release() } catch (_: Exception) {}
            synchronized(recordingLock) {
                if (activeRecordingLatch === stopLatch) {
                    activeRecordingLatch = null
                }
            }
        }
    }

    fun stopAudioRecording(): Boolean {
        synchronized(recordingLock) {
            activeRecordingAborted = true
            val latch = activeRecordingLatch
            if (latch != null) {
                latch.countDown()
                return true
            }
            return false
        }
    }

    // ─── Location & Reverse Geocoding ────────────────────────────────────

    @Suppress("MissingPermission")
    fun getLocation(
        context: Context,
        accuracy: String = "high",
        includeAddress: Boolean = true
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        val hasFine = ContextCompat.checkSelfPermission(appCtx, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        val hasCoarse = ContextCompat.checkSelfPermission(appCtx, Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        if (!hasFine && !hasCoarse) {
            return mapOf(
                "success" to false,
                "errorCode" to "PERMISSION_DENIED",
                "error" to "Location permission is not granted."
            )
        }

        val lm = appCtx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            ?: return mapOf("success" to false, "error" to "LocationManager unavailable.")

        val wantHigh = accuracy.trim().lowercase() != "balanced" && hasFine
        val provider = when {
            wantHigh && lm.isProviderEnabled(LocationManager.GPS_PROVIDER) -> LocationManager.GPS_PROVIDER
            lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) -> LocationManager.NETWORK_PROVIDER
            hasFine && lm.isProviderEnabled(LocationManager.GPS_PROVIDER) -> LocationManager.GPS_PROVIDER
            lm.isProviderEnabled(LocationManager.PASSIVE_PROVIDER) -> LocationManager.PASSIVE_PROVIDER
            else -> null
        }

        var resolvedLocation: Location? = null
        if (provider != null) {
            val locLatch = CountDownLatch(1)
            val locRef = AtomicReference<Location?>()
            val mainHandler = Handler(Looper.getMainLooper())
            val cancellationSignal = CancellationSignal()

            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val executor = Executor { cmd -> mainHandler.post(cmd) }
                    lm.getCurrentLocation(provider, cancellationSignal, executor) { loc ->
                        locRef.set(loc)
                        locLatch.countDown()
                    }
                    locLatch.await(8, TimeUnit.SECONDS)
                    cancellationSignal.cancel()
                    resolvedLocation = locRef.get()
                } else {
                    mainHandler.post {
                        try {
                            @Suppress("DEPRECATION")
                            lm.requestSingleUpdate(provider, object : LocationListener {
                                override fun onLocationChanged(location: Location) {
                                    locRef.set(location)
                                    locLatch.countDown()
                                }
                                @Deprecated("Deprecated in Java")
                                override fun onStatusChanged(p: String?, status: Int, extras: Bundle?) {}
                                override fun onProviderEnabled(p: String) {}
                                override fun onProviderDisabled(p: String) {
                                    locLatch.countDown()
                                }
                            }, Looper.getMainLooper())
                        } catch (_: Exception) {
                            locLatch.countDown()
                        }
                    }
                    locLatch.await(8, TimeUnit.SECONDS)
                    resolvedLocation = locRef.get()
                }
            } catch (_: Exception) {}
        }

        if (resolvedLocation == null) {
            val candidates = listOf(
                LocationManager.GPS_PROVIDER,
                LocationManager.NETWORK_PROVIDER,
                LocationManager.PASSIVE_PROVIDER
            )
            for (p in candidates) {
                val last = try { lm.getLastKnownLocation(p) } catch (_: Exception) { null }
                if (last != null && (resolvedLocation == null || last.time > resolvedLocation.time)) {
                    resolvedLocation = last
                }
            }
        }

        val loc = resolvedLocation ?: return mapOf(
            "success" to false,
            "error" to "Could not acquire location fix. Ensure GPS/Location services are enabled on the device."
        )

        var addressText: String? = null
        if (includeAddress && Geocoder.isPresent()) {
            addressText = reverseGeocode(appCtx, loc.latitude, loc.longitude)
        }

        return mapOf(
            "success" to true,
            "latitude" to loc.latitude,
            "longitude" to loc.longitude,
            "accuracyMeters" to loc.accuracy.toDouble(),
            "provider" to (loc.provider ?: provider ?: "unknown"),
            "timestamp" to loc.time,
            if (addressText != null) "address" to addressText else "address" to ""
        )
    }

    private fun reverseGeocode(context: Context, lat: Double, lon: Double): String? {
        return try {
            val geocoder = Geocoder(context, Locale.getDefault())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val latch = CountDownLatch(1)
                val out = AtomicReference<String?>()
                geocoder.getFromLocation(lat, lon, 1) { list ->
                    val addr = list.firstOrNull()
                    if (addr != null) {
                        val lines = (0..addr.maxAddressLineIndex).mapNotNull { addr.getAddressLine(it) }
                        out.set(lines.joinToString(", "))
                    }
                    latch.countDown()
                }
                latch.await(3, TimeUnit.SECONDS)
                out.get()
            } else {
                @Suppress("DEPRECATION")
                val list = geocoder.getFromLocation(lat, lon, 1)
                val addr = list?.firstOrNull()
                if (addr != null) {
                    (0..addr.maxAddressLineIndex).mapNotNull { addr.getAddressLine(it) }.joinToString(", ")
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    // ─── Clipboard ───────────────────────────────────────────────────────

    fun clipboardRead(context: Context): Map<String, Any?> {
        val appCtx = context.applicationContext
        val latch = CountDownLatch(1)
        val result = AtomicReference<Map<String, Any?>>()
        Handler(Looper.getMainLooper()).post {
            try {
                val cm = appCtx.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                val clip = cm?.primaryClip
                val text = if (clip != null && clip.itemCount > 0) {
                    clip.getItemAt(0).coerceToText(appCtx)?.toString() ?: ""
                } else {
                    ""
                }
                result.set(
                    mapOf(
                        "success" to true,
                        "text" to text,
                        "isEmpty" to text.isEmpty()
                    )
                )
            } catch (e: Exception) {
                result.set(
                    mapOf(
                        "success" to false,
                        "error" to "Clipboard read failed (Android 10+ restricts background clipboard reads unless app is focused): ${e.message}"
                    )
                )
            } finally {
                latch.countDown()
            }
        }
        latch.await(3, TimeUnit.SECONDS)
        return result.get() ?: mapOf("success" to false, "error" to "Clipboard read timed out.")
    }

    fun clipboardWrite(context: Context, text: String): Map<String, Any?> {
        val appCtx = context.applicationContext
        val latch = CountDownLatch(1)
        val result = AtomicReference<Map<String, Any?>>()
        Handler(Looper.getMainLooper()).post {
            try {
                val cm = appCtx.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                    ?: throw IllegalStateException("ClipboardManager unavailable")
                cm.setPrimaryClip(ClipData.newPlainText("PrivateAgent", text))
                result.set(mapOf("success" to true, "length" to text.length))
            } catch (e: Exception) {
                result.set(mapOf("success" to false, "error" to "Clipboard write failed: ${e.message}"))
            } finally {
                latch.countDown()
            }
        }
        latch.await(3, TimeUnit.SECONDS)
        return result.get() ?: mapOf("success" to false, "error" to "Clipboard write timed out.")
    }

    // ─── Ringer & Do Not Disturb ─────────────────────────────────────────

    fun setRingerMode(context: Context, mode: String): Map<String, Any?> {
        val appCtx = context.applicationContext
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            ?: return mapOf("success" to false, "error" to "AudioManager unavailable.")
        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        val norm = mode.trim().lowercase()
        val targetMode = when (norm) {
            "silent", "mute" -> AudioManager.RINGER_MODE_SILENT
            "vibrate" -> AudioManager.RINGER_MODE_VIBRATE
            else -> AudioManager.RINGER_MODE_NORMAL
        }
        if (targetMode == AudioManager.RINGER_MODE_SILENT &&
            nm != null && !nm.isNotificationPolicyAccessGranted
        ) {
            return mapOf(
                "success" to false,
                "needsPolicyAccess" to true,
                "error" to "Do Not Disturb Policy Access is required to switch to Silent mode. Grant it in Settings -> App Permissions."
            )
        }
        return try {
            am.ringerMode = targetMode
            mapOf("success" to true, "mode" to norm)
        } catch (se: SecurityException) {
            mapOf(
                "success" to false,
                "needsPolicyAccess" to true,
                "error" to "Notification Policy Access required: ${se.message}"
            )
        }
    }

    fun setDnd(context: Context, enabled: Boolean): Map<String, Any?> {
        val appCtx = context.applicationContext
        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return mapOf("success" to false, "error" to "NotificationManager unavailable.")
        if (!nm.isNotificationPolicyAccessGranted) {
            return mapOf(
                "success" to false,
                "needsPolicyAccess" to true,
                "error" to "Do Not Disturb Policy Access is not granted. Grant it in Settings -> App Permissions."
            )
        }
        return try {
            nm.setInterruptionFilter(
                if (enabled) NotificationManager.INTERRUPTION_FILTER_PRIORITY
                else NotificationManager.INTERRUPTION_FILTER_ALL
            )
            mapOf("success" to true, "enabled" to enabled)
        } catch (e: Exception) {
            mapOf("success" to false, "error" to "Failed setting DND: ${e.message}")
        }
    }

    // ─── Device Telemetry Snapshot ───────────────────────────────────────

    fun getDeviceStatus(context: Context): Map<String, Any?> {
        val appCtx = context.applicationContext

        val batIntent = appCtx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = batIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = batIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val batteryPct = if (level >= 0 && scale > 0) ((level * 100f) / scale).toInt() else -1
        val status = batIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        val plugged = when (batIntent?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) {
            BatteryManager.BATTERY_PLUGGED_AC -> "ac"
            BatteryManager.BATTERY_PLUGGED_USB -> "usb"
            BatteryManager.BATTERY_PLUGGED_WIRELESS -> "wireless"
            else -> "none"
        }
        val tempTenths = batIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0

        val cm = appCtx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val caps = cm?.activeNetwork?.let { cm.getNetworkCapabilities(it) }
        val networkType = when {
            caps == null -> "none"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }
        val hasInternet = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true

        val statFs = StatFs(Environment.getDataDirectory().path)
        val freeBytes = statFs.availableBytes
        val totalBytes = statFs.totalBytes

        val amMem = appCtx.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val memInfo = ActivityManager.MemoryInfo()
        amMem?.getMemoryInfo(memInfo)

        val audio = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        val mediaVol = audio?.let {
            val cur = it.getStreamVolume(AudioManager.STREAM_MUSIC)
            val max = it.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            (cur * 100) / max
        } ?: -1
        val ringerMode = when (audio?.ringerMode) {
            AudioManager.RINGER_MODE_SILENT -> "silent"
            AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
            AudioManager.RINGER_MODE_NORMAL -> "normal"
            else -> "unknown"
        }

        val rawBrightness = try {
            Settings.System.getInt(appCtx.contentResolver, Settings.System.SCREEN_BRIGHTNESS, -1)
        } catch (_: Exception) {
            -1
        }
        val brightnessPct = if (rawBrightness >= 0) ((rawBrightness * 100) / 255).coerceIn(0, 100) else -1

        val pm = appCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val km = appCtx.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        val dndEnabled = (nm?.currentInterruptionFilter ?: NotificationManager.INTERRUPTION_FILTER_ALL) !=
            NotificationManager.INTERRUPTION_FILTER_ALL

        return mapOf(
            "batteryPercent" to batteryPct,
            "isCharging" to isCharging,
            "powerSource" to plugged,
            "batteryTempC" to (tempTenths / 10.0),
            "networkType" to networkType,
            "isConnected" to hasInternet,
            "storageFreeGb" to String.format(Locale.US, "%.2f", freeBytes / (1024.0 * 1024.0 * 1024.0)).toDouble(),
            "storageTotalGb" to String.format(Locale.US, "%.2f", totalBytes / (1024.0 * 1024.0 * 1024.0)).toDouble(),
            "ramAvailableMb" to (memInfo.availMem / (1024L * 1024L)),
            "ramTotalMb" to (memInfo.totalMem / (1024L * 1024L)),
            "mediaVolumePercent" to mediaVol,
            "brightnessPercent" to brightnessPct,
            "ringerMode" to ringerMode,
            "dndEnabled" to dndEnabled,
            "flashlightOn" to isTorchOn,
            "screenInteractive" to (pm?.isInteractive == true),
            "screenLocked" to (km?.isKeyguardLocked == true),
            "safFolderCount" to NativeFileStorageHelper.getSafFolders(appCtx).size
        )
    }
}
