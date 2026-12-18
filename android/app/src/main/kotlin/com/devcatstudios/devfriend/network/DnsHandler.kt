package com.devcatstudios.devfriend.network

import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/**
 * Plain DNS (UDP/53) handled inside the engine. Queries to the tunnel resolver go to the underlying network's
 * DNS servers; queries an app sends to any other resolver go to that resolver. All upstream sockets are
 * protected and bound to the underlying network. Implements domain blocking (NXDOMAIN), DNS failure modes,
 * IP->domain learning and AAAA suppression when the underlying network has no IPv6.
 * Only the question/answer metadata needed for these rules is parsed; nothing is stored or logged.
 */
class DnsHandler(
    private val env: EngineEnv,
    private val domains: DomainTable,
    private val inject: (ByteArray) -> Unit,
    private val drop: (Int) -> Unit,
) {
    val blockedQueries = AtomicLong()
    val failedQueries = AtomicLong() // synthesized failures + timeouts (DNS failure mode)
    val forwardedQueries = AtomicLong()
    val upstreamErrors = AtomicLong()

    private val pool = ThreadPoolExecutor(2, 16, 30, TimeUnit.SECONDS, ArrayBlockingQueue(256)) { r ->
        Thread(null, r, "df-dns", 256 * 1024).apply { isDaemon = true }
    }

    fun shutdown() {
        pool.shutdownNow()
    }

    /** [pkt] is a full IP packet: UDP to port 53. Called by the pump after uplink policies. */
    fun handle(pkt: ByteArray, ip: IpInfo, policy: Policy) {
        val udpOff = ip.l4Offset
        if (pkt.size < udpOff + 8 + 12) {
            drop(pkt.size); return
        }
        val src = pkt.copyOfRange(ip.srcOff, ip.srcOff + ip.addrLen)
        val dst = pkt.copyOfRange(ip.dstOff, ip.dstOff + ip.addrLen)
        val sport = Packets.u16(pkt, udpOff)
        val dport = Packets.u16(pkt, udpOff + 2)
        val udpLen = Packets.u16(pkt, udpOff + 4).coerceAtMost(pkt.size - udpOff)
        if (udpLen < 8 + 12) {
            drop(pkt.size); return
        }
        val query = pkt.copyOfRange(udpOff + 8, udpOff + udpLen)
        val q = Dns.parseQuestion(query)
        if (q == null) {
            drop(pkt.size); return
        }

        fun reply(msg: ByteArray) = inject(Packets.buildIp(dst, src, Packets.UDP, Packets.udp(dport, sport, msg, msg.size), 8 + msg.size))

        when (policy.dnsFailure) {
            "timeout" -> {
                failedQueries.incrementAndGet(); drop(pkt.size); return
            }
            "servfail" -> {
                failedQueries.incrementAndGet(); reply(Dns.synth(query, q, Dns.SERVFAIL)); return
            }
            "nxdomain" -> {
                failedQueries.incrementAndGet(); reply(Dns.synth(query, q, Dns.NXDOMAIN)); return
            }
        }
        if (policy.domainBlocked(q.name)) {
            blockedQueries.incrementAndGet(); reply(Dns.synth(query, q, Dns.NXDOMAIN)); return
        }
        val up = env.upstream
        if (q.type == Dns.AAAA && !up.hasIpv6) {
            // Underlying network has no IPv6: answer "no AAAA records" so apps don't try unreachable v6 paths.
            reply(Dns.synth(query, q, Dns.NOERROR)); return
        }
        val dstAddr = InetAddress.getByAddress(dst)
        val servers = if (env.isTunnelResolver(dst)) up.dnsServers else listOf(dstAddr)
        if (servers.isEmpty()) {
            upstreamErrors.incrementAndGet(); drop(pkt.size); return
        }
        try {
            pool.execute { forward(query, q, servers, ::reply, pkt.size) }
        } catch (e: Exception) {
            drop(pkt.size) // pool saturated: behaves like a lost query
        }
    }

    private fun forward(query: ByteArray, q: Dns.Question, servers: List<InetAddress>, reply: (ByteArray) -> Unit, size: Int) {
        val buf = ByteArray(65535)
        for (server in servers.take(3)) {
            try {
                DatagramSocket().use { s ->
                    env.prepareSocket(s)
                    s.soTimeout = 2500
                    val target = InetSocketAddress(server, 53)
                    s.send(DatagramPacket(query, query.size, target))
                    val deadline = System.nanoTime() + 2_500_000_000L
                    while (System.nanoTime() < deadline) {
                        val p = DatagramPacket(buf, buf.size)
                        s.receive(p)
                        if (p.address != server || p.length < 12) continue
                        if (Packets.u16(buf, 0) != q.id) continue
                        val resp = buf.copyOf(p.length)
                        forwardedQueries.incrementAndGet()
                        val names = Dns.learn(resp, q.name, domains)
                        val policy = env.policy
                        if (policy != null && names.any { policy.domainBlocked(it) }) {
                            blockedQueries.incrementAndGet()
                            reply(Dns.synth(query, q, Dns.NXDOMAIN))
                        } else {
                            reply(resp)
                        }
                        return
                    }
                }
            } catch (e: java.net.SocketTimeoutException) {
                // try next server
            } catch (e: Exception) {
                if (env.running) Log.d(TAG, "DNS forward failed: ${e.javaClass.simpleName}")
            }
        }
        upstreamErrors.incrementAndGet()
        drop(size)
    }

    companion object {
        private const val TAG = "DfNetDns"
    }
}

