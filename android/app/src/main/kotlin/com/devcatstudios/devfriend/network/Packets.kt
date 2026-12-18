package com.devcatstudios.devfriend.network

import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress

/** IPv4/IPv6 CIDR rule. Matching reads the address straight from a packet buffer (no allocation). */
class Cidr private constructor(val text: String, private val addr: ByteArray, private val prefix: Int) {
    val isV4: Boolean get() = addr.size == 4

    fun matches(buf: ByteArray, off: Int, len: Int): Boolean {
        if (len != addr.size) return false
        var bits = prefix
        var i = 0
        while (bits >= 8) {
            if (buf[off + i] != addr[i]) return false
            bits -= 8; i++
        }
        if (bits == 0) return true
        val mask = (0xFF shl (8 - bits)) and 0xFF
        return (buf[off + i].toInt() and mask) == (addr[i].toInt() and mask)
    }

    companion object {
        private val V4 = Regex("^\\d{1,3}(\\.\\d{1,3}){3}$")

        /** Accepts `a.b.c.d`, `a.b.c.d/n`, IPv6 literal and `v6/n`. No hostnames (never triggers DNS). */
        fun parse(raw: String): Cidr {
            val s = raw.trim()
            val slash = s.indexOf('/')
            val host = if (slash >= 0) s.substring(0, slash) else s
            val isV4 = V4.matches(host)
            val isV6 = !isV4 && host.contains(':') && host.all { it.isLetterOrDigit() || it == ':' || it == '.' }
            if (!isV4 && !isV6) throw ConfigException("'$raw' is not an IP address or CIDR")
            if (isV4 && host.split('.').any { it.toInt() > 255 }) throw ConfigException("'$raw' is not a valid IPv4 address")
            val ia = try {
                InetAddress.getByName(host) // literal only (validated above), no lookup
            } catch (e: Exception) {
                throw ConfigException("'$raw' is not a valid IP address")
            }
            val bytes = when (ia) {
                is Inet4Address -> ia.address
                is Inet6Address -> ia.address
                else -> throw ConfigException("'$raw' is not a valid IP address")
            }
            val max = bytes.size * 8
            val prefix = if (slash >= 0) {
                s.substring(slash + 1).toIntOrNull() ?: throw ConfigException("'$raw' has an invalid prefix length")
            } else max
            if (prefix < 0 || prefix > max) throw ConfigException("'$raw' has an invalid prefix length")
            if (prefix == 0) throw ConfigException("'$raw' would block all traffic; use Offline mode instead")
            return Cidr(s, bytes, prefix)
        }
    }
}

/** Minimal, allocation-light IP header view used by the packet pump (never stores payloads). */
class IpInfo {
    var version = 0
    var protocol = -1 // L4 protocol (IPv6: first next-header only)
    var l4Offset = 0
    var srcOff = 0
    var dstOff = 0
    var addrLen = 0
    var firstFragment = true
    var valid = false

    fun parse(b: ByteArray, len: Int): IpInfo {
        valid = false
        if (len < 20) return this
        version = (b[0].toInt() ushr 4) and 0xF
        when (version) {
            4 -> {
                val ihl = (b[0].toInt() and 0xF) * 4
                if (ihl < 20 || len < ihl) return this
                protocol = b[9].toInt() and 0xFF
                l4Offset = ihl
                srcOff = 12; dstOff = 16; addrLen = 4
                val frag = ((b[6].toInt() and 0x1F) shl 8) or (b[7].toInt() and 0xFF)
                firstFragment = frag == 0
                valid = true
            }
            6 -> {
                if (len < 40) return this
                protocol = b[6].toInt() and 0xFF
                l4Offset = 40
                srcOff = 8; dstOff = 24; addrLen = 16
                firstFragment = protocol != 44
                valid = true
            }
        }
        return this
    }

    fun dstPort(b: ByteArray, len: Int): Int =
        if ((protocol == Packets.UDP || protocol == Packets.TCP) && firstFragment && len >= l4Offset + 4) Packets.u16(b, l4Offset + 2) else -1

    fun isIcmpEchoRequest(b: ByteArray, len: Int): Boolean {
        if (!firstFragment || len < l4Offset + 8) return false
        return (version == 4 && protocol == Packets.ICMP && (b[l4Offset].toInt() and 0xFF) == 8) ||
            (version == 6 && protocol == Packets.ICMPV6 && (b[l4Offset].toInt() and 0xFF) == 128)
    }
}

