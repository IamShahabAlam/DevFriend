package com.devcatstudios.devfriend.inspector

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.Rect
import android.graphics.RectF
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal fun Context.dp(v: Float): Float = v * resources.displayMetrics.density

const val ACCENT = 0xFFFF2D6F.toInt()

/** Round launcher bubble (draws a simple crosshair glyph). Dragging/clicking is handled by the service. */
class BubbleView(ctx: Context) : View(ctx) {
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF07758C.toInt() }
    private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; style = Paint.Style.STROKE; strokeWidth = ctx.dp(2.5f) }
    var expanded = false
        set(v) { field = v; invalidate() }

    init {
        contentDescription = "DevFriend floating inspector. Tap to show or hide tools, drag to move."
        isClickable = true
        isFocusable = false
    }

    override fun onDraw(canvas: Canvas) {
        val r = min(width, height) / 2f
        val cx = width / 2f
        val cy = height / 2f
        canvas.drawCircle(cx, cy, r - context.dp(2f), fill)
        canvas.drawCircle(cx, cy, r * 0.42f, ring)
        val l = r * 0.62f
        canvas.drawLine(cx - l, cy, cx - r * 0.2f, cy, ring)
        canvas.drawLine(cx + r * 0.2f, cy, cx + l, cy, ring)
        canvas.drawLine(cx, cy - l, cx, cy - r * 0.2f, ring)
        canvas.drawLine(cx, cy + r * 0.2f, cx, cy + l, ring)
        if (expanded) canvas.drawCircle(cx, cy, r - context.dp(1.5f), ring)
    }
}

/**
 * Full-screen tool layer. All coordinates are view px; [screenOffset] converts them to screen px,
 * which equal captured frame px. Passive tools (grid, locked reference, "Use app") are made
 * non-touchable by the service so touches reach the app underneath.
 */
@SuppressLint("ViewConstructor")
class ToolLayerView(ctx: Context, private val host: Host) : View(ctx) {
    interface Host {
        val capture: ScreenCapture?
        fun avoidRects(): List<Rect> // our own windows, in screen px
        fun onReadout(text: String)
        fun onMeasured(m: Map<String, Any>)
        fun onProbeDrag(active: Boolean)
    }

    var tool = "ruler"
        set(v) { field = v; invalidate() }
    // Ruler
    var rectMode = true
    private var a: PointF? = null
    private var b: PointF? = null
    // Grid
    var gridSpacingDp = 8
    var gridColor = 0xFFFF4081.toInt()
    var gridOpacity = 0.4f
    var centerLines = true
    // Probe (picker / magnifier)
    val probe = PointF(-1f, -1f)
    var zoom = 4
    var sampled: Int? = null
        private set
    var sampleProblem: String? = null
        private set
    // Reference
    var refBitmap: Bitmap? = null
    var refX = 0f
    var refY = 0f
    var refScale = 1f
    var refOpacity = 0.5f

