package com.devcatstudios.devfriend.inspector

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.util.Log

/**
 * User-approved MediaProjection capture at full screen resolution, so frame pixel (x, y) == screen
 * pixel (x, y). One VirtualDisplay per projection (required on Android 14+); rotation resizes it.
 * Frames are copied at most every [minIntervalMs] and only while [active] (picker/magnifier visible).
 * Frames stay in memory and are never saved.
 */
class ScreenCapture(
    private val context: Context,
    private val onFrame: () -> Unit,
    private val onStopped: (reason: String) -> Unit,
    private val onVisibility: (Boolean) -> Unit,
) {
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var reader: ImageReader? = null
    private val thread = HandlerThread("df-capture").apply { start() }
    private val bg = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())
    private val lock = Any()
    private var frame: Bitmap? = null
    private var width = 0
    private var height = 0
    private var dpi = 0
    @Volatile private var lastCopy = 0L
    @Volatile var frameTimeMs = 0L
        private set
    @Volatile var active = false
        set(value) {
            field = value
            try {
                display?.surface = if (value) reader?.surface else null // stop rendering when not needed
            } catch (e: Exception) {
                Log.w(TAG, "setSurface: $e")
            }
        }
    @Volatile var contentVisible = true
        private set
    var minIntervalMs = 90L
    private var released = false

    companion object {
        private const val TAG = "DfInspectorCapture"
    }

    val isStarted get() = projection != null

    /** Must be called after the service is foreground with the mediaProjection type. */
    fun start(resultCode: Int, data: Intent, w: Int, h: Int, densityDpi: Int) {
        val mpm = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val p = mpm.getMediaProjection(resultCode, data) ?: throw IllegalStateException("Capture consent is no longer valid")
        projection = p
        p.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                main.post { if (!released) onStopped("CAPTURE_STOPPED") }
            }

            override fun onCapturedContentVisibilityChanged(isVisible: Boolean) {
                contentVisible = isVisible
                main.post { onVisibility(isVisible) }
            }
        }, main)
        width = w
        height = h
        dpi = densityDpi
        val r = newReader(w, h)
        reader = r
        display = p.createVirtualDisplay(
            "devfriend-inspector", w, h, densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, if (active) r.surface else null, null, bg,
        )
    }

    private fun newReader(w: Int, h: Int): ImageReader {
        val r = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2)
        r.setOnImageAvailableListener({ rd ->
            val img = try { rd.acquireLatestImage() } catch (e: Exception) { null } ?: return@setOnImageAvailableListener
            try {
                val now = SystemClock.uptimeMillis()
                if (!active || now - lastCopy < minIntervalMs) return@setOnImageAvailableListener
                lastCopy = now
                val plane = img.planes[0]
                val rowPixels = plane.rowStride / plane.pixelStride
                synchronized(lock) {
                    var bmp = frame
                    if (bmp == null || bmp.width != rowPixels || bmp.height != img.height) {
                        bmp?.recycle()
                        bmp = Bitmap.createBitmap(rowPixels, img.height, Bitmap.Config.ARGB_8888)
                        frame = bmp
                    }
                    plane.buffer.rewind()
                    bmp!!.copyPixelsFromBuffer(plane.buffer)
                    frameTimeMs = now
                }
                main.post(onFrame)
            } catch (e: Exception) {
                Log.w(TAG, "frame copy failed: $e")
            } finally {
                img.close()
            }
        }, bg)
        return r
    }

    /** Rotation / size change: keep the 1:1 mapping between frame and screen pixels. */
    fun resize(w: Int, h: Int, densityDpi: Int) {
        if (projection == null || (w == width && h == height && densityDpi == dpi)) return
        width = w
        height = h
        dpi = densityDpi
        val old = reader
        val r = newReader(w, h)
        reader = r
        try {
            display?.resize(w, h, densityDpi)
            display?.surface = if (active) r.surface else null
        } catch (e: Exception) {
            Log.w(TAG, "resize: $e")
        }
        synchronized(lock) {
            frame?.recycle()
            frame = null
            frameTimeMs = 0
        }
        old?.close()
    }

    /** Runs [block] with the latest frame (or null) under the frame lock. Keep it short. */
    fun <T> withFrame(block: (Bitmap?, Int, Int) -> T): T = synchronized(lock) {
        val f = frame
        block(if (f != null && !f.isRecycled) f else null, width, height)
    }

    fun release() {
        if (released) return
        released = true
        active = false
        try { display?.release() } catch (_: Exception) {}
        try { reader?.close() } catch (_: Exception) {}
        try { projection?.stop() } catch (_: Exception) {}
        display = null
        reader = null
        projection = null
        synchronized(lock) {
            frame?.recycle()
            frame = null
        }
        thread.quitSafely()
    }
}
