package com.devcatstudios.devfriend.network

import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import java.io.FileDescriptor
import java.net.InetAddress
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/**
 * Forwards ICMP/ICMPv6 echo requests from scoped apps through unprivileged ping sockets (SOCK_DGRAM +
 * IPPROTO_ICMP[V6]) bound to the underlying network, and injects the real echo reply. Without this, lwIP would
 * either drop pings or answer them locally (which would fake reachability).
 */
class IcmpForwarder(
    private val env: EngineEnv,
    private val inject: (ByteArray) -> Unit,
) {
    val forwarded = AtomicLong()
    val failures = AtomicLong()

    private val pool = ThreadPoolExecutor(1, 8, 30, TimeUnit.SECONDS, ArrayBlockingQueue(32)) { r ->
        Thread(null, r, "df-icmp", 128 * 1024).apply { isDaemon = true }
    }

    fun shutdown() {
        pool.shutdownNow()
    }

    /** [pkt] is a full IP packet carrying an echo request (already passed the uplink policies). */
    fun handle(pkt: ByteArray, ip: IpInfo) {
        val off = ip.l4Offset
        val msg = pkt.copyOfRange(off, pkt.size)
        val src = pkt.copyOfRange(ip.srcOff, ip.srcOff + ip.addrLen)
        val dst = pkt.copyOfRange(ip.dstOff, ip.dstOff + ip.addrLen)
        if (ip.version == 6 && !env.upstream.hasIpv6) {
            failures.incrementAndGet(); return
        }
        try {
            pool.execute { forward(msg, src, dst, ip.version == 6) }
        } catch (e: Exception) {
            failures.incrementAndGet()
        }
    }

    private fun forward(msg: ByteArray, src: ByteArray, dst: ByteArray, v6: Boolean) {
        val id = Packets.u16(msg, 4)
        val seq = Packets.u16(msg, 6)
        var fd: FileDescriptor? = null
        try {
            fd = if (v6) Os.socket(OsConstants.AF_INET6, OsConstants.SOCK_DGRAM, OsConstants.IPPROTO_ICMPV6)
            else Os.socket(OsConstants.AF_INET, OsConstants.SOCK_DGRAM, OsConstants.IPPROTO_ICMP)
            env.prepareFd(fd)
            val target = InetAddress.getByAddress(dst)
            Os.sendto(fd, msg, 0, msg.size, 0, target, 0)
            val buf = ByteArray(65535)
            val deadline = System.nanoTime() + 5_000_000_000L
            val pfd = StructPollfd().apply { this.fd = fd; events = OsConstants.POLLIN.toShort() }
            while (env.running) {
                val left = ((deadline - System.nanoTime()) / 1_000_000L).toInt()
                if (left <= 0) break
                if (Os.poll(arrayOf(pfd), minOf(left, 250)) <= 0) continue
                val n = Os.recvfrom(fd, buf, 0, buf.size, 0, null)
                if (n < 8) continue
                val type = buf[0].toInt() and 0xFF
                val isReply = if (v6) type == 129 else type == 0
                if (!isReply || Packets.u16(buf, 6) != seq) continue
                Packets.put16(buf, 4, id) // the kernel rewrites the identifier for ping sockets: restore it
                val proto = if (v6) Packets.ICMPV6 else Packets.ICMP
                inject(Packets.buildIp(dst, src, proto, buf, n))
                forwarded.incrementAndGet()
                return
            }
            failures.incrementAndGet()
        } catch (e: Exception) {
            failures.incrementAndGet()
        } finally {
            if (fd != null) try { Os.close(fd) } catch (_: Exception) {}
        }
    }
}
