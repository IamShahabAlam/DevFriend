package com.devcatstudios.devfriend.network

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import java.net.Inet6Address
import java.util.Collections
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Channel `devfriend/network` + EventChannel `devfriend/network/events`
 * (contract: lib/core/platform/contracts/network_engine.dart, ChannelNetworkEngine).
 *
 * Methods: support, prepare, visibleApps, start, update, stop, currentState, connectionInfo, openNetworkSettings.
 * Every exception is converted to `result.error(code, message, null)` here; nothing blocks the main thread.
 */
class NetworkBridge : FlutterPlugin, ActivityAware, PluginRegistry.ActivityResultListener {
    private var channel: MethodChannel? = null
    private var events: EventChannel? = null
    private var ctx: Context? = null
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var executor: ExecutorService? = null
    private val main = Handler(Looper.getMainLooper())
    private var pendingPrepare: MethodChannel.Result? = null
    private var sinkListener: ((Map<String, Any?>) -> Unit)? = null
    private val vpnNetworks: MutableSet<Network> = Collections.synchronizedSet(HashSet())
    private var vpnCallback: ConnectivityManager.NetworkCallback? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val c = binding.applicationContext
        ctx = c
        executor = Executors.newSingleThreadExecutor { r -> Thread(r, "df-net-bridge") }
        NetworkSession.restore(c)
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result -> handle(call, result) }
        }
        events = EventChannel(binding.binaryMessenger, EVENTS).also { ev ->
            ev.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                    sinkListener?.let { NetworkSession.removeListener(it) }
                    val l: (Map<String, Any?>) -> Unit = { m -> sink.success(m) }
                    sinkListener = l
                    NetworkSession.addListener(l)
                    sink.success(NetworkSession.snapshot())
                }

                override fun onCancel(arguments: Any?) {
                    sinkListener?.let { NetworkSession.removeListener(it) }
                    sinkListener = null
                }
            })
        }
        watchVpns(c)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        events?.setStreamHandler(null)
        events = null
        sinkListener?.let { NetworkSession.removeListener(it) }
        sinkListener = null
        vpnCallback?.let { cb ->
            try { ctx?.getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb) } catch (_: Exception) {}
        }
        vpnCallback = null
        executor?.shutdown()
        executor = null
        ctx = null
        // The VPN service is independent of the Flutter engine: it keeps running until Stop.
    }

    // ───────────────────────────── ActivityAware ─────────────────────────────

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = attach(binding)
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = attach(binding)
    override fun onDetachedFromActivityForConfigChanges() = detach(false)
    override fun onDetachedFromActivity() = detach(true)

    private fun attach(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addActivityResultListener(this)
    }

    private fun detach(final: Boolean) {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
        activity = null
        if (final) {
            pendingPrepare?.success(false)
            pendingPrepare = null
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_VPN_CONSENT) return false
        val r = pendingPrepare ?: return true
        pendingPrepare = null
        val c = ctx
        val granted = resultCode == Activity.RESULT_OK && c != null && VpnService.prepare(c) == null
        r.success(granted)
        return true
    }

    // ───────────────────────────── methods ─────────────────────────────

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val c = ctx ?: return result.error("UNAVAILABLE", "Network engine is not attached.", null)
        try {
            when (call.method) {
                "support" -> background(result) { support(c) }
                "prepare" -> prepare(c, result)
                "visibleApps" -> background(result) { visibleApps(c) }
                "start" -> {
                    val cfg = parse(call, result) ?: return
                    if (VpnService.prepare(c) != null) {
                        val other = otherVpnActive(c)
                        return result.error(
                            if (other) "VPN_CONFLICT" else "VPN_CONSENT_REQUIRED",
                            if (other) "Another VPN app is active. Allow DevFriend's VPN request to replace it, or turn that VPN off first."
                            else "VPN permission is needed. Allow the VPN request first.",
                            null,
                        )
                    }
                    DfVpnService.start(c, cfg) { code, msg -> reply(result, code, msg) }
                }
                "update" -> {
                    val cfg = parse(call, result) ?: return
                    DfVpnService.update(cfg) { code, msg -> reply(result, code, msg) }
                }
                "stop" -> DfVpnService.stop(c) { code, msg -> reply(result, code, msg) }
                "currentState" -> result.success(NetworkSession.snapshot())
                "connectionInfo" -> background(result) { connectionInfo(c) }
                "openNetworkSettings" -> result.success(openNetworkSettings(c))
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            Log.w(TAG, "${call.method} failed", e)
            result.error("NATIVE_ERROR", e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun parse(call: MethodCall, result: MethodChannel.Result): SimConfig? {
        val m = call.arguments as? Map<*, *>
        if (m == null) {
            result.error("INVALID_CONFIG", "Config map expected.", null); return null
        }
        return try {
            SimConfig.fromMap(m)
        } catch (e: ConfigException) {
            result.error("INVALID_CONFIG", e.message, null); null
        } catch (e: Exception) {
            result.error("INVALID_CONFIG", "Invalid config: ${e.message}", null); null
        }
    }

    private fun reply(result: MethodChannel.Result, code: String?, msg: String?) {
        if (code == null) result.success(null) else result.error(code, msg ?: code, null)
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        val ex = executor ?: return result.error("UNAVAILABLE", "Network engine is not attached.", null)
        ex.execute {
            try {
                val v = work()
                main.post { result.success(v) }
            } catch (e: Exception) {
                Log.w(TAG, "background call failed", e)
                main.post { result.error("NATIVE_ERROR", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    private fun prepare(c: Context, result: MethodChannel.Result) {
        val intent = VpnService.prepare(c) ?: return result.success(true)
        val act = activity ?: return result.success(false) // consent needs a foreground activity
        if (pendingPrepare != null) return result.success(false)
        pendingPrepare = result
        try {
            act.startActivityForResult(intent, REQ_VPN_CONSENT)
        } catch (e: ActivityNotFoundException) {
            pendingPrepare = null
            result.error("VPN_UNSUPPORTED", "This device has no VPN consent screen (VPN not supported).", null)
        }
    }

    // ───────────────────────────── support ─────────────────────────────

    private fun cap(status: String, reason: String? = null, action: String? = null): Map<String, Any?> =
        mapOf("status" to status, "reason" to reason, "action" to action)

    private fun support(c: Context): Map<String, Any?> {
        val loadError = HevTunnel.loadError
        val active = DfVpnService.isActive
        val consent = VpnService.prepare(c) == null
        val otherVpn = !active && otherVpnActive(c)
        val vpn = when {
            loadError != null -> cap("notSupported", "The native network engine could not be loaded on this device ($loadError).")
            active -> cap("running", "A DevFriend network session is active.")
            otherVpn -> cap(
                "setupRequired",
                "Another VPN app is active. Android allows one VPN at a time: allowing DevFriend's VPN request disconnects it.",
                "Allow VPN",
            )
            consent -> cap("available", "VPN permission granted. DevFriend itself is never routed through the simulation.")
            else -> cap("setupRequired", "Android asks once for permission to create DevFriend's local VPN.", "Allow VPN")
        }
        if (loadError != null) {
            val na = cap("notSupported", "Requires the native network engine, which failed to load.")
            return mapOf("vpn" to vpn, "offline" to na, "shaping" to na, "latencyLossJitter" to na, "domainBlocking" to na, "dnsFailure" to na, "intermittent" to na)
        }
        val strictPrivateDns = privateDnsHostname(c)
        val dnsNote = if (strictPrivateDns != null) {
            " Private DNS is set to \"$strictPrivateDns\": apps send encrypted DNS (DNS-over-TLS) that the engine cannot read, so DNS rules will not apply until Private DNS is set to Automatic or Off."
        } else ""
        return mapOf(
            "vpn" to vpn,
            "offline" to cap(
                "available",
                "Drops all IPv4/IPv6 traffic (TCP, UDP, DNS, ICMP) of the selected apps while Wi-Fi/cellular stays connected. Apps may still show cached data.",
            ),
            "shaping" to cap(
                "available",
                "Per-direction token-bucket caps measured at the IP layer (headers included, so app payload throughput is ~3-5% lower). Cannot exceed the real network's capacity.",
            ),
            "latencyLossJitter" to cap(
                "available",
                "Delay, jitter and loss apply to every packet in each direction: round-trip time grows by about twice the configured latency, and loss is applied independently each way. TCP retransmits lost packets, so request failure rates differ from packet loss.",
            ),
            "domainBlocking" to cap(
                "limited",
                "Blocks hostnames seen in plain DNS lookups through the VPN (answered NXDOMAIN) and drops traffic to addresses learned for them, plus explicit IP/CIDR rules. Not covered: apps using DNS-over-HTTPS/TLS or their own cached addresses from before the session, and shared CDN addresses may also block other sites. URLs/paths cannot be blocked without TLS interception.$dnsNote",
            ),
            "dnsFailure" to cap(
                "limited",
                "Applies to plain DNS (UDP port 53) sent by the selected apps. Encrypted DNS (Private DNS strict mode, DNS-over-HTTPS in browsers) and answers already cached by the app or OS are not affected.$dnsNote",
            ),
            "intermittent" to cap(
                "available",
                "Alternates connected (shaped) and blocked phases on one VPN session; timing follows the monotonic clock with about 1 s status granularity.",
            ),
        )
    }

    private fun privateDnsHostname(c: Context): String? {
        val cm = c.getSystemService(ConnectivityManager::class.java) ?: return null
        val lp = cm.getLinkProperties(cm.activeNetwork ?: return null) ?: return null
        return if (lp.isPrivateDnsActive) lp.privateDnsServerName else null
    }

    private fun watchVpns(c: Context) {
        val cm = c.getSystemService(ConnectivityManager::class.java) ?: return
        val req = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_VPN)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_TRUSTED)
            .build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                vpnNetworks.add(network)
            }

            override fun onLost(network: Network) {
                vpnNetworks.remove(network)
            }
        }
        try {
            cm.registerNetworkCallback(req, cb)
            vpnCallback = cb
        } catch (e: Exception) {
            Log.w(TAG, "VPN watch unavailable: ${e.message}")
        }
    }

    /**
     * Another app's VPN is visible to DevFriend. DevFriend's own VPN never covers DevFriend, so a VPN network seen
     * here while no DevFriend session runs belongs to another app. A VPN that excludes DevFriend may be invisible;
     * the system consent dialog is the final authority.
     */
    private fun otherVpnActive(c: Context): Boolean {
        if (DfVpnService.isActive) return false
        if (vpnNetworks.isNotEmpty()) return true
        val cm = c.getSystemService(ConnectivityManager::class.java) ?: return false
        val caps = cm.getNetworkCapabilities(cm.activeNetwork ?: return false) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
    }

    // ───────────────────────────── apps ─────────────────────────────

    private fun visibleApps(c: Context): List<Map<String, Any?>> {
        val pm = c.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val infos = if (Build.VERSION.SDK_INT >= 33) {
            pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION") pm.queryIntentActivities(intent, 0)
        }
        val seen = HashSet<String>()
        val out = ArrayList<Map<String, Any?>>()
        for (ri in infos) {
            val pkg = ri.activityInfo?.packageName ?: continue
            if (pkg == c.packageName || !seen.add(pkg)) continue
            val ai = ri.activityInfo.applicationInfo
            val label = try { ai.loadLabel(pm).toString() } catch (_: Exception) { pkg }
            val version = try {
                if (Build.VERSION.SDK_INT >= 33) pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0L)).versionName
                else @Suppress("DEPRECATION") pm.getPackageInfo(pkg, 0).versionName
            } catch (_: Exception) {
                null
            }
            out += mapOf(
                "packageName" to pkg,
                "label" to label,
                "versionName" to version,
                "isSystem" to ((ai.flags and ApplicationInfo.FLAG_SYSTEM) != 0),
                "icon" to iconPng(pm, ai),
            )
        }
        out.sortBy { (it["label"] as String).lowercase() }
        return out
    }

    private fun iconPng(pm: PackageManager, ai: ApplicationInfo): ByteArray? = try {
        val d = ai.loadIcon(pm)
        val size = 96
        val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val cv = Canvas(bmp)
        d.setBounds(0, 0, size, size)
        d.draw(cv)
        ByteArrayOutputStream().use { os ->
            bmp.compress(Bitmap.CompressFormat.PNG, 100, os)
            bmp.recycle()
            os.toByteArray()
        }
    } catch (_: Exception) {
        null
    }

    // ───────────────────────────── connection ─────────────────────────────

    private fun connectionInfo(c: Context): Map<String, Any?> {
        val m = LinkedHashMap<String, Any?>()
        val cm = c.getSystemService(ConnectivityManager::class.java) ?: return mapOf("transport" to "none")
        val net = cm.activeNetwork
        val caps = net?.let { cm.getNetworkCapabilities(it) }
        val lp = net?.let { cm.getLinkProperties(it) }
        m["vpnActive"] = DfVpnService.isActive
        m["otherVpn"] = otherVpnActive(c)
        if (net == null || caps == null) {
            m["transport"] = "none"
            m["validated"] = false
            return m
        }
        m["transport"] = when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_BLUETOOTH) -> "bluetooth"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_USB) -> "usb"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            else -> "other"
        }
        m["validated"] = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        m["internet"] = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        m["captivePortal"] = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL)
        m["metered"] = !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
        m["roaming"] = !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_ROAMING)
        m["linkDownKbps"] = caps.linkDownstreamBandwidthKbps
        m["linkUpKbps"] = caps.linkUpstreamBandwidthKbps
        caps.signalStrength.takeIf { it != Int.MIN_VALUE }?.let { m["signalDbm"] = it }
        if (lp != null) {
            m["interfaceName"] = lp.interfaceName
            m["addresses"] = lp.linkAddresses.map { it.toString() }
            m["dnsServers"] = lp.dnsServers.mapNotNull { it.hostAddress }
            m["privateDnsActive"] = lp.isPrivateDnsActive
            lp.privateDnsServerName?.let { m["privateDnsServer"] = it }
            lp.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress?.let { m["gateway"] = it }
            lp.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet6Address }?.gateway?.hostAddress?.let { m["gatewayV6"] = it }
            m["mtu"] = lp.mtu.takeIf { it > 0 }
        }
        return m
    }

    private fun openNetworkSettings(c: Context): Boolean {
        val candidates = listOf(
            Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY),
            Intent(Settings.ACTION_WIRELESS_SETTINGS),
            Intent(Settings.ACTION_SETTINGS),
        )
        val act = activity
        for (i in candidates) {
            if (i.resolveActivity(c.packageManager) == null) continue
            try {
                if (act != null) act.startActivity(i) else c.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return true
            } catch (_: Exception) {
            }
        }
        return false
    }

    companion object {
        private const val TAG = "DfNetworkBridge"
        private const val CHANNEL = "devfriend/network"
        private const val EVENTS = "devfriend/network/events"
        private const val REQ_VPN_CONSENT = 0x4E54
    }
}