/** Minimal DNS wire-format helpers (RFC 1035) for questions, synthesized responses and A/AAAA/CNAME answers. */
object Dns {
    const val NOERROR = 0
    const val SERVFAIL = 2
    const val NXDOMAIN = 3
    const val A = 1
    const val CNAME = 5
    const val AAAA = 28

    class Question(val id: Int, val name: String, val type: Int, val end: Int)

    fun parseQuestion(m: ByteArray): Question? {
        if (m.size < 12) return null
        val flags = Packets.u16(m, 2)
        if (flags and 0x8000 != 0) return null // not a query
        if (Packets.u16(m, 4) != 1) return null
        val (name, off) = readName(m, 12) ?: return null
        if (off + 4 > m.size) return null
        return Question(Packets.u16(m, 0), name, Packets.u16(m, off), off + 4)
    }

    /** Header + question of [query] with QR/RA set and the given RCODE; no records. */
    fun synth(query: ByteArray, q: Question, rcode: Int): ByteArray {
        val r = query.copyOf(q.end)
        val flags = Packets.u16(query, 2)
        val out = 0x8000 or (flags and 0x7900) or 0x0080 or (rcode and 0xF) // QR, opcode+RD kept, RA
        Packets.put16(r, 2, out)
        Packets.put16(r, 4, 1)
        Packets.put16(r, 6, 0); Packets.put16(r, 8, 0); Packets.put16(r, 10, 0)
        return r
    }

    /** Learns A/AAAA -> names from a response; returns every name seen (question, owners, CNAME targets). */
    fun learn(m: ByteArray, qname: String, table: DomainTable): Set<String> {
        val names = linkedSetOf(qname.lowercase())
        try {
            val qd = Packets.u16(m, 4)
            val an = Packets.u16(m, 6)
            var off = 12
            repeat(qd) { off = (readName(m, off) ?: return names).second + 4 }
            val addrs = ArrayList<IpKey>()
            repeat(an) {
                val (owner, o2) = readName(m, off) ?: return names
                if (o2 + 10 > m.size) return names
                val type = Packets.u16(m, o2)
                val rdlen = Packets.u16(m, o2 + 8)
                val rd = o2 + 10
                if (rd + rdlen > m.size) return names
                names.add(owner)
                when {
                    type == A && rdlen == 4 -> addrs.add(Packets.addrKey(m, rd, 4))
                    type == AAAA && rdlen == 16 -> addrs.add(Packets.addrKey(m, rd, 16))
                    type == CNAME -> readName(m, rd)?.let { names.add(it.first) }
                }
                off = rd + rdlen
            }
            for (a in addrs) table.learn(a, names)
        } catch (e: IndexOutOfBoundsException) {
            // malformed response: nothing learned
        }
        return names
    }

    /** Reads a possibly compressed name; returns (lower-case name, offset after the name in the original position). */
    fun readName(m: ByteArray, start: Int): Pair<String, Int>? {
        val sb = StringBuilder()
        var off = start
        var end = -1
        var jumps = 0
        while (true) {
            if (off >= m.size) return null
            val len = m[off].toInt() and 0xFF
            when {
                len == 0 -> {
                    if (end < 0) end = off + 1
                    return sb.toString().lowercase() to end
                }
                len and 0xC0 == 0xC0 -> {
                    if (off + 1 >= m.size || ++jumps > 32) return null
                    if (end < 0) end = off + 2
                    off = ((len and 0x3F) shl 8) or (m[off + 1].toInt() and 0xFF)
                }
                len and 0xC0 != 0 -> return null
                else -> {
                    if (off + 1 + len > m.size || sb.length > 255) return null
                    if (sb.isNotEmpty()) sb.append('.')
                    for (i in 1..len) sb.append((m[off + i].toInt() and 0xFF).toChar())
                    off += 1 + len
                }
            }
        }
    }
}