    private val density get() = resources.displayMetrics.density
    private val loc = IntArray(2)
    private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = ACCENT; style = Paint.Style.STROKE; strokeWidth = context.dp(2f) }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; textSize = context.dp(13f); isFakeBoldText = true }
    private val label = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = ACCENT }
    private val pixelPaint = Paint().apply { isFilterBitmap = false; isAntiAlias = false }
    private var drag = 0 // 1=a, 2=b, 3=new, 4=probe, 5=reference
    private val scaleDetector = ScaleGestureDetector(ctx, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(d: ScaleGestureDetector): Boolean {
            if (tool != "reference") return false
            refScale = (refScale * d.scaleFactor).coerceIn(0.1f, 4f)
            invalidate()
            return true
        }
    })
    private var lastX = 0f
    private var lastY = 0f

    fun screenOffset(): IntArray {
        getLocationOnScreen(loc)
        return loc
    }

    fun resetProbe() {
        probe.set(width / 2f, height / 2.5f)
    }

    fun fitReference() {
        val bmp = refBitmap ?: return
        if (width == 0) return
        refScale = width.toFloat() / bmp.width
        refX = 0f
        refY = 0f
        invalidate()
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (tool == "reference") scaleDetector.onTouchEvent(e)
        val x = e.x
        val y = e.y
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastX = x
                lastY = y
                val hit = context.dp(28f)
                drag = when (tool) {
                    "ruler" -> {
                        val pa = a
                        val pb = b
                        when {
                            pa != null && hypot(pa.x - x, pa.y - y) < hit -> 1
                            pb != null && hypot(pb.x - x, pb.y - y) < hit -> 2
                            else -> { a = PointF(snap(x), snap(y)); b = PointF(snap(x), snap(y)); 3 }
                        }
                    }
                    "picker", "magnifier" -> { probe.set(x, y - context.dp(0f)); host.onProbeDrag(true); 4 }
                    "reference" -> 5
                    else -> 0
                }
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                when (drag) {
                    1 -> a?.set(snap(x), snap(y))
                    2, 3 -> b?.set(snap(x), snap(y))
                    4 -> probe.set(x.coerceIn(0f, width - 1f), y.coerceIn(0f, height - 1f))
                    5 -> if (e.pointerCount == 1 && !scaleDetector.isInProgress) { refX += x - lastX; refY += y - lastY }
                }
                lastX = x
                lastY = y
                invalidate()
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (drag in 1..3) reportMeasurement()
                if (drag == 4) host.onProbeDrag(false)
                drag = 0
                invalidate()
            }
        }
        return true
    }

    private fun snap(v: Float) = v.roundToInt().toFloat() // whole physical pixels

    private fun reportMeasurement() {
        val pa = a ?: return
        val pb = b ?: return
        val dx = abs(pb.x - pa.x)
        val dy = abs(pb.y - pa.y)
        host.onMeasured(mapOf("dxPx" to dx.toDouble(), "dyPx" to dy.toDouble(), "widthPx" to dx.toDouble(), "heightPx" to dy.toDouble(), "density" to density.toDouble()))
    }

    fun measurementText(): String {
        val pa = a ?: return "Drag to measure"
        val pb = b ?: return "Drag to measure"
        val dx = abs(pb.x - pa.x)
        val dy = abs(pb.y - pa.y)
        fun f(v: Float) = if (v == v.roundToInt().toFloat()) v.roundToInt().toString() else String.format(java.util.Locale.US, "%.1f", v)
        return if (rectMode) "${f(dx)} × ${f(dy)} px · ${f(dx / density)} × ${f(dy / density)} dp"
        else "Δx ${f(dx)} Δy ${f(dy)} · ${f(hypot(dx, dy))} px (${f(hypot(dx, dy) / density)} dp)"
    }

    fun clampToBounds() {
        a?.let { it.x = it.x.coerceIn(0f, width.toFloat()); it.y = it.y.coerceIn(0f, height.toFloat()) }
        b?.let { it.x = it.x.coerceIn(0f, width.toFloat()); it.y = it.y.coerceIn(0f, height.toFloat()) }
        if (probe.x > width || probe.y > height) resetProbe()
    }

    override fun onDraw(canvas: Canvas) {
        when (tool) {
            "grid" -> drawGrid(canvas)
            "ruler" -> drawRuler(canvas)
            "picker" -> drawProbe(canvas, picker = true)
            "magnifier" -> drawProbe(canvas, picker = false)
            "reference" -> drawReference(canvas)
        }
    }

    private fun drawGrid(canvas: Canvas) {
        val step = gridSpacingDp * density
        if (step < 2) return
        fillPaint.color = (gridColor and 0x00FFFFFF) or ((gridOpacity.coerceIn(0.05f, 1f) * 255).roundToInt() shl 24)
        fillPaint.strokeWidth = 1f
        var x = step
        while (x < width) { canvas.drawLine(x, 0f, x, height.toFloat(), fillPaint); x += step }
        var y = step
        while (y < height) { canvas.drawLine(0f, y, width.toFloat(), y, fillPaint); y += step }
        if (centerLines) {
            fillPaint.strokeWidth = context.dp(1.5f)
            canvas.drawLine(width / 2f, 0f, width / 2f, height.toFloat(), fillPaint)
            canvas.drawLine(0f, height / 2f, width.toFloat(), height / 2f, fillPaint)
        }
    }

    private fun drawRuler(canvas: Canvas) {
        val pa = a ?: return
        val pb = b ?: return
        if (rectMode) {
            val r = RectF(min(pa.x, pb.x), min(pa.y, pb.y), max(pa.x, pb.x), max(pa.y, pb.y))
            fillPaint.color = (ACCENT and 0x00FFFFFF) or 0x22000000
            canvas.drawRect(r, fillPaint)
            canvas.drawRect(r, stroke)
        } else {
            canvas.drawLine(pa.x, pa.y, pb.x, pb.y, stroke)
        }
        for (p in listOf(pa, pb)) {
            fillPaint.color = Color.WHITE
            canvas.drawCircle(p.x, p.y, context.dp(10f), fillPaint)
            fillPaint.color = ACCENT
            canvas.drawCircle(p.x, p.y, context.dp(6f), fillPaint)
        }
        drawLabel(canvas, measurementText(), min(pa.x, pb.x), min(pa.y, pb.y) - context.dp(30f))
    }

    private fun drawLabel(canvas: Canvas, s: String, x: Float, y: Float) {
        val pad = context.dp(6f)
        val w = text.measureText(s) + pad * 2
        val h = text.textSize + pad * 2
        val lx = x.coerceIn(0f, max(0f, width - w))
        val ly = y.coerceIn(0f, max(0f, height - h))
        canvas.drawRoundRect(RectF(lx, ly, lx + w, ly + h), pad, pad, label)
        canvas.drawText(s, lx + pad, ly + pad + text.textSize * 0.85f, text)
    }

    /** Picker and magnifier: sample around the probe from the capture frame, never under our own UI. */
    private fun drawProbe(canvas: Canvas, picker: Boolean) {
        if (probe.x < 0) resetProbe()
        val cap = host.capture
        val off = screenOffset()
        val sx = (probe.x + off[0]).roundToInt()
        val sy = (probe.y + off[1]).roundToInt()
        val lensD = context.dp(if (picker) 120f else 160f)
        val rawCells = if (picker) 11 else max(3, (lensD / zoom).roundToInt()) // magnifier: lensD/zoom source px
        val cells = if (rawCells % 2 == 0) rawCells + 1 else rawCells
        val half = cells / 2
        val sample = Rect(sx - half, sy - half, sx + half + 1, sy + half + 1)
        // Brackets outside the sampled area (the capture must not see our own marks there).
        val gap = half + context.dp(6f)
        for (c in listOf(Color.BLACK, Color.WHITE)) {
            stroke.color = c
            stroke.strokeWidth = context.dp(if (c == Color.BLACK) 4f else 2f)
            val l = context.dp(14f)
            canvas.drawLine(probe.x - gap - l, probe.y, probe.x - gap, probe.y, stroke)
            canvas.drawLine(probe.x + gap, probe.y, probe.x + gap + l, probe.y, stroke)
            canvas.drawLine(probe.x, probe.y - gap - l, probe.x, probe.y - gap, stroke)
            canvas.drawLine(probe.x, probe.y + gap, probe.x, probe.y + gap + l, stroke)
        }
        stroke.color = ACCENT
        stroke.strokeWidth = context.dp(2f)
        // Lens placement: beside the probe, away from the sampled area and screen edges.
        val dist = lensD * 0.5f + gap + context.dp(24f)
        var cx = probe.x + dist * 0.7f
        var cy = probe.y - dist
        if (cx + lensD / 2 > width) cx = probe.x - dist * 0.7f
        if (cy - lensD / 2 < 0) cy = probe.y + dist
        val lens = RectF(cx - lensD / 2, cy - lensD / 2, cx + lensD / 2, cy + lensD / 2)

        var problem: String? = null
        var color: Int? = null
        when {
            cap == null || !cap.isStarted -> problem = "Screen capture needed: tap Allow capture"
            cap.contentVisible == false -> problem = "Capture unavailable for this screen"
            host.avoidRects().any { Rect.intersects(it, sample) } -> problem = "Move away from the DevFriend controls"
        }
        if (problem == null) {
            cap!!.withFrame { frame, fw, fh ->
                if (frame == null) {
                    problem = "Waiting for capture…"
                } else if (sx < 0 || sy < 0 || sx >= fw || sy >= fh) {
                    problem = "Outside the captured screen"
                } else if (isAllBlack(frame, fw, fh)) {
                    problem = "Capture unavailable for this screen (protected content or an all-black screen)"
                } else {
                    color = frame.getPixel(sx, sy) or 0xFF000000.toInt()
                    val save = canvas.save()
                    val path = android.graphics.Path().apply { addOval(lens, android.graphics.Path.Direction.CW) }
                    canvas.clipPath(path)
                    canvas.drawColor(Color.DKGRAY)
                    val src = Rect(sample)
                    val dst = RectF(lens)
                    // Clip the source to the frame; shrink the destination accordingly.
                    val cell = lensD / cells
                    if (src.left < 0) { dst.left += -src.left * cell; src.left = 0 }
                    if (src.top < 0) { dst.top += -src.top * cell; src.top = 0 }
                    if (src.right > fw) { dst.right -= (src.right - fw) * cell; src.right = fw }
                    if (src.bottom > fh) { dst.bottom -= (src.bottom - fh) * cell; src.bottom = fh }
                    if (src.width() > 0 && src.height() > 0) canvas.drawBitmap(frame, src, dst, pixelPaint)
                    canvas.restoreToCount(save)
                    // centre cell outline
                    val c = RectF(cx - cell / 2, cy - cell / 2, cx + cell / 2, cy + cell / 2)
                    stroke.color = Color.WHITE
                    canvas.drawRect(c, stroke)
                    stroke.color = ACCENT
                }
            }
        }
        fillPaint.color = Color.WHITE
        stroke.strokeWidth = context.dp(3f)
        stroke.color = Color.WHITE
        canvas.drawOval(lens, stroke)
        stroke.strokeWidth = context.dp(2f)
        stroke.color = ACCENT
        sampled = color
        sampleProblem = problem
        val readout = problem ?: if (picker) "${hex(color!!)}  rgb(${Color.red(color!!)}, ${Color.green(color!!)}, ${Color.blue(color!!)})" else "${zoom}× · ${sx}, ${sy} px"
        val labelY = if (cy < probe.y) lens.top - text.textSize - context.dp(18f) else lens.bottom + context.dp(6f)
        drawLabel(canvas, readout, lens.left, labelY)
        host.onReadout(readout)
    }

    private fun isAllBlack(f: Bitmap, w: Int, h: Int): Boolean {
        val stepX = max(1, w / 9)
        val stepY = max(1, h / 13)
        var x = stepX / 2
        while (x < w) {
            var y = stepY / 2
            while (y < h) {
                if (f.getPixel(x, y) and 0x00FFFFFF != 0) return false
                y += stepY
            }
            x += stepX
        }
        return true
    }

    private fun drawReference(canvas: Canvas) {
        val bmp = refBitmap ?: return
        fillPaint.alpha = (refOpacity * 255).roundToInt().coerceIn(0, 255)
        fillPaint.isFilterBitmap = true
        val dst = RectF(refX, refY, refX + bmp.width * refScale, refY + bmp.height * refScale)
        canvas.drawBitmap(bmp, null, dst, fillPaint)
        fillPaint.alpha = 255
    }

    companion object {
        fun hex(c: Int) = String.format(java.util.Locale.US, "#%06X", c and 0xFFFFFF)
    }
}
