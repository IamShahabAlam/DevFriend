package com.devcatstudios.devfriend.network

import android.net.Network
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import android.util.Log
import java.io.FileDescriptor
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.ThreadLocalRandom
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.locks.ReentrantLock

/** Snapshot of the underlying (non-VPN) network the engine forwards to. */
class Upstream(val network: Network?, val dnsServers: List<InetAddress>, val hasIpv6: Boolean) {
    companion object {
        val NONE = Upstream(null, emptyList(), false)
    }
}

/** What the pump, DNS/ICMP forwarders and the SOCKS server need from the running service. */
interface EngineEnv {
    val upstream: Upstream
    val policy: Policy?
    val running: Boolean
    fun prepareSocket(s: Socket)
    fun prepareSocket(s: DatagramSocket)
    fun prepareFd(fd: FileDescriptor)
    fun isTunnelResolver(addr: ByteArray): Boolean
    fun isTunnelAddress(addr: ByteArray): Boolean
    fun resolve(name: String): InetAddress?
}

/** Counters published in session events (traffic metadata only; no payloads are stored). */
class PumpCounters {
    val bytesUp = AtomicLong()
    val bytesDown = AtomicLong()
    val packetsUp = AtomicLong()
    val packetsDown = AtomicLong()
    val droppedPackets = AtomicLong()
    val droppedBytes = AtomicLong()
    val droppedBlocked = AtomicLong() // offline / intermittent blocked phase / 0 kbps direction
    val droppedRule = AtomicLong() // CIDR / learned-domain IP rules
    val droppedLoss = AtomicLong() // configured probabilistic loss
    val droppedQueue = AtomicLong() // shaper queue full (backpressure) or write would block
    val droppedOther = AtomicLong() // malformed, DNS upstream failure / timeout mode

    fun drop(bytes: Int, reason: AtomicLong) {
        droppedPackets.incrementAndGet(); droppedBytes.addAndGet(bytes.toLong()); reason.incrementAndGet()
    }
}

/**
 * The packet pump: TUN fd <-> policies/shapers <-> socketpair (hev-socks5-tunnel's "tun").
 *
 * Uplink (app -> network): TUN read -> block/rule/loss checks -> uplink shaper -> hev (TCP/UDP), DNS handler (UDP/53)
 * or ICMP echo forwarder. Downlink (network -> app): hev read / DNS & ICMP replies -> block/rule/loss -> downlink
 * shaper -> TUN write. Two reader threads use poll() with a timeout so stop() is deterministic; one scheduler
 * thread services both shapers on the monotonic clock.
 */
