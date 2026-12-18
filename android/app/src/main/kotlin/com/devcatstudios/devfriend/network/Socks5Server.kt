package com.devcatstudios.devfriend.network

import android.util.Log
import java.io.Closeable
import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.ConnectException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.util.Collections
import java.util.concurrent.ExecutorService
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Local SOCKS5 server (RFC 1928/1929) on 127.0.0.1 used only by the in-process hev-socks5-tunnel instance.
 * Username/password are random per session so other local apps cannot use it as an open proxy.
 * CONNECT and UDP ASSOCIATE are relayed through sockets that are protect()ed and bound to the underlying network.
 * Shaping is not done here (it happens per packet in [PacketPump]); this is a plain, fast relay.
 */
class Socks5Server(private val env: EngineEnv, private val user: String, private val pass: String) {
    private val server = ServerSocket()
    private val open: MutableSet<Closeable> = Collections.newSetFromMap(java.util.concurrent.ConcurrentHashMap())
    private val pool: ExecutorService = ThreadPoolExecutor(4, MAX_THREADS, 30, TimeUnit.SECONDS, SynchronousQueue()) { r ->
        Thread(null, r, "df-socks", 128 * 1024).apply { isDaemon = true }
    }
    @Volatile private var stopped = false

    val port: Int get() = server.localPort

