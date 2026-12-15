package com.example.devfriend.network

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.drawable.Icon
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import android.util.Log
import java.io.File
import java.io.FileDescriptor
import java.net.DatagramSocket
import java.net.Inet6Address
import java.net.InetAddress
import java.net.Socket
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/** Callback for control requests: (errorCode, message); both null on success. Invoked on the main thread. */
typealias ControlCallback = (String?, String?) -> Unit

/**
 * DevFriend Network Lab local-only VPN (spec §6.4). No remote server, no traffic capture, no TLS interception.
 *
 * Routes 0.0.0.0/0 and ::/0 of the scoped apps into a TUN interface. [PacketPump] applies the policies; TCP/UDP
 * flows are terminated by hev-socks5-tunnel (lwIP) and relayed by [Socks5Server] over sockets bound to the
 * underlying network; plain DNS and ICMP echo are handled in the pump. DevFriend itself is never routed.
 */
class DfVpnService : VpnService(), EngineEnv {
    private val control: ExecutorService = Executors.newSingleThreadExecutor { r -> Thread(r, "df-vpn-control") }
    private val main = Handler(Looper.getMainLooper())

    private var tun: ParcelFileDescriptor? = null
    private var pumpEnd: FileDescriptor? = null
    private var hevEnd: ParcelFileDescriptor? = null
    private var hevStarted = false
    private var socks: Socks5Server? = null
    private var pump: PacketPump? = null
    private var configFile: File? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private val domains = DomainTable()
    @Volatile private var active = false
    @Volatile private var lastPhaseConnected: Boolean? = null

