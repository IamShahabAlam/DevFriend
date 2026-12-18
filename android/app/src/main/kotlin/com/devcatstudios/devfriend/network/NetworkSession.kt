package com.devcatstudios.devfriend.network

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.util.ArrayDeque
import java.util.concurrent.CopyOnWriteArrayList

/** What a running engine exposes to the session registry. */
interface EngineStats {
    val counters: PumpCounters
    val policy: Policy
    val dnsStats: Map<String, Long>
    val icmpStats: Map<String, Long>
}

/**
 * Process-wide session state shared by [DfVpnService] and [NetworkBridge]. Produces the
 * `NetworkSessionEvent.fromMap` shape. A marker in private SharedPreferences records an active session so a new
 * process can report `interrupted` instead of `idle` after process death (spec §5). Never auto-restarts.
 */
object NetworkSession {
    private const val PREFS = "devfriend_network_engine"
    private const val K_SESSION = "activeSessionId"
    private const val K_CONFIG = "activeConfig"
    private const val K_STARTED = "activeStartedAtMs"

    private val main = Handler(Looper.getMainLooper())
    private val listeners = CopyOnWriteArrayList<(Map<String, Any?>) -> Unit>()

    @Volatile var state: String = "idle"
        private set
    @Volatile var sessionId: String? = null
        private set
    @Volatile var config: SimConfig? = null
        private set
    @Volatile var startedAtMs: Long? = null
        private set
    @Volatile var error: String? = null
        private set
    @Volatile var engine: EngineStats? = null
    /** Selected packages that could not be added to the VPN scope (not installed / not visible). */
    @Volatile var scopeMissing: List<String> = emptyList()

    private val samples = ArrayDeque<LongArray>() // [elapsedMs, bytesUp, bytesDown]
    @Volatile private var observedUp: Double? = null
    @Volatile private var observedDown: Double? = null
    private var restored = false

    /** On first use in a process: a leftover marker means the previous process died while a session was active. */
    @Synchronized
    fun restore(ctx: Context) {
        if (restored) return
        restored = true
        if (state != "idle") return
        val sp = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val id = sp.getString(K_SESSION, null) ?: return
        state = "interrupted"
        sessionId = id
        config = sp.getString(K_CONFIG, null)?.let { runCatching { SimConfig.fromJson(it) }.getOrNull() }
        startedAtMs = sp.getLong(K_STARTED, 0L).takeIf { it > 0 }
        error = "PROCESS_DIED: DevFriend's process ended while the network session was active; the VPN was removed by Android."
    }

    @Synchronized
    fun set(
        ctx: Context?,
        newState: String,
        id: String? = sessionId,
        cfg: SimConfig? = config,
        started: Long? = startedAtMs,
        err: String? = null,
    ) {
        state = newState
        sessionId = id
        config = cfg
        startedAtMs = started
        error = err
        if (newState != "running") {
            observedUp = null; observedDown = null; samples.clear()
        }
        if (ctx != null) {
            val sp = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            when (newState) {
                "running", "starting" -> sp.putString(K_SESSION, id).putString(K_CONFIG, cfg?.toJson()).putLong(K_STARTED, started ?: 0L)
                else -> sp.remove(K_SESSION).remove(K_CONFIG).remove(K_STARTED)
            }
            sp.apply()
        }
        publish()
    }

    @Synchronized
    fun updateConfig(cfg: SimConfig, ctx: Context) {
        config = cfg
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(K_CONFIG, cfg.toJson()).apply()
        publish()
    }

    /** Called about every second while running: refreshes sliding-window rates (~3 s) and publishes. */
    @Synchronized
    fun tick() {
        val e = engine
        if (state == "running" && e != null) {
            val now = SystemClock.elapsedRealtime()
            samples.addLast(longArrayOf(now, e.counters.bytesUp.get(), e.counters.bytesDown.get()))
            while (samples.size > 4) samples.removeFirst()
            if (samples.size >= 2) {
                val a = samples.first()
                val b = samples.last()
                val dt = (b[0] - a[0]) / 1000.0
                if (dt > 0) {
                    observedUp = (b[1] - a[1]) * 8 / 1000.0 / dt
                    observedDown = (b[2] - a[2]) * 8 / 1000.0 / dt
                }
            }
        }
        publish()
    }

    fun addListener(l: (Map<String, Any?>) -> Unit) {
        listeners.add(l)
    }

    fun removeListener(l: (Map<String, Any?>) -> Unit) {
        listeners.remove(l)
    }

    private fun publish() {
        if (listeners.isEmpty()) return
        val snap = snapshot()
        main.post { for (l in listeners) l(snap) }
    }

    fun snapshot(): Map<String, Any?> {
        val e = engine
        val running = state == "running" || state == "paused"
        val m = LinkedHashMap<String, Any?>()
        m["state"] = state
        m["sessionId"] = sessionId
        m["config"] = config?.toMap()
        m["startedAtMs"] = startedAtMs
        m["error"] = error
        m["monotonicMs"] = SystemClock.elapsedRealtime()
        if (scopeMissing.isNotEmpty()) m["scopeMissing"] = scopeMissing
        if (e != null) {
            val c = e.counters
            m["bytesUp"] = c.bytesUp.get()
            m["bytesDown"] = c.bytesDown.get()
            m["packetsDropped"] = c.droppedPackets.get()
            m["bytesDropped"] = c.droppedBytes.get()
            m["drops"] = mapOf(
                "blocked" to c.droppedBlocked.get(),
                "rule" to c.droppedRule.get(),
                "loss" to c.droppedLoss.get(),
                "queue" to c.droppedQueue.get(),
                "other" to c.droppedOther.get(),
            )
            m["dns"] = e.dnsStats
            m["icmp"] = e.icmpStats
            if (running) {
                m["observedUpKbps"] = observedUp
                m["observedDownKbps"] = observedDown
                e.policy.phase(System.nanoTime())?.let { ph ->
                    m["phase"] = if (ph.connected) "connected" else "blocked"
                    m["phaseRemainingSec"] = ph.remainingSec
                    m["cycle"] = ph.cycle
                }
            }
        } else {
            m["bytesUp"] = 0L
            m["bytesDown"] = 0L
            m["packetsDropped"] = 0L
        }
        return m
    }
}
