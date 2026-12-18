package com.devcatstudios.devfriend.network

/** Intermittent phase at a point in time. */
data class Phase(val connected: Boolean, val remainingSec: Int?, val cycle: Int?)

/**
 * Immutable compiled form of a [SimConfig] used by the packet pump. Swapped atomically on `update`.
 * [timelineStartNs] anchors the intermittent schedule on the monotonic clock.
 */
class Policy(val config: SimConfig, val timelineStartNs: Long) {
    val offline = config.mode == "offline"
    val intermittent = if (config.mode == "intermittent") config.intermittent else null
    val lossProb = config.lossPercent / 100.0
    val cidrs = config.cidrs
    val domains: Set<String> = config.blockedDomains.toSet()
    val dnsFailure = config.dnsFailure

    fun phase(now: Long): Phase? {
        val im = intermittent ?: return null
        val c = im.connectedSeconds * 1_000_000_000L
        val b = im.blockedSeconds * 1_000_000_000L
        val elapsed = (now - timelineStartNs).coerceAtLeast(0)
        val idx = elapsed / (c + b)
        val repeat = im.repeat
        if (repeat != null && idx >= repeat) return Phase(true, null, repeat) // schedule finished: stays connected
        val within = elapsed % (c + b)
        return if (within < c) {
            Phase(true, ceilSec(c - within), (idx + 1).toInt())
        } else {
            Phase(false, ceilSec(c + b - within), (idx + 1).toInt())
        }
    }

    /** True when every scoped packet must be dropped right now (offline mode or intermittent blocked phase). */
    fun blockAll(now: Long): Boolean = offline || (intermittent != null && phase(now)?.connected == false)

    fun domainBlocked(name: String): Boolean {
        if (domains.isEmpty()) return false
        var n = name.lowercase().trimEnd('.')
        while (true) {
            if (n in domains) return true
            val dot = n.indexOf('.')
            if (dot < 0) return false
            n = n.substring(dot + 1)
        }
    }

    private fun ceilSec(ns: Long): Int = ((ns + 999_999_999L) / 1_000_000_000L).toInt()
}

/**
 * IP -> hostnames learned from DNS answers that passed through the engine (bounded LRU). Used to drop traffic to
 * addresses that resolve to a blocked domain (e.g. when rules change live or an app reuses a cached address).
 */
class DomainTable(private val capacity: Int = 8192) {
    private val map = object : LinkedHashMap<IpKey, MutableSet<String>>(256, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<IpKey, MutableSet<String>>?): Boolean = size > capacity
    }

    @Synchronized
    fun learn(key: IpKey, names: Collection<String>) {
        val set = map.getOrPut(key) { HashSet() }
        if (set.size < 16) set.addAll(names)
    }

    @Synchronized
    fun names(key: IpKey): List<String>? = map[key]?.toList()

    @Synchronized
    fun clear() = map.clear()
}
