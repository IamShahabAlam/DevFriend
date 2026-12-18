package com.devcatstudios.devfriend.network

import java.util.ArrayDeque
import java.util.concurrent.ThreadLocalRandom

/** A queued packet plus where it goes when released. */
class QueuedPacket(val data: ByteArray, val kind: Int) {
    var dueNs = 0L
}

/**
 * One direction of the shaping pipeline: token-bucket rate limiter (monotonic clock, bounded burst, bounded
 * drop-tail queue) followed by a FIFO delay line (latency +/- jitter, never reordering).
 * Not thread-safe: all calls happen under [PacketPump]'s lock.
 */
class DirectionShaper(private val onQueueDrop: (Int) -> Unit) {
    private var bytesPerSec = 0.0 // 0 = unlimited (block-direction is handled before the shaper)
    private var burst = 0.0
    private var tokens = 0.0
    private var lastRefill = 0L
    private var limitBytes = 0L
    private var latencyNs = 0L
    private var jitterNs = 0L

    private val rateQueue = ArrayDeque<QueuedPacket>()
    private var rateQueueBytes = 0L
    private val delayQueue = ArrayDeque<QueuedPacket>()
    private var delayQueueBytes = 0L
    private var lastDue = 0L

    val shaping: Boolean get() = bytesPerSec > 0 || latencyNs > 0 || jitterNs > 0
    val idle: Boolean get() = rateQueue.isEmpty() && delayQueue.isEmpty()

    fun configure(kbps: Int?, latencyMs: Int, jitterMs: Int, now: Long) {
        val newRate = if (kbps == null || kbps <= 0) 0.0 else kbps * 1000.0 / 8.0
        if (newRate != bytesPerSec) {
            bytesPerSec = newRate
            // Bounded burst: two full-size packets or 20 ms worth of data, whichever is larger.
            burst = if (newRate > 0) maxOf(2.0 * 1500, newRate * 0.02) else 0.0
            tokens = burst
            lastRefill = now
            // Bounded queue: ~0.5 s of data at the cap, between 64 KB and 4 MB (drop-tail beyond).
            limitBytes = if (newRate > 0) (newRate * 0.5).toLong().coerceIn(64L * 1024, 4L * 1024 * 1024) else 0
        }
        latencyNs = latencyMs * 1_000_000L
        jitterNs = jitterMs * 1_000_000L
    }

    /** Returns false when the packet was dropped because a queue was full. */
    fun enqueue(p: QueuedPacket, now: Long): Boolean {
        if (bytesPerSec > 0) {
            if (rateQueueBytes + p.data.size > limitBytes) {
                onQueueDrop(p.data.size); return false
            }
            rateQueue.addLast(p); rateQueueBytes += p.data.size
            return true
        }
        return toDelayLine(p, now)
    }

    private fun toDelayLine(p: QueuedPacket, now: Long): Boolean {
        if (delayQueueBytes + p.data.size > MAX_DELAY_BYTES) {
            onQueueDrop(p.data.size); return false
        }
        var d = latencyNs
        if (jitterNs > 0) d += ThreadLocalRandom.current().nextLong(-jitterNs, jitterNs + 1)
        if (d < 0) d = 0
        var due = now + d
        if (due < lastDue) due = lastDue // keep FIFO order: jitter never reorders packets
        lastDue = due
        p.dueNs = due
        delayQueue.addLast(p); delayQueueBytes += p.data.size
        return true
    }

    /** Moves releasable packets into [out]; returns the next time (ns) this shaper needs service, or Long.MAX_VALUE. */
    fun poll(now: Long, out: MutableList<QueuedPacket>): Long {
        var next = Long.MAX_VALUE
        if (bytesPerSec > 0) {
            tokens = minOf(burst, tokens + (now - lastRefill) * bytesPerSec / 1e9)
            lastRefill = now
            // Deficit token bucket: a packet may leave when the bucket is non-negative, which keeps the long-run
            // rate exact even for packets larger than the burst.
            while (rateQueue.isNotEmpty() && tokens >= 0) {
                val p = rateQueue.pollFirst()!!
                rateQueueBytes -= p.data.size
                tokens -= p.data.size
                toDelayLine(p, now)
            }
            if (rateQueue.isNotEmpty()) next = now + ((-tokens) / bytesPerSec * 1e9).toLong().coerceAtLeast(50_000)
        } else if (rateQueue.isNotEmpty()) {
            while (rateQueue.isNotEmpty()) {
                val p = rateQueue.pollFirst()!!
                rateQueueBytes -= p.data.size
                toDelayLine(p, now)
            }
        }
        while (delayQueue.isNotEmpty() && delayQueue.peekFirst()!!.dueNs <= now) {
            val p = delayQueue.pollFirst()!!
            delayQueueBytes -= p.data.size
            out.add(p)
        }
        if (delayQueue.isNotEmpty()) next = minOf(next, delayQueue.peekFirst()!!.dueNs)
        return next
    }

    fun clear() {
        rateQueue.clear(); delayQueue.clear(); rateQueueBytes = 0; delayQueueBytes = 0
    }

    companion object {
        /** Delay line bound: 2 s at ~64 Mbps; beyond that packets are dropped (counted). */
        const val MAX_DELAY_BYTES = 16L * 1024 * 1024
    }
}