object Packets {
    const val ICMP = 1
    const val TCP = 6
    const val UDP = 17
    const val ICMPV6 = 58

    fun u16(b: ByteArray, o: Int): Int = ((b[o].toInt() and 0xFF) shl 8) or (b[o + 1].toInt() and 0xFF)

    fun put16(b: ByteArray, o: Int, v: Int) {
        b[o] = (v ushr 8).toByte(); b[o + 1] = v.toByte()
    }

    private fun sum(b: ByteArray, off: Int, len: Int, init: Long): Long {
        var s = init
        var i = off
        val end = off + len
        while (i + 1 < end) {
            s += u16(b, i); i += 2
        }
        if (i < end) s += (b[i].toInt() and 0xFF) shl 8
        return s
    }

    private fun fold(s0: Long): Int {
        var s = s0
        while (s ushr 16 != 0L) s = (s and 0xFFFF) + (s ushr 16)
        return (s.inv() and 0xFFFF).toInt()
    }

    fun checksum(b: ByteArray, off: Int, len: Int): Int = fold(sum(b, off, len, 0))

    /**
     * Builds an IP packet carrying [l4] (UDP payload incl. header, or ICMP message) from [src] to [dst] and fills
     * header, UDP/ICMPv6 pseudo-header checksums. [proto] is UDP, ICMP or ICMPV6.
     */
    fun buildIp(src: ByteArray, dst: ByteArray, proto: Int, l4: ByteArray, l4Len: Int): ByteArray {
        val v4 = src.size == 4
        val hl = if (v4) 20 else 40
        val out = ByteArray(hl + l4Len)
        System.arraycopy(l4, 0, out, hl, l4Len)
        if (v4) {
            out[0] = 0x45
            put16(out, 2, out.size)
            put16(out, 4, 0)
            put16(out, 6, 0x4000) // DF
            out[8] = 64
            out[9] = proto.toByte()
            System.arraycopy(src, 0, out, 12, 4)
            System.arraycopy(dst, 0, out, 16, 4)
            put16(out, 10, checksum(out, 0, 20))
        } else {
            out[0] = 0x60
            put16(out, 4, l4Len)
            out[6] = proto.toByte()
            out[7] = 64
            System.arraycopy(src, 0, out, 8, 16)
            System.arraycopy(dst, 0, out, 24, 16)
        }
        when (proto) {
            UDP -> {
                put16(out, hl + 4, l4Len)
                put16(out, hl + 6, 0)
                var c = fold(pseudo(out, v4, hl, l4Len, proto))
                if (c == 0) c = 0xFFFF
                put16(out, hl + 6, c)
            }
            ICMP -> {
                put16(out, hl + 2, 0)
                put16(out, hl + 2, checksum(out, hl, l4Len))
            }
            ICMPV6 -> {
                put16(out, hl + 2, 0)
                put16(out, hl + 2, fold(pseudo(out, v4, hl, l4Len, proto)))
            }
        }
        return out
    }

    private fun pseudo(p: ByteArray, v4: Boolean, hl: Int, l4Len: Int, proto: Int): Long {
        var s = if (v4) sum(p, 12, 8, 0) else sum(p, 8, 32, 0)
        s += l4Len.toLong() + proto
        return sum(p, hl, l4Len, s)
    }

    /** Builds a UDP datagram (header + payload) for [buildIp]. */
    fun udp(srcPort: Int, dstPort: Int, payload: ByteArray, len: Int): ByteArray {
        val u = ByteArray(8 + len)
        put16(u, 0, srcPort); put16(u, 2, dstPort)
        System.arraycopy(payload, 0, u, 8, len)
        return u
    }

    fun addrKey(b: ByteArray, off: Int, len: Int): IpKey {
        if (len == 4) {
            val v = ((b[off].toLong() and 0xFF) shl 24) or ((b[off + 1].toLong() and 0xFF) shl 16) or
                ((b[off + 2].toLong() and 0xFF) shl 8) or (b[off + 3].toLong() and 0xFF)
            return IpKey(-1L, v)
        }
        var hi = 0L
        var lo = 0L
        for (i in 0 until 8) hi = (hi shl 8) or (b[off + i].toLong() and 0xFF)
        for (i in 8 until 16) lo = (lo shl 8) or (b[off + i].toLong() and 0xFF)
        return IpKey(hi, lo)
    }
}

data class IpKey(val hi: Long, val lo: Long)