    @Volatile override var upstream: Upstream = Upstream.NONE
        private set
    override val policy: Policy? get() = pump?.policy
    override val running: Boolean get() = active

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                goForeground(null)
                val req = intent.getStringExtra(EXTRA_REQUEST)
                val json = intent.getStringExtra(EXTRA_CONFIG)
                control.execute { doStart(json, req) }
            }
            ACTION_STOP -> control.execute { doStop(null) } // notification Stop action
            else -> if (!active) stopSelf() // always-on / unknown starts are not supported (SUPPORTS_ALWAYS_ON=false)
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() {
        // Another VPN took over or the user disconnected us in Settings.
        control.execute {
            if (!active) return@execute
            teardown()
            NetworkSession.set(this, "interrupted", err = "VPN_REVOKED: The VPN was disconnected by Android, the user or another VPN app.")
            finishService()
        }
    }

    override fun onDestroy() {
        if (active) {
            teardown()
            NetworkSession.set(this, "interrupted", err = "SERVICE_STOPPED: Android stopped the network simulation service.")
        }
        instance = null
        control.shutdownNow()
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    // ───────────────────────────── control ─────────────────────────────

    private fun doStart(json: String?, req: String?) {
        val cfg = try {
            SimConfig.fromJson(json ?: throw ConfigException("missing config"))
        } catch (e: Exception) {
            complete(req, "INVALID_CONFIG", e.message)
            if (!active) finishService()
            return
        }
        if (active) teardown() // start while running = restart with the new config
        val id = UUID.randomUUID().toString()
        val startedAt = System.currentTimeMillis()
        NetworkSession.restore(this)
        NetworkSession.engine = null
        NetworkSession.set(this, "starting", id, cfg, startedAt)
        try {
            establish(cfg)
            active = true
            NetworkSession.set(this, "running", id, cfg, startedAt)
            updateNotification()
            scheduleTick()
            complete(req, null, null)
        } catch (e: StartFailure) {
            Log.w(TAG, "start failed: ${e.code}")
            teardown()
            NetworkSession.set(this, "error", id, cfg, startedAt, "${e.code}: ${e.message}")
            complete(req, e.code, e.message)
            finishService()
        } catch (e: Exception) {
            Log.w(TAG, "start failed", e)
            teardown()
            NetworkSession.set(this, "error", id, cfg, startedAt, "START_FAILED: ${e.message}")
            complete(req, "START_FAILED", e.message ?: e.javaClass.simpleName)
            finishService()
        }
    }

    private class StartFailure(val code: String, message: String) : Exception(message)

    private fun establish(cfg: SimConfig) {
        if (prepare(this) != null) {
            throw StartFailure("VPN_CONSENT_REQUIRED", "VPN permission is not granted (or another VPN app took it over). Allow the VPN request first.")
        }
        HevTunnel.loadError?.let { throw StartFailure("ENGINE_UNAVAILABLE", "Native network engine failed to load: $it") }
        watchUpstream()
        val missing = ArrayList<String>()
        val b = Builder()
            .setSession("DevFriend Network Lab")
            .setMtu(MTU)
            .addAddress(TUN_V4, 24)
            .addAddress(TUN_V6, 64)
            .addRoute("0.0.0.0", 0)
            .addRoute("::", 0)
            .addDnsServer(DNS_V4)
            .addDnsServer(DNS_V6)
            .setBlocking(false)
            .setMetered(false) // metered-ness follows the underlying network
        upstream.network?.let { b.setUnderlyingNetworks(arrayOf(it)) }
        launchIntent()?.let { b.setConfigureIntent(it) }
        // Scope: exactly one of the allow/disallow list methods is used on this builder (spec §6.4).
        if (cfg.allApps) {
            b.addDisallowedApplication(packageName)
        } else {
            var added = 0
            for (p in cfg.packages) {
                if (p == packageName) continue
                try {
                    b.addAllowedApplication(p); added++
                } catch (e: PackageManager.NameNotFoundException) {
                    missing += p
                }
            }
            if (added == 0) throw StartFailure("NO_ELIGIBLE_APPS", "None of the selected apps is installed or visible to DevFriend.")
        }
        NetworkSession.scopeMissing = missing
        val iface = b.establish()
            ?: throw StartFailure("VPN_CONSENT_REQUIRED", "Android refused to create the VPN interface (permission revoked).")
        tun = iface

        // Tier 2: socketpair <-> hev (lwIP) <-> local SOCKS5 relay.
        val a = FileDescriptor()
        val c = FileDescriptor()
        Os.socketpair(OsConstants.AF_UNIX, OsConstants.SOCK_SEQPACKET, 0, a, c)
        for (fd in arrayOf(a, c)) {
            Os.setsockoptInt(fd, OsConstants.SOL_SOCKET, OsConstants.SO_SNDBUF, 2 shl 20)
            Os.setsockoptInt(fd, OsConstants.SOL_SOCKET, OsConstants.SO_RCVBUF, 2 shl 20)
        }
        Os.fcntlInt(a, OsConstants.F_SETFL, OsConstants.O_NONBLOCK)
        pumpEnd = a
        hevEnd = ParcelFileDescriptor.dup(c)
        Os.close(c)

        val rnd = SecureRandom()
        fun token(): String = ByteArray(16).also { rnd.nextBytes(it) }.joinToString("") { "%02x".format(it) }
        val user = token()
        val pass = token()
        val server = Socks5Server(this, user, pass)
        socks = server
        server.start()
        val file = File(noBackupFilesDir, "hev-socks5-tunnel.yml")
        file.writeText(
            """
            |tunnel:
            |  mtu: $MTU
            |  ipv4: 198.18.0.1
            |  ipv6: 'fc00::1'
            |  icmp: 'off'
            |socks5:
            |  port: ${server.port}
            |  address: 127.0.0.1
            |  udp: 'udp'
            |  username: '$user'
            |  password: '$pass'
            |misc:
            |  connect-timeout: 10000
            |  tcp-read-write-timeout: 300000
            |  udp-read-write-timeout: 60000
            |  log-file: null
            |  log-level: error
            |""".trimMargin()
        )
        file.setReadable(false, false); file.setReadable(true, true)
        configFile = file
        if (!HevTunnel.TProxyStartService(file.absolutePath, hevEnd!!.fd)) {
            throw StartFailure("ENGINE_START_FAILED", "The user-space TCP/IP engine did not start.")
        }
        hevStarted = true

        val p = PacketPump(this, iface.fileDescriptor, a, Policy(cfg, System.nanoTime()), domains, PumpCounters()) { reason ->
            control.execute {
                if (!active) return@execute
                Log.w(TAG, "engine failure: $reason")
                teardown()
                NetworkSession.set(this, "interrupted", err = "ENGINE_STOPPED: $reason")
                finishService()
            }
        }
        pump = p
        NetworkSession.engine = Stats(p)
        p.start()
    }

    private class Stats(val pump: PacketPump) : EngineStats {
        override val counters get() = pump.counters
        override val policy get() = pump.policy
        override val dnsStats: Map<String, Long>
            get() = mapOf(
                "forwarded" to pump.dns.forwardedQueries.get(),
                "blocked" to pump.dns.blockedQueries.get(),
                "failed" to pump.dns.failedQueries.get(),
                "upstreamErrors" to pump.dns.upstreamErrors.get(),
            )
        override val icmpStats: Map<String, Long>
            get() = mapOf("forwarded" to pump.icmp.forwarded.get(), "failed" to pump.icmp.failures.get())
    }

    /** Live update. Same scope: atomic policy swap. Scope change: the interface is rebuilt in the same session. */
    private fun doUpdate(cfg: SimConfig, cb: ControlCallback) {
        val p = pump
        val current = NetworkSession.config
        if (!active || p == null || current == null) {
            post(cb, "NOT_RUNNING", "No network simulation is running.")
            return
        }
        if (!cfg.sameScope(current)) {
            val id = NetworkSession.sessionId
            val started = NetworkSession.startedAtMs
            teardown()
            NetworkSession.set(this, "starting", id, cfg, started)
            try {
                establish(cfg)
                active = true
                NetworkSession.set(this, "running", id, cfg, started)
                updateNotification()
                scheduleTick()
                post(cb, null, null)
            } catch (e: Exception) {
                teardown()
                val code = (e as? StartFailure)?.code ?: "START_FAILED"
                NetworkSession.set(this, "error", id, cfg, started, "$code: ${e.message}")
                post(cb, code, e.message)
                finishService()
            }
            return
        }
        val old = p.policy
        val sameTimeline = old.config.mode == cfg.mode && old.config.intermittent == cfg.intermittent
        p.update(Policy(cfg, if (sameTimeline) old.timelineStartNs else System.nanoTime()))
        NetworkSession.updateConfig(cfg, this)
        updateNotification()
        post(cb, null, null)
    }

    private fun doStop(cb: ControlCallback?) {
        val wasActive = active
        teardown()
        if (wasActive || NetworkSession.state != "idle") NetworkSession.set(this, "idle")
        finishService()
        if (cb != null) post(cb, null, null)
    }

    /** Idempotent, deterministic release of every resource. Runs on the control thread (or onDestroy). */
    @Synchronized
    private fun teardown() {
        active = false
        main.removeCallbacksAndMessages(null)
        pump?.stop()
        pump = null
        if (hevStarted) {
            try { HevTunnel.TProxyStopService() } catch (e: Throwable) { Log.w(TAG, "hev stop: ${e.message}") }
            hevStarted = false
        }
        socks?.stop()
        socks = null
        try { hevEnd?.close() } catch (_: Exception) {}
        hevEnd = null
        pumpEnd?.let { try { Os.close(it) } catch (_: Exception) {} }
        pumpEnd = null
        try { tun?.close() } catch (_: Exception) {}
        tun = null
        netCallback?.let { try { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) } catch (_: Exception) {} }
        netCallback = null
        configFile?.delete()
        configFile = null
        domains.clear()
        lastPhaseConnected = null
    }

    private fun finishService() {
        main.post {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    private fun complete(req: String?, code: String?, msg: String?) {
        val cb = req?.let { pending.remove(it) } ?: return
        post(cb, code, msg)
    }

    private fun post(cb: ControlCallback, code: String?, msg: String?) {
        Handler(Looper.getMainLooper()).post { cb(code, msg) }
    }

    private fun scheduleTick() {
        main.postDelayed(object : Runnable {
            override fun run() {
                if (!active) return
                NetworkSession.tick()
                val ph = pump?.policy?.phase(System.nanoTime())
                if (ph != null && ph.connected != lastPhaseConnected) {
                    lastPhaseConnected = ph.connected
                    updateNotification()
                }
                main.postDelayed(this, 1000)
            }
        }, 1000)
    }

    // ───────────────────────────── upstream ─────────────────────────────

    private fun watchUpstream() {
        val cm = getSystemService(ConnectivityManager::class.java)
        refreshUpstream(cm, cm.activeNetwork)
        if (netCallback != null) return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = refreshUpstream(cm, network)
            override fun onLinkPropertiesChanged(network: Network, lp: LinkProperties) = refreshUpstream(cm, network)
            override fun onLost(network: Network) {
                if (upstream.network == network) refreshUpstream(cm, null)
            }
        }
        // DevFriend is never routed through its own VPN, so its default network is the underlying one.
        cm.registerDefaultNetworkCallback(cb, main)
        netCallback = cb
    }

    private fun refreshUpstream(cm: ConnectivityManager, network: Network?) {
        val caps = network?.let { cm.getNetworkCapabilities(it) }
        if (network != null && caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) return
        val lp = network?.let { cm.getLinkProperties(it) }
        val v6 = lp != null && lp.linkAddresses.any { la ->
            val a = la.address
            a is Inet6Address && !a.isLinkLocalAddress && !a.isSiteLocalAddress && !a.isLoopbackAddress &&
                (a.address[0].toInt() and 0xFE) != 0xFC
        } && lp.routes.any { it.isDefaultRoute && it.destination.address is Inet6Address }
        upstream = Upstream(network, lp?.dnsServers ?: emptyList(), v6)
        if (tun != null) {
            try { setUnderlyingNetworks(network?.let { arrayOf(it) }) } catch (_: Exception) {}
        }
    }

    // ───────────────────────────── EngineEnv ─────────────────────────────

    override fun prepareSocket(s: Socket) {
        protect(s)
        upstream.network?.bindSocket(s)
    }

    override fun prepareSocket(s: DatagramSocket) {
        protect(s)
        upstream.network?.bindSocket(s)
    }

    override fun prepareFd(fd: FileDescriptor) {
        ParcelFileDescriptor.dup(fd).use { protect(it.fd) }
        upstream.network?.bindSocket(fd)
    }

    override fun isTunnelResolver(addr: ByteArray): Boolean = addr.contentEquals(DNS_V4_B) || addr.contentEquals(DNS_V6_B)

    override fun isTunnelAddress(addr: ByteArray): Boolean = when (addr.size) {
        4 -> addr[0] == TUN_V4_B[0] && addr[1] == TUN_V4_B[1] && addr[2] == TUN_V4_B[2] // 10.233.0.0/24
        16 -> (0 until 8).all { addr[it] == TUN_V6_B[it] } // fd5f:df00:ad1e::/64
        else -> false
    }

    override fun resolve(name: String): InetAddress? = try {
        (upstream.network?.getAllByName(name) ?: InetAddress.getAllByName(name)).firstOrNull()
    } catch (e: Exception) {
        null
    }

    // ───────────────────────────── notification ─────────────────────────────

    private fun launchIntent(): PendingIntent? {
        val i = packageManager.getLaunchIntentForPackage(packageName) ?: return null
        return PendingIntent.getActivity(this, 0, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    private fun goForeground(cfg: SimConfig?) {
        val n = buildNotification(cfg)
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
    }

    private fun updateNotification() {
        if (!active) return
        val cfg = NetworkSession.config
        main.post {
            if (active) getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(cfg))
        }
    }

    private fun buildNotification(cfg: SimConfig?): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Network Lab session", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while a network simulation is running, with a Stop action."
                    setShowBadge(false)
                }
            )
        }
        val stop = PendingIntent.getService(
            this, 1, Intent(this, DfVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val icon = smallIcon()
        val title = if (cfg == null) "Network Lab is starting" else "Network Lab: ${cfg.label}"
        val text = cfg?.let { summary(it) } ?: "Preparing the local VPN"
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(icon)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setContentIntent(launchIntent())
            .addAction(Notification.Action.Builder(icon, "Stop", stop).build())
            .build()
    }

    private fun summary(c: SimConfig): String {
        fun rate(k: Int?): String = when {
            k == null -> "unlimited"
            k == 0 -> "blocked"
            k >= 1000 && k % 1000 == 0 -> "${k / 1000} Mbps"
            k >= 1000 -> "${"%.1f".format(k / 1000.0)} Mbps"
            else -> "$k kbps"
        }
        val scope = if (c.allApps) "all eligible apps" else "${c.packages.size} app" + (if (c.packages.size == 1) "" else "s")
        val parts = ArrayList<String>()
        when (c.mode) {
            "offline" -> parts += "Offline (all scoped traffic dropped)"
            else -> {
                if (c.mode == "intermittent") {
                    val ph = pump?.policy?.phase(System.nanoTime())
                    parts += "Intermittent ${c.intermittent?.connectedSeconds}s on / ${c.intermittent?.blockedSeconds}s off" +
                        (if (ph != null) " (now ${if (ph.connected) "connected" else "blocked"})" else "")
                }
                parts += "Down ${rate(c.downKbps)}, up ${rate(c.upKbps)}"
                if (c.latencyMs > 0 || c.jitterMs > 0) parts += "+${c.latencyMs} ms" + (if (c.jitterMs > 0) " ±${c.jitterMs} ms" else "")
                if (c.lossPercent > 0) parts += "${c.lossPercent}% loss"
            }
        }
        if (c.blockedDomains.isNotEmpty() || c.blockedCidrs.isNotEmpty()) parts += "${c.blockedDomains.size + c.blockedCidrs.size} block rules"
        if (c.dnsFailure != "none") parts += "DNS ${c.dnsFailure}"
        parts += "Scope: $scope"
        return parts.joinToString(" · ")
    }

    /** Monochrome signal-bars glyph drawn at runtime (no extra resources). */
    private fun smallIcon(): Icon {
        val s = (24 * resources.displayMetrics.density).toInt().coerceAtLeast(24)
        val bmp = Bitmap.createBitmap(s, s, Bitmap.Config.ARGB_8888)
        val cv = Canvas(bmp)
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        val w = s / 6f
        for (i in 0 until 4) {
            val h = s * (0.3f + 0.22f * i)
            val x = s * 0.1f + i * (w * 1.35f)
            cv.drawRoundRect(x, s * 0.92f - h, x + w, s * 0.92f, w / 3, w / 3, p)
        }
        return Icon.createWithBitmap(bmp)
    }

    companion object {
        private const val TAG = "DfVpnService"
        const val ACTION_START = "com.example.devfriend.network.START"
        const val ACTION_STOP = "com.example.devfriend.network.STOP"
        const val EXTRA_CONFIG = "config"
        const val EXTRA_REQUEST = "request"
        private const val CHANNEL = "df_network_lab"
        private const val NOTIFICATION_ID = 4107
        const val MTU = 1500
        const val TUN_V4 = "10.233.0.1"
        const val DNS_V4 = "10.233.0.2"
        const val TUN_V6 = "fd5f:df00:ad1e::1"
        const val DNS_V6 = "fd5f:df00:ad1e::2"
        private val TUN_V4_B = InetAddress.getByName(TUN_V4).address
        private val DNS_V4_B = InetAddress.getByName(DNS_V4).address
        private val TUN_V6_B = InetAddress.getByName(TUN_V6).address
        private val DNS_V6_B = InetAddress.getByName(DNS_V6).address

        @Volatile var instance: DfVpnService? = null
            private set
        private val pending = ConcurrentHashMap<String, ControlCallback>()

        val isActive: Boolean get() = instance?.active == true

        /** Starts (or restarts) a session. [cb] runs on the main thread when the session is running or failed. */
        fun start(ctx: Context, cfg: SimConfig, cb: ControlCallback) {
            val req = UUID.randomUUID().toString()
            pending[req] = cb
            val i = Intent(ctx, DfVpnService::class.java)
                .setAction(ACTION_START)
                .putExtra(EXTRA_CONFIG, cfg.toJson())
                .putExtra(EXTRA_REQUEST, req)
            try {
                ctx.startForegroundService(i)
            } catch (e: Exception) {
                pending.remove(req)
                cb("START_FAILED", "Android did not allow the network service to start: ${e.message}")
                return
            }
            Handler(Looper.getMainLooper()).postDelayed({
                pending.remove(req)?.invoke("START_TIMEOUT", "The network engine did not start within 20 seconds.")
            }, 20_000)
        }

        fun update(cfg: SimConfig, cb: ControlCallback) {
            val s = instance
            if (s == null || !s.active) {
                cb("NOT_RUNNING", "No network simulation is running."); return
            }
            s.control.execute { s.doUpdate(cfg, cb) }
        }

        /** Idempotent. Also clears an interrupted/error state left by a previous session. */
        fun stop(ctx: Context, cb: ControlCallback) {
            val s = instance
            if (s == null) {
                NetworkSession.restore(ctx)
                if (NetworkSession.state != "idle") NetworkSession.set(ctx, "idle")
                cb(null, null)
                return
            }
            try {
                s.control.execute { s.doStop(cb) }
            } catch (e: Exception) {
                cb(null, null) // service already shutting down
            }
        }

    }
}
