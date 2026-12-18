package com.devcatstudios.devfriend.device

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.app.usage.StorageStatsManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.os.Debug
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.PowerManager
import android.os.StatFs
import android.os.SystemClock
import android.os.storage.StorageManager
import android.provider.Settings
import android.util.DisplayMetrics
import android.view.Display
import java.net.Inet4Address
import java.net.Inet6Address
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Reads one snapshot of the requested sections with public SDK APIs. Every field is a map
 * `{key, label, value, unit, source, sensitive, note}` (see DeviceField.fromMap in Dart). Values the
 * OS does not expose are returned as `unavailable`/`restricted` with the reason, never guessed.
 * Each section is read independently: an exception in one section turns into a single
 * `unavailable` field for that section instead of failing the whole snapshot.
 */
internal class DeviceInfoReader(private val ctx: Context, private val activity: Activity?) {

    fun snapshot(ids: List<String>): Map<String, Any> {
        val out = LinkedHashMap<String, Any>()
        for (id in ids) {
            out[id] = try {
                when (id) {
                    "system" -> system()
                    "memory" -> memory()
                    "storage" -> storage()
                    "battery" -> battery()
                    "cpu" -> cpu()
                    "network" -> network()
                    "display" -> display()
                    "identifiers" -> identifiers()
                    "developer" -> developer()
                    "updates" -> updates()
                    else -> emptyList<Map<String, Any?>>()
                }
            } catch (t: Throwable) {
                listOf(unavailable("$id.error", "Section could not be read", "${t.javaClass.simpleName}: ${t.message ?: "no details"}"))
            }
        }
        return out
    }

    // ───────────────────────────── helpers ─────────────────────────────

    private fun f(key: String, label: String, value: Any?, unit: String? = null, source: String = "system", sensitive: Boolean = false, note: String? = null): Map<String, Any?> =
        if (value == null) unavailable(key, label, note ?: "Not reported by this device", unit, sensitive)
        else mapOf("key" to key, "label" to label, "value" to value, "unit" to unit, "source" to source, "sensitive" to sensitive, "note" to note)

    private fun unavailable(key: String, label: String, note: String, unit: String? = null, sensitive: Boolean = false): Map<String, Any?> =
        mapOf("key" to key, "label" to label, "value" to null, "unit" to unit, "source" to "unavailable", "sensitive" to sensitive, "note" to note)

    private fun restricted(key: String, label: String, note: String, sensitive: Boolean = true): Map<String, Any?> =
        mapOf("key" to key, "label" to label, "value" to null, "unit" to null, "source" to "restricted", "sensitive" to sensitive, "note" to note)

    private fun clean(s: String?): String? = s?.trim()?.takeIf { it.isNotEmpty() && !it.equals("unknown", ignoreCase = true) }

    // ───────────────────────────── system ─────────────────────────────

