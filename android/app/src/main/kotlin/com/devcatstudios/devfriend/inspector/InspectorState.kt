package com.devcatstudios.devfriend.inspector

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import java.util.ArrayDeque

/**
 * Process-wide state shared by [OverlayService] (authoritative) and [InspectorBridge].
 * Mutated on the main thread only. Everything here dies with the process, as does the overlay.
 */
object InspectorState {
    const val STATE_IDLE = "idle"
    const val STATE_RUNNING = "running"
    const val STATE_MINIMIZED = "minimized"
    const val STATE_CAPTURE = "captureActive"
    const val STATE_INTERRUPTED = "interrupted"
    const val STATE_ERROR = "error"

    private val main = Handler(Looper.getMainLooper())

    @Volatile var state: String = STATE_IDLE
        private set
    @Volatile var tool: String? = null
        private set
    @Volatile var error: String? = null
        private set
    @Volatile var startedAtMs: Long? = null
        private set
    @Volatile var measurement: Map<String, Any>? = null
        private set

    /** Colours picked in the overlay (ARGB as positive Long), drained by Dart on resume. Bounded. */
    private val picked = ArrayDeque<Long>()
    private const val MAX_PICKED = 100

    var sink: EventChannel.EventSink? = null

    fun update(state: String, tool: String? = this.tool, error: String? = null) {
        this.state = state
        this.tool = if (state == STATE_IDLE) null else tool
        this.error = error
        if (state == STATE_RUNNING || state == STATE_MINIMIZED || state == STATE_CAPTURE) {
            if (startedAtMs == null) startedAtMs = System.currentTimeMillis()
        } else if (state == STATE_IDLE) {
            startedAtMs = null
            measurement = null
        }
        emit(null)
    }

    fun setMeasurement(m: Map<String, Any>?) {
        measurement = m
    }

    fun addPicked(argb: Int) {
        synchronized(picked) {
            picked.addLast(argb.toLong() and 0xFFFFFFFFL)
            while (picked.size > MAX_PICKED) picked.removeFirst()
        }
        emit(argb.toLong() and 0xFFFFFFFFL)
    }

    fun drain(): List<Long> = synchronized(picked) {
        val out = picked.toList()
        picked.clear()
        out
    }

    fun toMap(pickedColor: Long? = null): Map<String, Any?> = mapOf(
        "state" to state,
        "tool" to tool,
        "pickedColor" to pickedColor,
        "measurement" to measurement,
        "error" to error,
        "startedAtMs" to startedAtMs,
    )

    private fun emit(pickedColor: Long?) {
        val m = toMap(pickedColor)
        main.post { sink?.success(m) }
    }
}
