package com.devcatstudios.devfriend.inspector

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.app.AppOpsManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.hardware.display.DisplayManager
import android.hardware.input.InputManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import com.devcatstudios.devfriend.R
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Floating inspector (UI-01). Native Android Views in TYPE_APPLICATION_OVERLAY windows:
 * a movable edge-docking bubble, an expandable toolbar and a full-screen tool layer.
 * Foreground service: `specialUse` while only the overlay runs; promoted to `mediaProjection` only after
 * the user approves screen capture (Android 14+ rule). START_NOT_STICKY: never restarts by itself.
 */
class OverlayService : Service(), ToolLayerView.Host {
    companion object {
        private const val TAG = "DfInspector"
        const val ACTION_START = "devfriend.inspector.START"
        const val ACTION_STOP = "devfriend.inspector.STOP"
        const val ACTION_CAPTURE_RESULT = "devfriend.inspector.CAPTURE_RESULT"
        const val ACTION_CAPTURE_DENIED = "devfriend.inspector.CAPTURE_DENIED"
        const val EXTRA_OPTIONS = "options"
        private const val EXTRA_CODE = "code"
        private const val EXTRA_DATA = "data"
        private const val CHANNEL = "devfriend_inspector"
        private const val NOTIF_ID = 0x1D5E

        @Volatile var isRunning = false
            private set
        @Volatile var captureActive = false
            private set
        /** The live service (main thread only), so Stop from Flutter can tear down synchronously. */
        private var instance: OverlayService? = null

        /** Stops the toolbox now if it runs in this process; safe to call repeatedly. Returns true if it was running. */
        fun stopNow(ctx: Context): Boolean {
            val s = instance
            if (s != null) {
                s.teardown(InspectorState.STATE_IDLE, null)
                return true
            }
            if (isRunning) ctx.startService(Intent(ctx, OverlayService::class.java).setAction(ACTION_STOP))
            return false
        }

        fun deliverConsent(ctx: Context, code: Int, data: Intent) {
            ctx.startService(Intent(ctx, OverlayService::class.java).setAction(ACTION_CAPTURE_RESULT).putExtra(EXTRA_CODE, code).putExtra(EXTRA_DATA, data))
        }

        fun consentDenied(ctx: Context) {
            ctx.startService(Intent(ctx, OverlayService::class.java).setAction(ACTION_CAPTURE_DENIED))
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private lateinit var wm: WindowManager
    private var options = OverlayOptions()
    private var tool = "ruler"
    private var minimized = false
    private var interact = false // "Use app": tool layer passes touches through
    private var refAdjust = false

    private var bubble: BubbleView? = null
    private var bubbleParams: WindowManager.LayoutParams? = null
    private var toolbar: LinearLayout? = null
    private var toolbarParams: WindowManager.LayoutParams? = null
    private var toolbarShown = false
    private var layer: ToolLayerView? = null
    private var layerParams: WindowManager.LayoutParams? = null
    private var status: TextView? = null
    private var contextRow: LinearLayout? = null
    private val toolButtons = mutableMapOf<String, Button>()
    private var interactButton: Button? = null

    override var capture: ScreenCapture? = null
        private set
    private var pickRequestedAt = 0L
    private var appOps: AppOpsManager? = null
    private val opListener = AppOpsManager.OnOpChangedListener { _, _ -> main.postDelayed({ checkOverlayPermission() }, 300) }
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) {
            if (displayId == Display.DEFAULT_DISPLAY) onDisplayChanged()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        wm = getSystemService(WINDOW_SERVICE) as WindowManager
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            when (intent?.action) {
                ACTION_START -> handleStart(OverlayOptions.fromBundle(intent.getBundleExtra(EXTRA_OPTIONS)))
                ACTION_STOP -> { teardown(InspectorState.STATE_IDLE, null); return START_NOT_STICKY }
                ACTION_CAPTURE_RESULT -> {
                    @Suppress("DEPRECATION")
                    val data: Intent? = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(EXTRA_DATA, Intent::class.java) else intent.getParcelableExtra(EXTRA_DATA)
                    if (isRunning && data != null) startCapture(intent.getIntExtra(EXTRA_CODE, 0), data)
                }
                ACTION_CAPTURE_DENIED -> if (isRunning) {
                    InspectorState.update(currentState(), tool, "CAPTURE_DENIED")
                    setStatus("Screen capture was not allowed. Ruler, grid and reference still work.")
                }
                else -> if (!isRunning) { stopSelf(); return START_NOT_STICKY }
            }
        } catch (e: Exception) {
            Log.e(TAG, "onStartCommand failed", e)
            teardown(InspectorState.STATE_ERROR, "START_FAILED")
        }
        return START_NOT_STICKY
    }