    private fun system(): List<Map<String, Any?>> {
        val l = mutableListOf<Map<String, Any?>>()
        l += f("system.manufacturer", "Manufacturer", clean(Build.MANUFACTURER))
        l += f("system.brand", "Brand", clean(Build.BRAND))
        l += f("system.model", "Model", clean(Build.MODEL))
        l += f("system.device", "Device code name", clean(Build.DEVICE))
        l += f("system.product", "Product", clean(Build.PRODUCT))
        l += f("system.osName", "Operating system", "Android")
        l += f("system.osVersion", "Android version", Build.VERSION.RELEASE)
        l += f("system.sdkInt", "API level", Build.VERSION.SDK_INT)
        l += f("system.buildId", "Build ID", clean(Build.ID))
        l += f("system.buildDisplay", "Build number", clean(Build.DISPLAY))
        l += f("system.buildType", "Build type", clean(Build.TYPE))
        l += f("system.buildTime", "Build date", Build.TIME.takeIf { it > 0 }, unit = "epochMs")
        l += f("system.securityPatch", "Security patch", clean(Build.VERSION.SECURITY_PATCH))
        l += f("system.fingerprint", "Build fingerprint", clean(Build.FINGERPRINT))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val pc = Build.VERSION.MEDIA_PERFORMANCE_CLASS
            l += if (pc > 0) f("system.performanceClass", "Media performance class", pc)
            else unavailable("system.performanceClass", "Media performance class", "The device does not declare a performance class")
        }
        l += f("system.appVersion", "DevFriend version", appVersion(), source = "application")
        l += f("system.locale", "Locale", ctx.resources.configuration.locales.get(0)?.toLanguageTag())
        l += f("system.timeZone", "Time zone", TimeZone.getDefault().id)
        l += f("system.uptime", "Time since boot", SystemClock.elapsedRealtime(), unit = "ms")
        return l
    }

    private fun appVersion(): String? = try {
        val pm = ctx.packageManager
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) pm.getPackageInfo(ctx.packageName, PackageManager.PackageInfoFlags.of(0))
        else @Suppress("DEPRECATION") pm.getPackageInfo(ctx.packageName, 0)
        "${info.versionName} (${info.longVersionCode})"
    } catch (_: Exception) {
        null
    }

    // ───────────────────────────── memory ─────────────────────────────

    private fun memory(): List<Map<String, Any?>> {
        val am = ctx.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val mi = ActivityManager.MemoryInfo()
        am.getMemoryInfo(mi)
        val rt = Runtime.getRuntime()
        return listOf(
            f("memory.total", "Total RAM", mi.totalMem, "bytes", note = "Memory available to the OS kernel (slightly less than the installed RAM)"),
            f("memory.available", "Available RAM", mi.availMem, "bytes", note = "What the OS estimates apps can use without swapping; not the same as free RAM"),
            f("memory.lowMemory", "Low-memory state", mi.lowMemory, note = "Reported by the OS when available RAM falls below its threshold"),
            f("memory.threshold", "Low-memory threshold", mi.threshold, "bytes"),
            f("memory.lowRamDevice", "Low-RAM device class", am.isLowRamDevice),
            f("memory.appPss", "DevFriend memory (PSS)", Debug.getPss() * 1024L, "bytes", source = "application", note = "This app only: proportional set size"),
            f("memory.appHeapUsed", "DevFriend Java heap in use", rt.totalMemory() - rt.freeMemory(), "bytes", source = "application"),
            f("memory.appHeapMax", "DevFriend Java heap limit", rt.maxMemory(), "bytes", source = "application"),
        )
    }

    // ───────────────────────────── storage ─────────────────────────────

    private fun storage(): List<Map<String, Any?>> {
        val l = mutableListOf<Map<String, Any?>>()
        val dataDir = Environment.getDataDirectory()
        val st = StatFs(dataDir.path)
        l += f("storage.total", "Internal storage (commonly called ROM): size", st.totalBytes, "bytes", note = "Size of the app data filesystem")
        l += f("storage.available", "Internal storage: available", st.availableBytes, "bytes", note = "Space this app can use on the same filesystem")
        l += f("storage.scope", "Measured filesystem", "App data partition (${dataDir.path}), shared by apps and user files")
        val ssm = ctx.getSystemService(Context.STORAGE_STATS_SERVICE) as? StorageStatsManager
        if (ssm == null) {
            l += unavailable("storage.deviceTotal", "Advertised device storage", "Storage statistics are not available on this device", "bytes")
            return l
        }
        // Each read is independent so one failure never hides (or duplicates) the others.
        l += try {
            f("storage.deviceTotal", "Advertised device storage", ssm.getTotalBytes(StorageManager.UUID_DEFAULT), "bytes",
                note = "Total storage as Android Settings presents it (rounded to the retail size)")
        } catch (e: Exception) {
            unavailable("storage.deviceTotal", "Advertised device storage", "Storage statistics are not available: ${e.message ?: e.javaClass.simpleName}", "bytes")
        }
        l += try {
            f("storage.deviceFree", "Free incl. clearable cache", ssm.getFreeBytes(StorageManager.UUID_DEFAULT), "bytes",
                note = "Free space on the internal volume including cached data the OS can clear")
        } catch (e: Exception) {
            unavailable("storage.deviceFree", "Free incl. clearable cache", "Not available: ${e.message ?: e.javaClass.simpleName}", "bytes")
        }
        l += try {
            val s = ssm.queryStatsForUid(StorageManager.UUID_DEFAULT, android.os.Process.myUid())
            f("storage.appUsage", "DevFriend storage use", s.appBytes + s.dataBytes + s.cacheBytes, "bytes", source = "application",
                note = "App code, data and cache of DevFriend only")
        } catch (e: Exception) {
            unavailable("storage.appUsage", "DevFriend storage use", "Not available: ${e.message ?: e.javaClass.simpleName}", "bytes")
        }
        return l
    }

    // ───────────────────────────── battery ─────────────────────────────

    private fun battery(): List<Map<String, Any?>> {
        val filter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        val sticky: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) ctx.registerReceiver(null, filter, Context.RECEIVER_NOT_EXPORTED)
        else ctx.registerReceiver(null, filter)
        val bm = ctx.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        val l = mutableListOf<Map<String, Any?>>()
        if (sticky == null) {
            l += unavailable("battery.level", "Charge", "The OS did not report battery status", "%")
        } else {
            val present = sticky.getBooleanExtra(BatteryManager.EXTRA_PRESENT, true)
            val level = sticky.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = sticky.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
            l += if (level >= 0 && scale > 0) f("battery.level", "Charge", Math.round(level * 100f / scale), "%", note = "Charge level, not battery health")
            else unavailable("battery.level", "Charge", "Not reported", "%")
            val status = sticky.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
            l += f("battery.status", "Status", when (status) {
                BatteryManager.BATTERY_STATUS_CHARGING -> "Charging"
                BatteryManager.BATTERY_STATUS_DISCHARGING -> "Discharging"
                BatteryManager.BATTERY_STATUS_FULL -> "Full"
                BatteryManager.BATTERY_STATUS_NOT_CHARGING -> "Not charging"
                else -> null
            })
            l += f("battery.charging", "Charging", bm.isCharging)
            val plugged = sticky.getIntExtra(BatteryManager.EXTRA_PLUGGED, -1)
            l += f("battery.plugged", "Power source", pluggedLabel(plugged))
            val health = sticky.getIntExtra(BatteryManager.EXTRA_HEALTH, -1)
            l += f("battery.health", "Health (OS category)", when (health) {
                BatteryManager.BATTERY_HEALTH_GOOD -> "Good"
                BatteryManager.BATTERY_HEALTH_OVERHEAT -> "Overheat"
                BatteryManager.BATTERY_HEALTH_DEAD -> "Dead"
                BatteryManager.BATTERY_HEALTH_OVER_VOLTAGE -> "Over voltage"
                BatteryManager.BATTERY_HEALTH_UNSPECIFIED_FAILURE -> "Unspecified failure"
                BatteryManager.BATTERY_HEALTH_COLD -> "Cold"
                else -> null
            }, note = "Category reported by the battery driver; Android exposes no health percentage")
            val temp = sticky.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
            l += if (temp != Int.MIN_VALUE && present) f("battery.temperature", "Temperature", temp / 10.0, "°C", note = "Battery sensor (reported in tenths of °C)")
            else unavailable("battery.temperature", "Temperature", "Not reported", "°C")
            val mv = sticky.getIntExtra(BatteryManager.EXTRA_VOLTAGE, -1)
            l += if (mv > 0) f("battery.voltage", "Voltage", mv, "mV") else unavailable("battery.voltage", "Voltage", "Not reported", "mV")
            l += f("battery.technology", "Technology", clean(sticky.getStringExtra(BatteryManager.EXTRA_TECHNOLOGY)))
            l += if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val cycles = sticky.getIntExtra(BatteryManager.EXTRA_CYCLE_COUNT, -1)
                if (cycles >= 0) f("battery.cycleCount", "Charge cycles", cycles) else unavailable("battery.cycleCount", "Charge cycles", "Not reported by this device")
            } else unavailable("battery.cycleCount", "Charge cycles", "Requires Android 14 or later")
        }
        val counter = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER)
        l += if (counter > 0 && counter != Int.MIN_VALUE) f("battery.chargeCounter", "Remaining charge (fuel gauge)", counter / 1000, "mAh", note = "Remaining charge, not the design capacity; accuracy depends on the device")
        else unavailable("battery.chargeCounter", "Remaining charge (fuel gauge)", "Not reported by this device", "mAh")
        val remaining = bm.computeChargeTimeRemaining()
        l += if (remaining >= 0) f("battery.chargeTimeRemaining", "Time to full (OS estimate)", remaining, "ms")
        else unavailable("battery.chargeTimeRemaining", "Time to full (OS estimate)", "Only estimated while charging, and not on every device", "ms")
        l += f("battery.powerSave", "Battery saver", pm.isPowerSaveMode)
        return l
    }

    private fun pluggedLabel(p: Int): String? = when {
        p < 0 -> null
        p == 0 -> "Unplugged"
        p and BatteryManager.BATTERY_PLUGGED_AC != 0 -> "AC charger"
        p and BatteryManager.BATTERY_PLUGGED_USB != 0 -> "USB"
        p and BatteryManager.BATTERY_PLUGGED_WIRELESS != 0 -> "Wireless"
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && p and BatteryManager.BATTERY_PLUGGED_DOCK != 0 -> "Dock"
        else -> "Other"
    }

    // ───────────────────────────── cpu / thermal ─────────────────────────────

    private fun cpu(): List<Map<String, Any?>> {
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        val l = mutableListOf<Map<String, Any?>>()
        l += f("cpu.abis", "Supported ABIs", Build.SUPPORTED_ABIS.joinToString(", ").ifEmpty { null })
        l += f("cpu.cores", "CPU cores available", Runtime.getRuntime().availableProcessors())
        l += f("cpu.hardware", "Hardware", clean(Build.HARDWARE))
        l += f("cpu.board", "Board", clean(Build.BOARD))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            l += f("cpu.socManufacturer", "SoC manufacturer", clean(Build.SOC_MANUFACTURER))
            l += f("cpu.socModel", "SoC model", clean(Build.SOC_MODEL))
        } else {
            l += unavailable("cpu.socModel", "SoC model", "Requires Android 12 or later")
        }
        l += f("cpu.thermalStatus", "Thermal status", when (pm.currentThermalStatus) {
            PowerManager.THERMAL_STATUS_NONE -> "None"
            PowerManager.THERMAL_STATUS_LIGHT -> "Light"
            PowerManager.THERMAL_STATUS_MODERATE -> "Moderate"
            PowerManager.THERMAL_STATUS_SEVERE -> "Severe"
            PowerManager.THERMAL_STATUS_CRITICAL -> "Critical"
            PowerManager.THERMAL_STATUS_EMERGENCY -> "Emergency"
            PowerManager.THERMAL_STATUS_SHUTDOWN -> "Shutdown"
            else -> null
        }, note = "OS thermal throttling state")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val h = pm.getThermalHeadroom(10)
            l += if (!h.isNaN()) f("cpu.thermalHeadroom", "Thermal headroom (10 s forecast)", Math.round(h * 100.0) / 100.0, note = "1.0 means severe throttling is expected")
            else unavailable("cpu.thermalHeadroom", "Thermal headroom (10 s forecast)", "Not supported by this device or requested too often")
        }
        l += f("cpu.appCpuTime", "DevFriend CPU time", android.os.Process.getElapsedCpuTime(), "ms", source = "application", note = "CPU time used by this app process since it started")
        l += unavailable("cpu.systemUsage", "System CPU usage", "Android does not let ordinary apps read system-wide CPU usage")
        return l
    }

    // ───────────────────────────── network ─────────────────────────────

    private fun network(): List<Map<String, Any?>> {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val l = mutableListOf<Map<String, Any?>>()
        val net: Network? = cm.activeNetwork
        val caps = net?.let { cm.getNetworkCapabilities(it) }
        val lp: LinkProperties? = net?.let { cm.getLinkProperties(it) }
        if (net == null || caps == null) {
            l += f("network.transport", "Transport", "None", note = "No active network")
            l += unavailable("network.ipv4", "Local IPv4", "No active network", sensitive = true)
            return l
        }
        val transports = mutableListOf<String>()
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) transports += "VPN"
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) transports += "Wi-Fi"
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) transports += "Cellular"
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) transports += "Ethernet"
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_BLUETOOTH)) transports += "Bluetooth"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && caps.hasTransport(NetworkCapabilities.TRANSPORT_USB)) transports += "USB"
        l += f("network.transport", "Transport", transports.joinToString(" + ").ifEmpty { "Other" })
        l += f("network.validated", "Internet validated by OS", caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))
        l += f("network.metered", "Metered", !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED))
        l += f("network.vpn", "VPN active", caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN))
        l += f("network.interface", "Interface", lp?.interfaceName)
        val addrs = lp?.linkAddresses?.map { it.address } ?: emptyList()
        val v4 = addrs.filterIsInstance<Inet4Address>().mapNotNull { it.hostAddress }
        val v6 = addrs.filterIsInstance<Inet6Address>().mapNotNull { it.hostAddress?.substringBefore('%') }
        l += f("network.ipv4", "Local IPv4", v4.joinToString(", ").ifEmpty { null }, sensitive = true, note = if (v4.isEmpty()) "No IPv4 address on this network" else null)
        l += f("network.ipv6", "Local IPv6", v6.joinToString(", ").ifEmpty { null }, sensitive = true, note = if (v6.isEmpty()) "No IPv6 address on this network" else null)
        val dns = lp?.dnsServers?.mapNotNull { it.hostAddress } ?: emptyList()
        l += f("network.dns", "DNS servers", dns.joinToString(", ").ifEmpty { null })
        if (lp != null) {
            l += f("network.privateDns", "Private DNS", if (lp.isPrivateDnsActive) (lp.privateDnsServerName ?: "Automatic") else "Off")
        }
        val gw = lp?.routes?.filter { it.isDefaultRoute }?.mapNotNull { it.gateway }?.filter { !it.isAnyLocalAddress }?.mapNotNull { it.hostAddress }?.distinct() ?: emptyList()
        l += f("network.gateway", "Default gateway", gw.joinToString(", ").ifEmpty { null })
        val down = caps.linkDownstreamBandwidthKbps
        val up = caps.linkUpstreamBandwidthKbps
        l += if (down > 0) f("network.linkDownKbps", "Link downstream (OS estimate)", down, "kbps", note = "Estimate from the OS, not a measured speed") else unavailable("network.linkDownKbps", "Link downstream (OS estimate)", "Not reported", "kbps")
        l += if (up > 0) f("network.linkUpKbps", "Link upstream (OS estimate)", up, "kbps", note = "Estimate from the OS, not a measured speed") else unavailable("network.linkUpKbps", "Link upstream (OS estimate)", "Not reported", "kbps")
        val sig = caps.signalStrength
        l += if (sig != NetworkCapabilities.SIGNAL_STRENGTH_UNSPECIFIED) f("network.signal", "Signal strength", sig, "dBm") else unavailable("network.signal", "Signal strength", "Not reported for this network", "dBm")
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) l += wifi(cm, caps)
        return l
    }

    private fun wifi(cm: ConnectivityManager, caps: NetworkCapabilities): List<Map<String, Any?>> {
        val l = mutableListOf<Map<String, Any?>>()
        val fine = ctx.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val locationOn = lm.isLocationEnabled
        val info: WifiInfo? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (fine && locationOn) wifiInfoWithLocation(cm) ?: (caps.transportInfo as? WifiInfo) else caps.transportInfo as? WifiInfo
        } else {
            val wm = ctx.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION") // Android 10/11 have no replacement for reading the current Wi-Fi info.
            wm.connectionInfo
        }
        val rawSsid = info?.ssid?.trim('"')
        l += when {
            !fine -> restricted("network.ssid", "Wi-Fi network name (SSID)", "Android shows the Wi-Fi name only to apps with location permission. Allow location for DevFriend to see it.")
            !locationOn -> restricted("network.ssid", "Wi-Fi network name (SSID)", "Turn on device Location: Android hides the Wi-Fi name while Location is off.")
            rawSsid.isNullOrEmpty() || rawSsid == WifiManager.UNKNOWN_SSID.trim('"') || rawSsid == "<unknown ssid>" ->
                restricted("network.ssid", "Wi-Fi network name (SSID)", "Android did not return the network name to this app.")
            else -> f("network.ssid", "Wi-Fi network name (SSID)", rawSsid, sensitive = true)
        }
        if (info != null) {
            if (info.linkSpeed > 0) l += f("network.wifiLinkSpeed", "Wi-Fi link speed", info.linkSpeed, "Mbps", note = "Negotiated PHY rate, not throughput")
            if (info.frequency > 0) l += f("network.wifiFrequency", "Wi-Fi frequency", info.frequency, "MHz")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val std = when (info.wifiStandard) {
                    4 -> "Wi-Fi 4 (802.11n)"
                    5 -> "Wi-Fi 5 (802.11ac)"
                    6 -> "Wi-Fi 6 (802.11ax)"
                    7 -> "802.11ad"
                    8 -> "Wi-Fi 7 (802.11be)"
                    1 -> "Legacy (802.11a/b/g)"
                    else -> null
                }
                if (std != null) l += f("network.wifiStandard", "Wi-Fi standard", std)
            }
        }
        return l
    }

    /** Android 12+: Wi-Fi details including the SSID are only delivered to callbacks registered with FLAG_INCLUDE_LOCATION_INFO. */
    private fun wifiInfoWithLocation(cm: ConnectivityManager): WifiInfo? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        val latch = CountDownLatch(1)
        var found: WifiInfo? = null
        val thread = HandlerThread("DfWifiInfo").also { it.start() }
        val cb = object : ConnectivityManager.NetworkCallback(FLAG_INCLUDE_LOCATION_INFO) {
            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                (networkCapabilities.transportInfo as? WifiInfo)?.let { found = it }
                latch.countDown()
            }
        }
        return try {
            cm.registerNetworkCallback(NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), cb, Handler(thread.looper))
            latch.await(1500, TimeUnit.MILLISECONDS)
            found
        } catch (_: Exception) {
            null
        } finally {
            try { cm.unregisterNetworkCallback(cb) } catch (_: Exception) {}
            thread.quitSafely()
        }
    }

    // ───────────────────────────── display ─────────────────────────────

    private fun display(): List<Map<String, Any?>> {
        val uiCtx: Context = activity ?: ctx
        val dm = ctx.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        val display: Display? = dm.getDisplay(Display.DEFAULT_DISPLAY)
        val metrics = uiCtx.resources.displayMetrics
        val config = uiCtx.resources.configuration
        val l = mutableListOf<Map<String, Any?>>()
        var w = 0
        var h = 0
        val a = activity
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && a != null) {
            val b = a.windowManager.maximumWindowMetrics.bounds
            w = b.width(); h = b.height()
        } else if (display != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val mode = display.mode
                val portrait = config.orientation != Configuration.ORIENTATION_LANDSCAPE
                w = if (portrait) minOf(mode.physicalWidth, mode.physicalHeight) else maxOf(mode.physicalWidth, mode.physicalHeight)
                h = if (portrait) maxOf(mode.physicalWidth, mode.physicalHeight) else minOf(mode.physicalWidth, mode.physicalHeight)
            } else {
                val real = DisplayMetrics()
                @Suppress("DEPRECATION") // Android 10 has no WindowMetrics API.
                display.getRealMetrics(real)
                w = real.widthPixels; h = real.heightPixels
            }
        }
        l += if (w > 0) f("display.widthPx", "Screen width", w, "px", note = "Full screen in the current orientation, including system bars") else unavailable("display.widthPx", "Screen width", "Not reported", "px")
        l += if (h > 0) f("display.heightPx", "Screen height", h, "px") else unavailable("display.heightPx", "Screen height", "Not reported", "px")
        l += f("display.density", "Scale factor", metrics.density.toDouble(), "×")
        l += f("display.densityDpi", "Density", metrics.densityDpi, "dpi")
        if (w > 0 && metrics.density > 0) {
            l += f("display.logicalSize", "Logical size", "${Math.round(w / metrics.density)} × ${Math.round(h / metrics.density)}", "dp")
        }
        l += f("display.smallestWidthDp", "Smallest width", config.smallestScreenWidthDp, "dp")
        if (display != null) {
            val mode = display.mode
            l += f("display.panelResolution", "Display mode resolution", "${mode.physicalWidth} × ${mode.physicalHeight}", "px")
            l += f("display.refreshRate", "Refresh rate", Math.round(display.refreshRate * 10.0) / 10.0, "Hz")
            val rates = display.supportedModes.map { Math.round(it.refreshRate * 10.0) / 10.0 }.distinct().sorted()
            if (rates.isNotEmpty()) l += f("display.supportedRefreshRates", "Supported refresh rates", rates.joinToString(", ") { fmt(it) }, "Hz")
            l += f("display.hdr", "HDR capable", display.isHdr)
            l += f("display.wideColorGamut", "Wide color gamut", display.isWideColorGamut)
            l += f("display.rotation", "Rotation", display.rotation * 90, "°")
        }
        l += f("display.orientation", "Orientation", if (config.orientation == Configuration.ORIENTATION_LANDSCAPE) "Landscape" else "Portrait")
        l += f("display.fontScale", "Font scale", config.fontScale.toDouble(), "×")
        l += f("display.darkMode", "Dark theme", (config.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES)
        return l
    }

    private fun fmt(d: Double): String = if (d == Math.floor(d)) d.toLong().toString() else d.toString()

    // ───────────────────────────── identifiers ─────────────────────────────

    private fun identifiers(): List<Map<String, Any?>> = listOf(
        restricted("identifiers.imei", "IMEI", "Android 10 and later do not give ordinary apps access to the IMEI (privileged permission only)."),
        restricted("identifiers.serial", "Serial number", "Android 10 and later restrict the hardware serial number to privileged apps."),
        restricted("identifiers.mac", "Hardware MAC address", "Android returns a randomized or placeholder MAC address to apps; the factory MAC is not available."),
    )

    // ───────────────────────────── developer ─────────────────────────────

    private fun developer(): List<Map<String, Any?>> {
        val cr = ctx.contentResolver
        val l = mutableListOf<Map<String, Any?>>()
        fun globalInt(key: String, settingName: String, label: String) {
            l += try {
                f(key, label, Settings.Global.getInt(cr, settingName, 0) != 0)
            } catch (e: Exception) {
                restricted(key, label, "Android did not allow reading this setting", sensitive = false)
            }
        }
        fun globalFloat(key: String, settingName: String, label: String) {
            l += try {
                f(key, label, Settings.Global.getFloat(cr, settingName, 1f).toDouble(), "×")
            } catch (e: Exception) {
                restricted(key, label, "Android did not allow reading this setting", sensitive = false)
            }
        }
        globalInt("developer.enabled", Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, "Developer options")
        globalInt("developer.adb", Settings.Global.ADB_ENABLED, "USB debugging")
        l += restricted("developer.wirelessAdb", "Wireless debugging", "Android does not expose the wireless debugging status to apps.", sensitive = false)
        globalInt("developer.stayAwake", Settings.Global.STAY_ON_WHILE_PLUGGED_IN, "Stay awake while charging")
        globalInt("developer.dontKeepActivities", Settings.Global.ALWAYS_FINISH_ACTIVITIES, "Don't keep activities")
        globalFloat("developer.windowAnimationScale", Settings.Global.WINDOW_ANIMATION_SCALE, "Window animation scale")
        globalFloat("developer.transitionAnimationScale", Settings.Global.TRANSITION_ANIMATION_SCALE, "Transition animation scale")
        globalFloat("developer.animatorDurationScale", Settings.Global.ANIMATOR_DURATION_SCALE, "Animator duration scale")
        return l
    }

    // ───────────────────────────── updates ─────────────────────────────

    private fun updates(): List<Map<String, Any?>> = listOf(
        f("updates.osVersion", "Android version", Build.VERSION.RELEASE),
        f("updates.sdkInt", "API level", Build.VERSION.SDK_INT),
        f("updates.securityPatch", "Security patch", clean(Build.VERSION.SECURITY_PATCH)),
        f("updates.buildTime", "Build date", Build.TIME.takeIf { it > 0 }, unit = "epochMs"),
        unavailable("updates.note", "Update availability", "Android does not tell apps whether a system update is available. Open System update settings to check."),
    )
}
