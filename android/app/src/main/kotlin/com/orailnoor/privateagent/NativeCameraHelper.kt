package com.orailnoor.privateagent

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.media.ImageReader
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Size
import android.view.Surface
import androidx.core.content.ContextCompat
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Direct Camera2 still-photo capture helper supporting front/back lens selection,
 * flash control, AE/AF warm-up frames via lightweight offscreen preview surface,
 * and automatic workspace + Pictures/PrivateAgent persistence.
 */
object NativeCameraHelper {
    private const val CAPTURE_TIMEOUT_SECONDS = 12L

    fun takePhoto(
        context: Context,
        lens: String = "back",
        flash: String = "auto",
        quality: Int = 90
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        if (ContextCompat.checkSelfPermission(appCtx, Manifest.permission.CAMERA) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return mapOf(
                "success" to false,
                "errorCode" to "PERMISSION_DENIED",
                "error" to "Camera permission is not granted."
            )
        }

        val cameraManager = appCtx.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
            ?: return mapOf(
                "success" to false,
                "errorCode" to "CAMERA_UNAVAILABLE",
                "error" to "CameraManager unavailable on this device."
            )

        val targetFacing = if (lens.trim().equals("front", ignoreCase = true)) {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }

        val cameraId = selectCameraId(cameraManager, targetFacing)
            ?: return mapOf(
                "success" to false,
                "errorCode" to "CAMERA_UNAVAILABLE",
                "error" to "No matching ${lens.lowercase()} camera found."
            )

        val characteristics = cameraManager.getCameraCharacteristics(cameraId)
        val jpegSize = pickJpegSize(characteristics)
        val sensorOrientation = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
        val flashSupported = characteristics.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        val aeModes = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_MODES) ?: intArrayOf()

        val bgThread = HandlerThread("PrivateAgentCamera2").apply { start() }
        val bgHandler = Handler(bgThread.looper)

        var cameraDevice: CameraDevice? = null
        var captureSession: CameraCaptureSession? = null
        var imageReader: ImageReader? = null
        var previewSurface: Surface? = null
        var dummyTexture: SurfaceTexture? = null

        val completed = AtomicBoolean(false)
        val latch = CountDownLatch(1)
        val resultRef = AtomicReference<Map<String, Any?>>()

        fun finishWith(map: Map<String, Any?>) {
            if (completed.compareAndSet(false, true)) {
                resultRef.set(map)
                latch.countDown()
            }
        }