    // ── Lifecycle ───────────────────────────────────────────────

    private fun handleStart(opts: OverlayOptions) {
        if (!Settings.canDrawOverlays(this)) {
            // Must still call startForeground after startForegroundService, then stop.
            goForeground(false)
            teardown(InspectorState.STATE_ERROR, "OVERLAY_PERMISSION")
            return
        }
        options = opts
        goForeground(false)
        if (!isRunning) {
            isRunning = true
            createWindows()
            appOps = getSystemService(APP_OPS_SERVICE) as AppOpsManager
            appOps?.startWatchingMode(AppOpsManager.OPSTR_SYSTEM_ALERT_WINDOW, packageName, opListener)
            (getSystemService(DISPLAY_SERVICE) as DisplayManager).registerDisplayListener(displayListener, main)
        }
        applyOptions()
        selectTool(opts.initialTool)
    }

    private fun goForeground(withCapture: Boolean) {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Floating inspector", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shown while the DevFriend floating toolbox is running"
            })
        }
        val stop = PendingIntent.getService(this, 1, Intent(this, OverlayService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 2, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
        val n = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_devfriend)
            .setContentTitle("Floating inspector running")
            .setContentText(if (withCapture) "Screen capture is on for colour picking. Tap Stop to end." else "Ruler, grid and tools over other apps. Tap Stop to remove.")
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Stop", stop).build())
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            if (withCapture) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            startForeground(NOTIF_ID, n, type)
        } else {
            startForeground(NOTIF_ID, n)
        }
    }

    private fun teardown(finalState: String, error: String?) {
        val wasRunning = isRunning
        isRunning = false
        minimized = false
        pickRequestedAt = 0L
        main.removeCallbacksAndMessages(null)
        stopCapture(report = false)
        listOfNotNull(layer, toolbar, bubble).forEach { v ->
            try { wm.removeViewImmediate(v) } catch (_: Exception) {}
        }
        layer?.refBitmap?.recycle()
        layer = null
        toolbar = null
        bubble = null
        toolbarShown = false
        try { appOps?.stopWatchingMode(opListener) } catch (_: Exception) {}
        appOps = null
        if (wasRunning) try { (getSystemService(DISPLAY_SERVICE) as DisplayManager).unregisterDisplayListener(displayListener) } catch (_: Exception) {}
        InspectorState.update(finalState, null, error)
        try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
        stopSelf()
    }

    override fun onDestroy() {
        if (isRunning) teardown(InspectorState.STATE_IDLE, null)
        if (instance === this) instance = null
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    private fun checkOverlayPermission() {
        if (isRunning && !Settings.canDrawOverlays(this)) teardown(InspectorState.STATE_INTERRUPTED, "OVERLAY_REVOKED")
    }

    private fun currentState(): String = when {
        !isRunning -> InspectorState.STATE_IDLE
        minimized -> InspectorState.STATE_MINIMIZED
        captureActive -> InspectorState.STATE_CAPTURE
        else -> InspectorState.STATE_RUNNING
    }

    private fun report(error: String? = null) = InspectorState.update(currentState(), tool, error)

    // ── Windows ─────────────────────────────────────────────────

    private fun overlayParams(w: Int, h: Int, touchable: Boolean): WindowManager.LayoutParams {
        var flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
        if (!touchable) flags = flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        return WindowManager.LayoutParams(w, h, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, flags, PixelFormat.TRANSLUCENT).apply {
            gravity = Gravity.TOP or Gravity.START
            if (Build.VERSION.SDK_INT >= 30) layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        }
    }

    private fun screenSize(): Pair<Int, Int> {
        return if (Build.VERSION.SDK_INT >= 30) {
            val b = wm.currentWindowMetrics.bounds
            b.width() to b.height()
        } else {
            val m = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(m)
            m.widthPixels to m.heightPixels
        }
    }

    private fun dpi(): Int = resources.displayMetrics.densityDpi

    private fun createWindows() {
        val (sw, sh) = screenSize()
        // Tool layer (below the controls)
        val l = ToolLayerView(this, this)
        l.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val lp = overlayParams(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT, true)
        lp.flags = lp.flags or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        wm.addView(l, lp)
        layer = l
        layerParams = lp
        // Toolbar (built now, shown on demand)
        toolbar = buildToolbar()
        // Bubble
        val size = dp(56)
        val b = BubbleView(this)
        val bp = overlayParams(size, size, true)
        bp.x = sw - size - dp(4)
        bp.y = (sh * 0.35f).roundToInt()
        installBubbleTouch(b, bp)
        wm.addView(b, bp)
        bubble = b
        bubbleParams = bp
        showToolbar(true)
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun installBubbleTouch(b: BubbleView, p: WindowManager.LayoutParams) {
        val slop = ViewConfiguration.get(this).scaledTouchSlop
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var moved = false
        b.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { downX = e.rawX; downY = e.rawY; startX = p.x; startY = p.y; moved = false }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (abs(dx) > slop || abs(dy) > slop) moved = true
                    if (moved) {
                        val (sw, sh) = screenSize()
                        p.x = (startX + dx).roundToInt().coerceIn(0, sw - p.width)
                        p.y = (startY + dy).roundToInt().coerceIn(0, sh - p.height)
                        safeUpdate(b, p)
                        if (toolbarShown) positionToolbar()
                    }
                }
                MotionEvent.ACTION_UP -> if (moved) dockBubble() else b.performClick()
            }
            true
        }
        b.setOnClickListener { if (minimized) restore() else showToolbar(!toolbarShown) }
    }

    /** Snap to the nearest vertical edge with a short animation. */
    private fun dockBubble() {
        val b = bubble ?: return
        val p = bubbleParams ?: return
        val (sw, _) = screenSize()
        val target = if (p.x + p.width / 2 < sw / 2) dp(4) else sw - p.width - dp(4)
        ValueAnimator.ofInt(p.x, target).apply {
            duration = 180
            addUpdateListener {
                p.x = it.animatedValue as Int
                safeUpdate(b, p)
                if (toolbarShown) positionToolbar()
            }
            start()
        }
    }

    private fun safeUpdate(v: View, p: WindowManager.LayoutParams) {
        try { if (v.isAttachedToWindow) wm.updateViewLayout(v, p) } catch (e: Exception) { Log.w(TAG, "update: $e") }
    }

    private fun button(label: String, desc: String, onClick: () -> Unit): Button = Button(this).apply {
        text = label
        isAllCaps = false
        textSize = 13f
        minWidth = dp(48)
        minimumWidth = dp(48)
        minHeight = dp(48)
        minimumHeight = dp(48)
        setPadding(dp(8), 0, dp(8), 0)
        contentDescription = desc
        setTextColor(Color.WHITE)
        background = GradientDrawable().apply { cornerRadius = dp(10).toFloat(); setColor(0xFF223047.toInt()) }
        setOnClickListener { onClick() }
        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(48)).apply { setMargins(dp(3), dp(3), dp(3), dp(3)) }
    }

    private fun row(): LinearLayout = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }

    private fun buildToolbar(): LinearLayout {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(6), dp(6), dp(6), dp(6))
            background = GradientDrawable().apply { cornerRadius = dp(16).toFloat(); setColor(0xF0101620.toInt()) }
        }
        val tools = row()
        for ((id, label) in listOf("ruler" to "Ruler", "picker" to "Color", "grid" to "Grid", "magnifier" to "Zoom", "reference" to "Ref")) {
            val b = button(label, "${label} tool") { selectTool(id) }
            toolButtons[id] = b
            tools.addView(b)
        }
        root.addView(tools)
        val ctx = row()
        contextRow = ctx
        root.addView(ctx)
        status = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 13f
            setPadding(dp(6), dp(2), dp(6), dp(4))
            maxWidth = dp(320)
        }
        root.addView(status)
        val controls = row()
        interactButton = button("Use app", "Let touches reach the app underneath") { toggleInteract() }
        controls.addView(interactButton)
        controls.addView(button("Minimize", "Minimize to the bubble") { minimize() })
        controls.addView(button("Close", "Hide this toolbar") { showToolbar(false) })
        controls.addView(button("Stop", "Stop the floating inspector") { teardown(InspectorState.STATE_IDLE, null) }.apply {
            background = GradientDrawable().apply { cornerRadius = dp(10).toFloat(); setColor(0xFFB91C1C.toInt()) }
        })
        root.addView(controls)
        return root
    }

    private fun showToolbar(show: Boolean) {
        val t = toolbar ?: return
        if (show && !toolbarShown) {
            val p = overlayParams(WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT, true)
            toolbarParams = p
            try {
                wm.addView(t, p)
                toolbarShown = true
            } catch (e: Exception) {
                Log.w(TAG, "toolbar: $e")
            }
            positionToolbar()
        } else if (!show && toolbarShown) {
            try { wm.removeViewImmediate(t) } catch (_: Exception) {}
            toolbarShown = false
        }
        bubble?.expanded = toolbarShown
    }

    private fun positionToolbar() {
        val t = toolbar ?: return
        val p = toolbarParams ?: return
        val bp = bubbleParams ?: return
        val (sw, sh) = screenSize()
        t.measure(View.MeasureSpec.makeMeasureSpec(sw - dp(16), View.MeasureSpec.AT_MOST), View.MeasureSpec.UNSPECIFIED)
        val w = t.measuredWidth
        val h = t.measuredHeight
        val leftDock = bp.x + bp.width / 2 < sw / 2
        p.x = if (leftDock) dp(8) else max(dp(8), sw - w - dp(8))
        val below = bp.y + bp.height + dp(8)
        p.y = if (below + h < sh - dp(24)) below else max(dp(24), bp.y - h - dp(8))
        safeUpdate(t, p)
    }

    private fun setStatus(s: String) {
        status?.text = s
    }

    // ── Tools ───────────────────────────────────────────────────

    private fun needsCapture(t: String) = t == "picker" || t == "magnifier"

    private fun selectTool(t: String) {
        tool = t
        refAdjust = false
        interact = false
        val l = layer ?: return
        l.tool = t
        for ((id, b) in toolButtons) {
            (b.background as? GradientDrawable)?.setColor(if (id == t) ACCENT else 0xFF223047.toInt())
        }
        buildContextRow()
        updateLayerTouch()
        capture?.active = needsCapture(t) && !minimized
        when (t) {
            "ruler" -> setStatus(l.measurementText())
            "grid" -> setStatus("Grid ${l.gridSpacingDp} dp · touches pass through to the app")
            "reference" -> setStatus(if (l.refBitmap == null) "No reference image. Choose one in DevFriend before starting." else "Reference overlay · tap Adjust to move or pinch to scale")
            else -> setStatus(if (capture?.isStarted == true) "Drag to inspect. Tap Pick to save the colour." else "Screen capture needed for this tool: tap Allow capture")
        }
        l.invalidate()
        report()
        if (toolbarShown) positionToolbar()
    }

    private fun buildContextRow() {
        val r = contextRow ?: return
        val l = layer ?: return
        r.removeAllViews()
        when (tool) {
            "ruler" -> {
                r.addView(button(if (l.rectMode) "Line" else "Rect", "Switch between rectangle and two-point line") {
                    l.rectMode = !l.rectMode; l.invalidate(); buildContextRow(); setStatus(l.measurementText())
                })
                r.addView(button("Copy", "Copy the measurement") { copy(l.measurementText()) })
            }
            "grid" -> {
                r.addView(button("−", "Smaller grid spacing") { l.gridSpacingDp = max(2, l.gridSpacingDp - 2); l.invalidate(); setStatus("Grid ${l.gridSpacingDp} dp") })
                r.addView(button("+", "Larger grid spacing") { l.gridSpacingDp = minOf(200, l.gridSpacingDp + 2); l.invalidate(); setStatus("Grid ${l.gridSpacingDp} dp") })
                r.addView(button(if (l.centerLines) "Centre off" else "Centre on", "Toggle centre lines") { l.centerLines = !l.centerLines; l.invalidate(); buildContextRow() })
            }
            "picker" -> {
                if (capture?.isStarted != true) r.addView(button("Allow capture", "Allow screen capture for colour picking") { requestCaptureFromOverlay() })
                else {
                    r.addView(button("Pick", "Save the colour under the crosshair") { requestPick() })
                    r.addView(button("Copy", "Copy the colour value") { l.sampled?.let { copy(ToolLayerView.hex(it)) } ?: setStatus(l.sampleProblem ?: "No colour") })
                }
            }
            "magnifier" -> {
                if (capture?.isStarted != true) r.addView(button("Allow capture", "Allow screen capture for the magnifier") { requestCaptureFromOverlay() })
                r.addView(button("−", "Less magnification") { l.zoom = max(2, l.zoom - 1); l.invalidate() })
                r.addView(button("+", "More magnification") { l.zoom = minOf(8, l.zoom + 1); l.invalidate() })
            }
            "reference" -> {
                r.addView(button(if (refAdjust) "Lock" else "Adjust", "Move or scale the reference image") { refAdjust = !refAdjust; updateLayerTouch(); buildContextRow() })
                r.addView(button("Fade", "Less opaque") { l.refOpacity = (l.refOpacity - 0.1f).coerceIn(0f, 1f); l.invalidate(); setStatus("Opacity ${(l.refOpacity * 100).roundToInt()}%") })
                r.addView(button("Solid", "More opaque") { l.refOpacity = (l.refOpacity + 0.1f).coerceIn(0f, 1f); l.invalidate(); setStatus("Opacity ${(l.refOpacity * 100).roundToInt()}%") })
                r.addView(button("Reset", "Reset position, scale and opacity") { l.fitReference(); l.refOpacity = options.referenceOpacity; l.invalidate() })
            }
        }
    }

    /** Passive layers do not take touches; Android 12+ only passes touches through overlays at ≤ 0.8 opacity. */
    private fun updateLayerTouch() {
        val l = layer ?: return
        val p = layerParams ?: return
        val passive = tool == "grid" || (tool == "reference" && !refAdjust) || interact
        p.flags = if (passive) p.flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE else p.flags and WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE.inv()
        p.alpha = if (passive && Build.VERSION.SDK_INT >= 31) {
            (getSystemService(INPUT_SERVICE) as InputManager).maximumObscuringOpacityForTouch.coerceAtMost(1f)
        } else 1f
        safeUpdate(l, p)
        interactButton?.text = if (interact) "Inspect" else "Use app"
        interactButton?.visibility = if (tool == "grid" || tool == "reference") View.GONE else View.VISIBLE
    }

    private fun toggleInteract() {
        interact = !interact
        updateLayerTouch()
        setStatus(if (interact) "Touches now reach the app. Tap Inspect to measure again." else "Inspect mode")
    }

    private fun minimize() {
        minimized = true
        showToolbar(false)
        layer?.visibility = View.GONE
        capture?.active = false
        report()
    }

    private fun restore() {
        minimized = false
        layer?.visibility = View.VISIBLE
        capture?.active = needsCapture(tool)
        showToolbar(true)
        report()
    }

    private fun applyOptions() {
        val l = layer ?: return
        l.gridSpacingDp = options.gridSpacingDp
        l.gridColor = options.gridColor
        l.gridOpacity = options.gridOpacity
        l.zoom = options.magnification
        l.refOpacity = options.referenceOpacity
        val path = options.referenceImagePath
        if (path != null && l.refBitmap == null) {
            try {
                val (sw, sh) = screenSize()
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, bounds)
                var sample = 1
                while (bounds.outWidth / (sample * 2) >= sw && bounds.outHeight / (sample * 2) >= sh) sample *= 2
                l.refBitmap = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
                l.post { l.fitReference() }
            } catch (e: Exception) {
                Log.w(TAG, "reference decode: $e")
            }
        }
    }

    private fun copy(s: String) {
        try {
            (getSystemService(CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("DevFriend", s))
            setStatus("Copied: $s")
        } catch (e: Exception) {
            setStatus("Could not copy")
        }
    }

    // ── Capture ─────────────────────────────────────────────────

    private fun requestCaptureFromOverlay() {
        try {
            CaptureConsentActivity.launch(this)
        } catch (e: Exception) {
            setStatus("Open DevFriend to allow screen capture.")
            report("NO_ACTIVITY")
        }
    }

    private fun startCapture(code: Int, data: Intent) {
        if (capture?.isStarted == true) return
        try {
            goForeground(true) // Android 14+: promote only after consent
            val (sw, sh) = screenSize()
            val c = ScreenCapture(this, onFrame = { onFrame() }, onStopped = { reason -> onCaptureStopped(reason) }, onVisibility = { layer?.invalidate() })
            capture = c
            c.active = needsCapture(tool) && !minimized
            c.start(code, data, sw, sh, dpi())
            captureActive = true
            buildContextRow()
            setStatus("Screen capture on. Drag the crosshair; protected screens show as unavailable.")
            report()
        } catch (e: Exception) {
            Log.e(TAG, "capture start failed", e)
            capture?.release()
            capture = null
            captureActive = false
            try { goForeground(false) } catch (_: Exception) {}
            setStatus("Screen capture could not start.")
            report("CAPTURE_UNAVAILABLE")
        }
    }

    private fun onCaptureStopped(reason: String) {
        stopCapture(report = false)
        if (isRunning) {
            buildContextRow()
            setStatus("Screen capture ended. Tap Allow capture to start it again.")
            report(reason)
        }
    }

    private fun stopCapture(report: Boolean) {
        val c = capture ?: return
        capture = null
        captureActive = false
        c.release()
        if (isRunning) try { goForeground(false) } catch (_: Exception) {}
        if (report) report()
        layer?.invalidate()
    }

    private fun onFrame() {
        val l = layer ?: return
        if (tool == "picker" || tool == "magnifier") l.invalidate()
        if (pickRequestedAt > 0 && (capture?.frameTimeMs ?: 0) >= pickRequestedAt + 60) {
            pickRequestedAt = 0
            l.post { completePick() }
        }
    }

    /** Waits for a frame captured after the tap so the sample reflects the current screen. */
    private fun requestPick() {
        val at = SystemClock.uptimeMillis()
        pickRequestedAt = at
        setStatus("Sampling…")
        // A static screen produces no new frames; then the latest frame is still current.
        main.postDelayed({
            if (pickRequestedAt == at) {
                pickRequestedAt = 0
                completePick()
            }
        }, 450)
    }

    private fun completePick() {
        val l = layer ?: return
        val c = l.sampled
        if (c == null) {
            setStatus(l.sampleProblem ?: "Capture unavailable for this screen")
            return
        }
        InspectorState.addPicked(c)
        setStatus("Picked ${ToolLayerView.hex(c)} · saved to DevFriend colour history")
    }

    private fun onDisplayChanged() {
        if (!isRunning) return
        val (sw, sh) = screenSize()
        capture?.resize(sw, sh, dpi())
        bubbleParams?.let { p ->
            p.x = p.x.coerceIn(0, max(0, sw - p.width))
            p.y = p.y.coerceIn(0, max(0, sh - p.height))
            bubble?.let { safeUpdate(it, p) }
            dockBubble()
        }
        layer?.post { layer?.clampToBounds(); layer?.invalidate() }
        if (toolbarShown) positionToolbar()
    }

    // ── ToolLayerView.Host ──────────────────────────────────────

    override fun avoidRects(): List<Rect> {
        val out = mutableListOf<Rect>()
        val loc = IntArray(2)
        bubble?.let { if (it.isAttachedToWindow) { it.getLocationOnScreen(loc); out.add(Rect(loc[0], loc[1], loc[0] + it.width, loc[1] + it.height)) } }
        toolbar?.let { if (toolbarShown && it.isAttachedToWindow) { it.getLocationOnScreen(loc); out.add(Rect(loc[0], loc[1], loc[0] + it.width, loc[1] + it.height)) } }
        return out
    }

    override fun onReadout(text: String) {
        if (pickRequestedAt == 0L && (tool == "picker" || tool == "magnifier")) setStatus(text)
    }

    override fun onMeasured(m: Map<String, Any>) {
        InspectorState.setMeasurement(m)
        setStatus(layer?.measurementText() ?: "")
        report()
    }

    override fun onProbeDrag(active: Boolean) {
        // The toolbar stays visible: samples under our own controls are refused (see avoidRects).
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).roundToInt()
}
