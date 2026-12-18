package com.devcatstudios.devfriend.network

import org.json.JSONArray
import org.json.JSONObject

/** Thrown for a config that violates the contract (mapped to `INVALID_CONFIG` at the channel boundary). */
class ConfigException(message: String) : IllegalArgumentException(message)

/**
 * Native mirror of Dart `NetworkSimConfig` (lib/core/platform/contracts/network_engine.dart).
 * Validated on parse; [toMap] produces exactly the Dart `toMap` shape so `NetworkSimConfig.fromMap` reads it back.
 */
data class SimConfig(
    val mode: String, // shape | offline | intermittent
    val packages: List<String>,
    val allApps: Boolean,
    val downKbps: Int?,
    val upKbps: Int?,
    val latencyMs: Int,
    val jitterMs: Int,
    val lossPercent: Double,
    val intermittent: Intermittent?,
    val blockedDomains: List<String>,
    val blockedCidrs: List<String>,
    val dnsFailure: String, // none | timeout | servfail | nxdomain
    val label: String,
) {
    data class Intermittent(val connectedSeconds: Int, val blockedSeconds: Int, val repeat: Int?) {
        fun toMap(): Map<String, Any?> =
            mapOf("connectedSeconds" to connectedSeconds, "blockedSeconds" to blockedSeconds, "repeat" to repeat)
    }

    /** Parsed CIDR rules (validated at parse time). */
    val cidrs: List<Cidr> by lazy { blockedCidrs.map { Cidr.parse(it) } }

    fun sameScope(other: SimConfig): Boolean =
        allApps == other.allApps && (allApps || packages.toSet() == other.packages.toSet())

    fun toMap(): Map<String, Any?> = mapOf(
        "mode" to mode,
        "packages" to packages,
        "allApps" to allApps,
        "downKbps" to downKbps,
        "upKbps" to upKbps,
        "latencyMs" to latencyMs,
        "jitterMs" to jitterMs,
        "lossPercent" to lossPercent,
        "intermittent" to intermittent?.toMap(),
        "blockedDomains" to blockedDomains,
        "blockedCidrs" to blockedCidrs,
        "dnsFailure" to dnsFailure,
        "label" to label,
    )

    fun toJson(): String = JSONObject(toMap().mapValues { (_, v) -> jsonValue(v) }).toString()

    companion object {
        const val MAX_KBPS = 1_000_000 // 1,000 Mbps (spec §6.3)
        private val MODES = setOf("shape", "offline", "intermittent")
        private val DNS_MODES = setOf("none", "timeout", "servfail", "nxdomain")
        private val HOST_LABEL = Regex("^[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?$")

        fun fromMap(m: Map<*, *>): SimConfig {
            val mode = m["mode"] as? String ?: throw ConfigException("mode is required")
            if (mode !in MODES) throw ConfigException("Unknown mode '$mode'")
            val packages = stringList(m["packages"], "packages")
            val allApps = m["allApps"] as? Boolean ?: false
            val down = optInt(m["downKbps"], "downKbps", 0, MAX_KBPS)
            val up = optInt(m["upKbps"], "upKbps", 0, MAX_KBPS)
            val latency = optInt(m["latencyMs"], "latencyMs", 0, 2000) ?: 0
            val jitter = optInt(m["jitterMs"], "jitterMs", 0, 500) ?: 0
            val loss = (m["lossPercent"] as? Number)?.toDouble() ?: 0.0
            if (loss.isNaN() || loss < 0.0 || loss > 100.0) throw ConfigException("lossPercent must be 0-100")
            val im = (m["intermittent"] as? Map<*, *>)?.let {
                Intermittent(
                    connectedSeconds = optInt(it["connectedSeconds"], "connectedSeconds", 1, 600)
                        ?: throw ConfigException("connectedSeconds is required"),
                    blockedSeconds = optInt(it["blockedSeconds"], "blockedSeconds", 1, 600)
                        ?: throw ConfigException("blockedSeconds is required"),
                    repeat = optInt(it["repeat"], "repeat", 1, 1_000_000),
                )
            }
            if (mode == "intermittent" && im == null) throw ConfigException("Intermittent mode needs connected/blocked durations")
            val domains = stringList(m["blockedDomains"], "blockedDomains").map { normalizeDomain(it) }.distinct()
            val cidrs = stringList(m["blockedCidrs"], "blockedCidrs").map { it.trim() }.filter { it.isNotEmpty() }.distinct()
            cidrs.forEach { Cidr.parse(it) } // validates
            val dns = m["dnsFailure"] as? String ?: "none"
            if (dns !in DNS_MODES) throw ConfigException("Unknown dnsFailure '$dns'")
            val label = (m["label"] as? String)?.take(80) ?: "Custom"
            if (!allApps && packages.isEmpty()) throw ConfigException("Select at least one app or choose all eligible apps")
            if (packages.size > 500) throw ConfigException("Too many packages")
            if (domains.size > 1000 || cidrs.size > 1000) throw ConfigException("Too many blocking rules (max 1000 each)")
            return SimConfig(mode, packages.distinct(), allApps, down, up, latency, jitter, loss, im, domains, cidrs, dns, label)
        }

        fun fromJson(json: String): SimConfig = fromMap(jsonToMap(JSONObject(json)))

        /** Lower-case hostname without scheme/trailing dot; rejects URLs with paths and invalid labels. */
        fun normalizeDomain(raw: String): String {
            var d = raw.trim().lowercase()
            if (d.startsWith("*.")) d = d.substring(2)
            d = d.trimEnd('.')
            if (d.isEmpty() || d.length > 253) throw ConfigException("Invalid domain '$raw'")
            if (d.contains('/') || d.contains(':') || d.contains(' ')) {
                throw ConfigException("'$raw' is not a hostname (paths/URLs cannot be blocked without TLS interception)")
            }
            if (!d.split('.').all { HOST_LABEL.matches(it) }) throw ConfigException("Invalid domain '$raw'")
            return d
        }

        private fun optInt(v: Any?, name: String, min: Int, max: Int): Int? {
            if (v == null) return null
            val n = (v as? Number) ?: throw ConfigException("$name must be a number")
            val d = n.toDouble()
            if (d.isNaN() || d != Math.floor(d)) throw ConfigException("$name must be an integer")
            if (d < min || d > max) throw ConfigException("$name must be $min-$max")
            return d.toInt()
        }

        private fun stringList(v: Any?, name: String): List<String> {
            if (v == null) return emptyList()
            val l = v as? List<*> ?: throw ConfigException("$name must be a list")
            return l.map { it as? String ?: throw ConfigException("$name must contain strings") }
        }

        private fun jsonValue(v: Any?): Any? = when (v) {
            null -> JSONObject.NULL
            is Map<*, *> -> JSONObject(v.entries.associate { (k, x) -> k.toString() to jsonValue(x) })
            is List<*> -> JSONArray(v.map { jsonValue(it) })
            else -> v
        }

        fun jsonToMap(o: JSONObject): Map<String, Any?> {
            val out = LinkedHashMap<String, Any?>()
            for (k in o.keys()) out[k] = fromJsonValue(o.get(k))
            return out
        }

        private fun fromJsonValue(v: Any?): Any? = when (v) {
            null, JSONObject.NULL -> null
            is JSONObject -> jsonToMap(v)
            is JSONArray -> (0 until v.length()).map { fromJsonValue(v.get(it)) }
            else -> v
        }
    }
}