        try {
            imageReader = ImageReader.newInstance(jpegSize.width, jpegSize.height, ImageFormat.JPEG, 2)
            imageReader.setOnImageAvailableListener({ reader ->
                val img = try {
                    reader.acquireLatestImage()
                } catch (_: Exception) {
                    null
                } ?: return@setOnImageAvailableListener

                try {
                    val buffer = img.planes[0].buffer
                    val bytes = ByteArray(buffer.remaining())
                    buffer.get(bytes)
                    try { img.close() } catch (_: Exception) {}
                    val fileName = "IMG_${System.currentTimeMillis()}.jpg"
                    val (localPath, galleryUri) = NativeFileStorageHelper.saveCaptureToPicturesGallery(
                        appCtx,
                        bytes,
                        fileName
                    )
                    finishWith(
                        mapOf(
                            "success" to true,
                            "path" to localPath,
                            "uri" to galleryUri,
                            "fileName" to fileName,
                            "width" to jpegSize.width,
                            "height" to jpegSize.height,
                            "sizeBytes" to bytes.size,
                            "lens" to if (targetFacing == CameraCharacteristics.LENS_FACING_FRONT) "front" else "back"
                        )
                    )
                } catch (e: Exception) {
                    try { img.close() } catch (_: Exception) {}
                    finishWith(
                        mapOf(
                            "success" to false,
                            "errorCode" to "SAVE_ERROR",
                            "error" to "Failed to save captured photo: ${e.message}"
                        )
                    )
                }
            }, bgHandler)

            try {
                dummyTexture = SurfaceTexture(10).apply {
                    setDefaultBufferSize(640, 480)
                }
                previewSurface = Surface(dummyTexture)
            } catch (_: Exception) {
                previewSurface = null
            }

            val deviceCallback = object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    val surfaces = buildList {
                        previewSurface?.let { add(it) }
                        add(imageReader!!.surface)
                    }

                    val sessionCallback = object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(session: CameraCaptureSession) {
                            captureSession = session
                            try {
                                val ps = previewSurface
                                if (ps != null) {
                                    val previewReq = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                                        addTarget(ps)
                                        configureAeAndFlash(this, flash, flashSupported, aeModes)
                                        set(
                                            CaptureRequest.CONTROL_AF_MODE,
                                            CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
                                        )
                                    }.build()
                                    session.setRepeatingRequest(previewReq, null, bgHandler)
                                }

                                // Allow brief AE/AWB settle before snapping still frame
                                bgHandler.postDelayed({
                                    if (completed.get()) return@postDelayed
                                    try {
                                        try { session.stopRepeating() } catch (_: Exception) {}
                                        val stillReq = camera.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                                            addTarget(imageReader!!.surface)
                                            configureAeAndFlash(this, flash, flashSupported, aeModes)
                                            set(
                                                CaptureRequest.CONTROL_AF_MODE,
                                                CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
                                            )
                                            set(CaptureRequest.JPEG_QUALITY, quality.coerceIn(40, 100).toByte())
                                            set(CaptureRequest.JPEG_ORIENTATION, sensorOrientation)
                                        }.build()
                                        session.capture(stillReq, null, bgHandler)
                                    } catch (e: Exception) {
                                        finishWith(
                                            mapOf(
                                                "success" to false,
                                                "errorCode" to "CAPTURE_ERROR",
                                                "error" to "Still capture failed: ${e.message}"
                                            )
                                        )
                                    }
                                }, 550L)
                            } catch (e: Exception) {
                                finishWith(
                                    mapOf(
                                        "success" to false,
                                        "errorCode" to "SESSION_ERROR",
                                        "error" to "Preview setup failed: ${e.message}"
                                    )
                                )
                            }
                        }

                        override fun onConfigureFailed(session: CameraCaptureSession) {
                            finishWith(
                                mapOf(
                                    "success" to false,
                                    "errorCode" to "SESSION_CONFIGURE_FAILED",
                                    "error" to "Camera2 session configuration failed."
                                )
                            )
                        }
                    }

                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            val outputConfigs = surfaces.map { OutputConfiguration(it) }
                            val executor = Executor { cmd -> bgHandler.post(cmd) }
                            val sessionConfig = SessionConfiguration(
                                SessionConfiguration.SESSION_REGULAR,
                                outputConfigs,
                                executor,
                                sessionCallback
                            )
                            camera.createCaptureSession(sessionConfig)
                        } else {
                            @Suppress("DEPRECATION")
                            camera.createCaptureSession(surfaces, sessionCallback, bgHandler)
                        }
                    } catch (e: Exception) {
                        finishWith(
                            mapOf(
                                "success" to false,
                                "errorCode" to "SESSION_CREATE_ERROR",
                                "error" to "Could not create capture session: ${e.message}"
                            )
                        )
                    }
                }

                override fun onDisconnected(camera: CameraDevice) {
                    finishWith(
                        mapOf(
                            "success" to false,
                            "errorCode" to "CAMERA_DISCONNECTED",
                            "error" to "Camera disconnected before capture completed."
                        )
                    )
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    val code = if (error == CameraDevice.StateCallback.ERROR_CAMERA_DISABLED) {
                        "BACKGROUND_RESTRICTED"
                    } else {
                        "CAMERA_ERROR_$error"
                    }
                    finishWith(
                        mapOf(
                            "success" to false,
                            "errorCode" to code,
                            "error" to "Camera device error ($error)."
                        )
                    )
                }
            }

            cameraManager.openCamera(cameraId, deviceCallback, bgHandler)
            if (!latch.await(CAPTURE_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
                finishWith(
                    mapOf(
                        "success" to false,
                        "errorCode" to "TIMEOUT",
                        "error" to "Camera capture timed out after ${CAPTURE_TIMEOUT_SECONDS}s."
                    )
                )
            }
            return resultRef.get() ?: mapOf(
                "success" to false,
                "errorCode" to "UNKNOWN",
                "error" to "Camera capture failed without result."
            )
        } catch (cae: CameraAccessException) {
            val code = if (cae.reason == CameraAccessException.CAMERA_DISABLED) {
                "BACKGROUND_RESTRICTED"
            } else {
                "CAMERA_ACCESS_ERROR"
            }
            return mapOf(
                "success" to false,
                "errorCode" to code,
                "error" to "CameraAccessException (${cae.reason}): ${cae.message}"
            )
        } catch (se: SecurityException) {
            return mapOf(
                "success" to false,
                "errorCode" to "BACKGROUND_RESTRICTED",
                "error" to "SecurityException opening camera: ${se.message}"
            )
        } catch (e: Exception) {
            return mapOf(
                "success" to false,
                "errorCode" to "CAMERA_ERROR",
                "error" to "Camera error: ${e.message}"
            )
        } finally {
            try { captureSession?.close() } catch (_: Exception) {}
            try { cameraDevice?.close() } catch (_: Exception) {}
            try { imageReader?.close() } catch (_: Exception) {}
            try { previewSurface?.release() } catch (_: Exception) {}
            try { dummyTexture?.release() } catch (_: Exception) {}
            try { bgThread.quitSafely() } catch (_: Exception) {}
        }
    }

    private fun selectCameraId(manager: CameraManager, targetFacing: Int): String? {
        val ids = try { manager.cameraIdList } catch (_: Exception) { emptyArray() }
        for (id in ids) {
            val chars = manager.getCameraCharacteristics(id)
            if (chars.get(CameraCharacteristics.LENS_FACING) == targetFacing) {
                return id
            }
        }
        return ids.firstOrNull()
    }

    private fun pickJpegSize(characteristics: CameraCharacteristics): Size {
        val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        val sizes = map?.getOutputSizes(ImageFormat.JPEG)?.toList().orEmpty()
        if (sizes.isEmpty()) return Size(1280, 960)
        val preferred = sizes
            .filter { it.width * it.height <= 4096 * 3072 }
            .maxByOrNull { it.width * it.height }
        return preferred ?: sizes.minByOrNull { it.width * it.height } ?: Size(1280, 960)
    }

    private fun configureAeAndFlash(
        builder: CaptureRequest.Builder,
        flash: String,
        flashSupported: Boolean,
        aeModes: IntArray
    ) {
        val norm = flash.trim().lowercase()
        if (!flashSupported || norm == "off") {
            builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
            builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_OFF)
            return
        }
        if (norm == "on") {
            if (aeModes.contains(CaptureRequest.CONTROL_AE_MODE_ON_ALWAYS_FLASH)) {
                builder.set(
                    CaptureRequest.CONTROL_AE_MODE,
                    CaptureRequest.CONTROL_AE_MODE_ON_ALWAYS_FLASH
                )
            } else {
                builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_SINGLE)
            }
            return
        }
        if (aeModes.contains(CaptureRequest.CONTROL_AE_MODE_ON_AUTO_FLASH)) {
            builder.set(
                CaptureRequest.CONTROL_AE_MODE,
                CaptureRequest.CONTROL_AE_MODE_ON_AUTO_FLASH
            )
        } else {
            builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
        }
    }
}