class PacketPump(
    private val env: EngineEnv,
    private val tunFd: FileDescriptor,
    private val hevFd: FileDescriptor?,
    initial: Policy,
    private val domains: DomainTable,
    val counters: PumpCounters,
    private val onFatal: (String) -> Unit,
) {
    @Volatile var policy: Policy = initial
        private set
    @Volatile private var running = false

    private val lock = ReentrantLock()
    private val wake = lock.newCondition()
    private val up = DirectionShaper { counters.drop(it, counters.droppedQueue) }
    private val down = DirectionShaper { counters.drop(it, counters.droppedQueue) }
    private val threads = ArrayList<Thread>()

    val dns = DnsHandler(env, domains, { injectDownlink(it) }, { counters.drop(it, counters.droppedOther) })
    val icmp = IcmpForwarder(env) { injectDownlink(it) }

    fun start() {
        running = true
        applyShaping(policy)
        threads += Thread(null, { readLoop(tunFd, true) }, "df-pump-up", 256 * 1024)
        if (hevFd != null) threads += Thread(null, { readLoop(hevFd, false) }, "df-pump-down", 256 * 1024)
        threads += Thread(null, ::schedulerLoop, "df-pump-sched", 256 * 1024)
        threads.forEach { it.isDaemon = true; it.priority = Thread.MAX_PRIORITY; it.start() }
    }

    /** Atomically swaps the policy (live update). */
    fun update(p: Policy) {
        policy = p
        applyShaping(p)
    }

    fun stop() {
        running = false
        lock.lock()
        try { wake.signalAll() } finally { lock.unlock() }
        for (t in threads) try { t.join(1500) } catch (_: InterruptedException) {}
        threads.clear()
        dns.shutdown()
        icmp.shutdown()
        lock.lock()
        try { up.clear(); down.clear() } finally { lock.unlock() }
    }

    private fun applyShaping(p: Policy) {
        val now = System.nanoTime()
        val c = p.config
        lock.lock()
        try {
            val shape = c.mode != "offline"
            up.configure(if (shape) c.upKbps else null, if (shape) c.latencyMs else 0, if (shape) c.jitterMs else 0, now)
            down.configure(if (shape) c.downKbps else null, if (shape) c.latencyMs else 0, if (shape) c.jitterMs else 0, now)
            wake.signalAll()
        } finally {
            lock.unlock()
        }
    }

    private fun readLoop(fd: FileDescriptor, uplink: Boolean) {
        val buf = ByteArray(65536)
        val pfd = StructPollfd().apply { this.fd = fd; events = OsConstants.POLLIN.toShort() }
        val fds = arrayOf(pfd)
        val ip = IpInfo()
        while (running) {
            try {
                pfd.revents = 0
                if (Os.poll(fds, 250) <= 0) continue
                val re = pfd.revents.toInt()
                if (re and OsConstants.POLLIN == 0 && re and (OsConstants.POLLERR or OsConstants.POLLHUP or OsConstants.POLLNVAL) != 0) {
                    if (running) onFatal(if (uplink) "TUN_CLOSED" else "ENGINE_CLOSED")
                    return
                }
                val n = Os.read(fd, buf, 0, buf.size)
                if (n <= 0) {
                    if (n == 0 && running) {
                        onFatal(if (uplink) "TUN_CLOSED" else "ENGINE_CLOSED"); return
                    }
                    continue
                }
                val pkt = buf.copyOf(n)
                if (uplink) onUplink(pkt, ip) else onDownlink(pkt, ip)
            } catch (e: ErrnoException) {
                if (e.errno == OsConstants.EAGAIN || e.errno == OsConstants.EINTR) continue
                if (running) {
                    Log.w(TAG, "pump read failed: ${e.message}")
                    onFatal(if (uplink) "TUN_READ_FAILED" else "ENGINE_READ_FAILED")
                }
                return
            } catch (e: Exception) {
                if (running) Log.w(TAG, "pump error: ${e.javaClass.simpleName}")
            }
        }
    }

    private fun ruleBlocked(p: Policy, pkt: ByteArray, ip: IpInfo, useDst: Boolean): Boolean {
        val off = if (useDst) ip.dstOff else ip.srcOff
        if (p.cidrs.isNotEmpty()) {
            if (env.isTunnelAddress(pkt.copyOfRange(off, off + ip.addrLen))) return false
            for (c in p.cidrs) if (c.matches(pkt, off, ip.addrLen)) return true
        }
        if (p.domains.isNotEmpty()) {
            val names = domains.names(Packets.addrKey(pkt, off, ip.addrLen))
            if (names != null && names.any { p.domainBlocked(it) }) return true
        }
        return false
    }

    private fun lost(p: Policy): Boolean = p.lossProb > 0 && ThreadLocalRandom.current().nextDouble() < p.lossProb

    private fun onUplink(pkt: ByteArray, ip: IpInfo) {
        val p = policy
        val now = System.nanoTime()
        ip.parse(pkt, pkt.size)
        if (!ip.valid) return counters.drop(pkt.size, counters.droppedOther)
        if (p.blockAll(now) || p.config.upKbps == 0) return counters.drop(pkt.size, counters.droppedBlocked)
        if (ruleBlocked(p, pkt, ip, true)) return counters.drop(pkt.size, counters.droppedRule)
        if (lost(p)) return counters.drop(pkt.size, counters.droppedLoss)
        val kind = when {
            ip.protocol == Packets.UDP && ip.dstPort(pkt, pkt.size) == 53 -> KIND_DNS
            ip.isIcmpEchoRequest(pkt, pkt.size) -> KIND_ICMP
            else -> KIND_HEV
        }
        submit(up, QueuedPacket(pkt, kind), now)
    }

    private fun onDownlink(pkt: ByteArray, ip: IpInfo) {
        val p = policy
        val now = System.nanoTime()
        ip.parse(pkt, pkt.size)
        if (!ip.valid) return counters.drop(pkt.size, counters.droppedOther)
        if (p.blockAll(now) || p.config.downKbps == 0) return counters.drop(pkt.size, counters.droppedBlocked)
        if (ruleBlocked(p, pkt, ip, false)) return counters.drop(pkt.size, counters.droppedRule)
        if (lost(p)) return counters.drop(pkt.size, counters.droppedLoss)
        submit(down, QueuedPacket(pkt, KIND_TUN), now)
    }

    private fun injectDownlink(pkt: ByteArray) {
        if (running) onDownlink(pkt, IpInfo())
    }

    private fun submit(s: DirectionShaper, q: QueuedPacket, now: Long) {
        lock.lock()
        val direct: Boolean
        try {
            direct = !s.shaping && s.idle
            if (!direct && s.enqueue(q, now)) wake.signal()
        } finally {
            lock.unlock()
        }
        if (direct) emit(q)
    }

    private fun schedulerLoop() {
        val out = ArrayList<QueuedPacket>(64)
        while (running) {
            lock.lock()
            try {
                val now = System.nanoTime()
                out.clear()
                val next = minOf(up.poll(now, out), down.poll(now, out))
                if (out.isEmpty()) {
                    val wait = if (next == Long.MAX_VALUE) 250_000_000L else (next - now).coerceIn(20_000L, 250_000_000L)
                    wake.awaitNanos(wait)
                    continue
                }
            } catch (_: InterruptedException) {
                continue
            } finally {
                lock.unlock()
            }
            for (q in out) emit(q)
        }
    }

    private fun emit(q: QueuedPacket) {
        val pkt = q.data
        when (q.kind) {
            KIND_TUN -> if (write(tunFd, pkt)) {
                counters.bytesDown.addAndGet(pkt.size.toLong()); counters.packetsDown.incrementAndGet()
            }
            KIND_HEV -> if (hevFd != null && write(hevFd, pkt)) {
                counters.bytesUp.addAndGet(pkt.size.toLong()); counters.packetsUp.incrementAndGet()
            }
            KIND_DNS, KIND_ICMP -> {
                counters.bytesUp.addAndGet(pkt.size.toLong()); counters.packetsUp.incrementAndGet()
                val ip = IpInfo().parse(pkt, pkt.size)
                if (q.kind == KIND_DNS) dns.handle(pkt, ip, policy) else icmp.handle(pkt, ip)
            }
        }
    }

    private fun write(fd: FileDescriptor, pkt: ByteArray): Boolean {
        return try {
            Os.write(fd, pkt, 0, pkt.size) == pkt.size
        } catch (e: ErrnoException) {
            counters.drop(pkt.size, counters.droppedQueue) // EAGAIN/ENOBUFS: device queue full
            false
        } catch (e: Exception) {
            counters.drop(pkt.size, counters.droppedOther)
            false
        }
    }

    companion object {
        private const val TAG = "DfNetPump"
        const val KIND_HEV = 0
        const val KIND_DNS = 1
        const val KIND_ICMP = 2
        const val KIND_TUN = 3

    }
}