    fun start() {
        server.reuseAddress = true
        server.bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 256)
        Thread(null, ::acceptLoop, "df-socks-accept", 128 * 1024).apply { isDaemon = true }.start()
    }

    fun stop() {
        stopped = true
        try { server.close() } catch (_: IOException) {}
        for (c in open.toList()) try { c.close() } catch (_: Exception) {}
        open.clear()
        pool.shutdownNow()
    }

    private fun <T : Closeable> track(c: T): T = c.also { open.add(it) }

    private fun release(vararg cs: Closeable?) {
        for (c in cs) if (c != null) {
            open.remove(c)
            try { c.close() } catch (_: Exception) {}
        }
    }

    private fun acceptLoop() {
        while (!stopped) {
            val s = try { server.accept() } catch (e: IOException) { if (stopped) return else continue }
            if (s.inetAddress?.isLoopbackAddress != true) {
                release(s); continue
            }
            track(s)
            try {
                pool.execute { session(s) }
            } catch (e: Exception) {
                release(s) // too many concurrent sessions: hev sees a failed handshake and resets that flow
            }
        }
    }

    private fun session(client: Socket) {
        try {
            client.tcpNoDelay = true
            client.soTimeout = 10_000
            val input = DataInputStream(client.getInputStream())
            val out = client.getOutputStream()
            // Greeting: require username/password (0x02).
            if (input.readUnsignedByte() != 5) throw IOException("bad version")
            val methods = ByteArray(input.readUnsignedByte()).also { input.readFully(it) }
            if (methods.none { it.toInt() == 2 }) {
                out.write(byteArrayOf(5, 0xFF.toByte())); out.flush(); throw IOException("no auth method")
            }
            out.write(byteArrayOf(5, 2)); out.flush()
            if (input.readUnsignedByte() != 1) throw IOException("bad auth version")
            val u = ByteArray(input.readUnsignedByte()).also { input.readFully(it) }
            val p = ByteArray(input.readUnsignedByte()).also { input.readFully(it) }
            val ok = MessageDigest.isEqual(u, user.toByteArray()) and MessageDigest.isEqual(p, pass.toByteArray())
            out.write(byteArrayOf(1, if (ok) 0 else 1)); out.flush()
            if (!ok) throw IOException("auth failed")
            // Request
            if (input.readUnsignedByte() != 5) throw IOException("bad version")
            val cmd = input.readUnsignedByte()
            input.readUnsignedByte()
            val dest = readAddress(input)
            when (cmd) {
                1 -> connect(client, input, out, dest)
                3 -> udpAssociate(client, input, out)
                else -> {
                    reply(out, 7, null); release(client)
                }
            }
        } catch (e: Exception) {
            release(client)
        }
    }

    private fun readAddress(input: DataInputStream): InetSocketAddress {
        val addr: InetAddress = when (input.readUnsignedByte()) {
            1 -> InetAddress.getByAddress(ByteArray(4).also { input.readFully(it) })
            4 -> InetAddress.getByAddress(ByteArray(16).also { input.readFully(it) })
            3 -> {
                val name = String(ByteArray(input.readUnsignedByte()).also { input.readFully(it) }, Charsets.US_ASCII)
                env.resolve(name) ?: throw IOException("unresolved")
            }
            else -> throw IOException("bad atyp")
        }
        val port = input.readUnsignedShort()
        return InetSocketAddress(addr, port)
    }

    private fun reply(out: OutputStream, code: Int, bound: InetSocketAddress?) {
        val a = bound?.address
        val ab = a?.address ?: byteArrayOf(0, 0, 0, 0)
        val head = byteArrayOf(5, code.toByte(), 0, if (ab.size == 16) 4 else 1)
        val port = bound?.port ?: 0
        out.write(head + ab + byteArrayOf((port ushr 8).toByte(), port.toByte()))
        out.flush()
    }

    private fun connect(client: Socket, input: InputStream, out: OutputStream, dest: InetSocketAddress) {
        val addr = dest.address
        if (env.isTunnelAddress(addr.address)) {
            reply(out, 5, null); release(client); return // nothing listens on the tunnel's own addresses (e.g. DoT probes)
        }
        if (addr is Inet6Address && !env.upstream.hasIpv6) {
            reply(out, 3, null); release(client); return
        }
        val remote = track(Socket())
        try {
            env.prepareSocket(remote)
            remote.tcpNoDelay = true
            remote.connect(dest, 10_000)
        } catch (e: Exception) {
            val code = when (e) {
                is ConnectException -> 5
                is NoRouteToHostException -> 4
                is SocketTimeoutException -> 4
                else -> 1
            }
            try { reply(out, code, null) } catch (_: IOException) {}
            release(client, remote); return
        }
        reply(out, 0, InetSocketAddress(remote.localAddress, remote.localPort))
        client.soTimeout = 0
        val done = AtomicInteger()
        val down = Runnable { pipe(remote.getInputStream(), client, remote, done) }
        try {
            pool.execute(down)
        } catch (e: Exception) {
            release(client, remote); return
        }
        pipe(input, remote, client, done)
    }

    /** Copies [from] into [to]; on EOF half-closes [to]. Both sockets close when both directions ended or on error. */
    private fun pipe(from: InputStream, to: Socket, other: Socket, done: AtomicInteger) {
        val buf = ByteArray(32 * 1024)
        try {
            val o = to.getOutputStream()
            while (true) {
                val n = from.read(buf)
                if (n < 0) break
                o.write(buf, 0, n)
            }
            try { to.shutdownOutput() } catch (_: IOException) {}
            if (done.incrementAndGet() >= 2) release(to, other)
        } catch (e: IOException) {
            release(to, other)
        }
    }

    private fun udpAssociate(client: Socket, input: InputStream, out: OutputStream) {
        val relay = track(DatagramSocket(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0)))
        val remote = track(DatagramSocket())
        try {
            env.prepareSocket(remote)
        } catch (e: Exception) {
            reply(out, 1, null); release(client, relay, remote); return
        }
        reply(out, 0, InetSocketAddress(relay.localAddress, relay.localPort))
        client.soTimeout = 0
        val peerRef = AtomicReference<InetSocketAddress?>(null)
        val fromRemote = Runnable {
            val buf = ByteArray(65535)
            try {
                while (true) {
                    val dp = DatagramPacket(buf, 22, buf.size - 22)
                    remote.receive(dp)
                    val to = peerRef.get() ?: continue
                    val src = dp.address
                    val ab = src.address
                    val hl = 4 + ab.size + 2
                    val start = 22 - hl
                    buf[start] = 0; buf[start + 1] = 0; buf[start + 2] = 0
                    buf[start + 3] = if (ab.size == 16) 4 else 1
                    System.arraycopy(ab, 0, buf, start + 4, ab.size)
                    buf[start + 4 + ab.size] = (dp.port ushr 8).toByte()
                    buf[start + 5 + ab.size] = dp.port.toByte()
                    relay.send(DatagramPacket(buf, start, hl + dp.length, to))
                }
            } catch (e: Exception) {
                release(client, relay, remote)
            }
        }
        val toRemote = Runnable {
            val buf = ByteArray(65535)
            try {
                while (true) {
                    val dp = DatagramPacket(buf, buf.size)
                    relay.receive(dp)
                    if (!dp.address.isLoopbackAddress) continue
                    val from = InetSocketAddress(dp.address, dp.port)
                    if (!peerRef.compareAndSet(null, from) && peerRef.get() != from) continue
                    val n = dp.length
                    if (n < 10 || buf[2].toInt() != 0) continue // fragments unsupported (RFC 1928 allows dropping)
                    val (addr, hl) = when (buf[3].toInt()) {
                        1 -> InetAddress.getByAddress(buf.copyOfRange(4, 8)) to 10
                        4 -> if (n >= 22) InetAddress.getByAddress(buf.copyOfRange(4, 20)) to 22 else continue
                        3 -> {
                            val l = buf[4].toInt() and 0xFF
                            if (n < 7 + l) continue
                            (env.resolve(String(buf, 5, l, Charsets.US_ASCII)) ?: continue) to (7 + l)
                        }
                        else -> continue
                    }
                    val port = Packets.u16(buf, hl - 2)
                    if (env.isTunnelAddress(addr.address)) continue
                    if (addr is Inet6Address && !env.upstream.hasIpv6) continue
                    if (addr is Inet4Address || addr is Inet6Address) {
                        try {
                            remote.send(DatagramPacket(buf, hl, n - hl, InetSocketAddress(addr, port)))
                        } catch (e: IOException) {
                            // unreachable destination: datagram lost, association stays up
                        }
                    }
                }
            } catch (e: Exception) {
                release(client, relay, remote)
            }
        }
        try {
            pool.execute(fromRemote)
            pool.execute(toRemote)
        } catch (e: Exception) {
            release(client, relay, remote); return
        }
        // The association lives as long as the control connection (RFC 1928 §7).
        try {
            while (input.read() >= 0) { /* ignore */ }
        } catch (_: SocketException) {
        } catch (_: IOException) {
        }
        release(client, relay, remote)
    }

    companion object {
        private const val MAX_THREADS = 1024
        @Suppress("unused") private const val TAG = "DfNetSocks"
        fun log(msg: String) = Log.d(TAG, msg)
    }
}
