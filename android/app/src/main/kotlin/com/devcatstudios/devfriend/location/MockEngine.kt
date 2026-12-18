package com.devcatstudios.devfriend.location

import android.Manifest
import android.annotation.SuppressLint
import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Criteria
import android.location.Location
import android.location.LocationManager
import android.location.provider.ProviderProperties
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.location.LocationServices
import io.flutter.plugin.common.EventChannel
import java.util.UUID

/** Typed failure surfaced to Dart as a PlatformException code (see mockErrorText in Dart). */
class MockError(val code: String, message: String) : Exception(message)

/**
 * Process-wide mock-location engine. All state lives on one HandlerThread ("df-mock"); the
 * [MockLocationService] foreground service keeps the process alive and shows the notification, so
 * playback continues with the app backgrounded or the screen locked.
 *
 * Uses only public APIs: LocationManager test providers (GPS, network and, on API 31+, the platform
 * fused provider) and FusedLocationProviderClient mock mode. It never touches the mock flag of a
 * Location (isFromMockProvider / isMock): Android sets it and client apps can see it.
 */
@SuppressLint("StaticFieldLeak") // holds the application context only
object MockEngine {
    private const val TAG = "DfMock"
    private const val PREFS = "devfriend.location"
    private const val KEY_ACTIVE = "sessionActive"
    private const val TICK_MS = 1000L

    private enum class Mode { STATIC, ROUTE }

    private val thread = HandlerThread("df-mock").apply { start() }
    private val h = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())

    private lateinit var app: Context
    @Volatile private var sink: EventChannel.EventSink? = null

    // ── session state (only touched on the df-mock thread) ──
    private var state = "idle"
    private var mode: Mode? = null
    private var sessionId: String? = null
    private var startedAtMs: Long? = null
    private var startedElapsed = 0L
    private var error: String? = null
    private var intervalMs = 1000L

    private var staticFix: Map<String, Any?>? = null
    private var staticAccuracy = 10.0

    private var sim: RouteSimulator? = null
    private var routeAccuracy = 10.0
    private var restoreOnArrival = false
    private var drift: SeededDrift? = null
    private var paused = false
    private var feedPausedUntil = 0L
    private var jumpPending: GeoPt? = null

    private var lastTick = 0L
    private var lastPublishAt = 0L
    private var observedIntervalMs: Long? = null
    private var updatesSent = 0
    private var lastPosition: Map<String, Any?>? = null

    private val providers = mutableListOf<String>()
    private var fused: FusedLocationProviderClient? = null
    private var fusedOn = false
    private var processEndChecked = false
    @Volatile var serviceRunning = false

    private val tick = object : Runnable {
        override fun run() {
            onTick()
            if (mode != null) h.postDelayed(this, TICK_MS)
        }
    }

    fun init(ctx: Context) {
        if (!::app.isInitialized) app = ctx.applicationContext
    }

    fun setSink(s: EventChannel.EventSink?) {
        sink = s
        if (s != null) h.post { emit() }
    }

    /** Runs [block] on the engine thread and delivers its result (or MockError) on the main thread. */
    fun <T> exec(block: () -> T, done: (Result<T>) -> Unit) {
        h.post {
            val r = try {
                Result.success(block())
            } catch (e: Throwable) {
                Log.w(TAG, "engine call failed", e)
                Result.failure(e)
            }
            main.post { done(r) }
        }
    }

    // ── capability ──

    private fun mockAllowed(): Boolean {
        val ops = app.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        return try {
            ops.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_MOCK_LOCATION, Process.myUid(), app.packageName) == AppOpsManager.MODE_ALLOWED
        } catch (e: Exception) {
            false
        }
    }

    private fun hasLocationPermission(): Boolean =
        app.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            app.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    /** Location-type foreground services need a location permission on Android 14+. */
    private fun needsLocationPermission() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && !hasLocationPermission()

    private fun devOptionsEnabled(): Boolean =
        Settings.Global.getInt(app.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1

    fun capability(): Map<String, Any?> {
        checkProcessEnded()
        if (state == "interrupted") return mapOf("status" to "interrupted", "reason" to "The last mock session was interrupted ($error).")
        if (mode != null) return mapOf("status" to "running", "reason" to "A DevFriend mock session is active.")
        if (!mockAllowed()) {
            // The Dart setup guide (location_setup_view.dart) keys step 1 off the "Developer options are off"
            // prefix; keep the wording stable or update both sides.
            val reason = if (!devOptionsEnabled()) {
                "Developer options are off. Enable them, then choose DevFriend under \"Select mock location app\"."
            } else {
                "DevFriend is not selected as the mock location app (Developer options > Select mock location app)."
            }
            return mapOf("status" to "setupRequired", "reason" to reason, "action" to "Open developer options")
        }
        if (needsLocationPermission()) {
            return mapOf("status" to "setupRequired", "reason" to "Android needs location permission to run the mock-location service.", "action" to "Grant location permission")
        }
        return mapOf("status" to "available")
    }

    fun devOptionsIntent(): Intent =
        if (devOptionsEnabled()) Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS) else Intent(Settings.ACTION_DEVICE_INFO_SETTINGS)

    fun devOptionsOn() = devOptionsEnabled()

    // ── commands (engine thread) ──

    private fun prerequisites() {
        if (!mockAllowed()) throw MockError("MOCK_NOT_ALLOWED", "DevFriend is not selected as the mock location app.")
        if (needsLocationPermission()) throw MockError("LOCATION_PERMISSION", "Location permission is required for the mock-location service.")
    }

    private fun num(m: Map<*, *>, k: String): Double? = (m[k] as? Number)?.toDouble()?.takeIf { it.isFinite() }

    private fun parseFix(m: Map<*, *>): Map<String, Any?> {
        val lat = num(m, "lat") ?: throw MockError("INVALID_ARGS", "lat missing")
        val lon = num(m, "lon") ?: throw MockError("INVALID_ARGS", "lon missing")
        if (!GeoMath.validLat(lat) || !GeoMath.validLon(lon)) throw MockError("INVALID_ARGS", "Coordinates out of range")
        val acc = (num(m, "accuracyM") ?: 10.0).coerceIn(1.0, 1000.0)
        val brg = num(m, "bearingDeg")?.let { ((it % 360) + 360) % 360 }
        val spd = num(m, "speedMps")?.coerceAtLeast(0.0)
        return mapOf("lat" to lat, "lon" to lon, "accuracyM" to acc, "altitudeM" to num(m, "altitudeM"), "bearingDeg" to brg, "speedMps" to spd)
    }

    fun startStatic(args: Map<*, *>) {
        val fix = parseFix(args["fix"] as? Map<*, *> ?: throw MockError("INVALID_ARGS", "fix missing"))
        val interval = ((args["intervalSec"] as? Number)?.toInt() ?: 1).coerceIn(1, 60)
        begin()
        mode = Mode.STATIC
        staticFix = fix
        staticAccuracy = fix["accuracyM"] as Double
        intervalMs = interval * 1000L
        state = "staticRunning"
        afterStart()
    }

    fun updateStatic(args: Map<*, *>) {
        if (mode != Mode.STATIC) throw MockError("NOT_RUNNING", "No static mock session is running.")
        staticFix = parseFix(args)
        staticAccuracy = staticFix!!["accuracyM"] as Double
        publishNow()
        emit()
    }

    fun startRoute(args: Map<*, *>) {
        val raw = args["points"] as? List<*> ?: throw MockError("INVALID_ARGS", "points missing")
        if (raw.size > 100_000) throw MockError("INVALID_ARGS", "Too many points")
        val pts = raw.map {
            val m = it as? Map<*, *> ?: throw MockError("INVALID_ARGS", "bad point")
            val lat = num(m, "lat") ?: throw MockError("INVALID_ARGS", "lat missing")
            val lon = num(m, "lon") ?: throw MockError("INVALID_ARGS", "lon missing")
            if (!GeoMath.validLat(lat) || !GeoMath.validLon(lon)) throw MockError("INVALID_ARGS", "Coordinates out of range")
            RoutePt(lat, lon, ((m["dwellSec"] as? Number)?.toInt() ?: 0).coerceIn(0, 600), num(m, "altitudeM"), (m["timeMs"] as? Number)?.toLong())
        }
        var useTiming = args["useOriginalTiming"] == true
        if (useTiming && RoutePlan.timingError(pts) != null) useTiming = false // Dart already warned the user
        val loop = args["loop"] == true && !useTiming
        val plan = try {
            RoutePlan.build(pts, loop, useTiming)
        } catch (e: IllegalArgumentException) {
            throw MockError("INVALID_ARGS", e.message ?: "Invalid route")
        }
        if (plan.vertexCount < 2) throw MockError("INVALID_ARGS", "A route needs two distinct points")
        val speed = (num(args, "speedKmh") ?: 25.0).coerceIn(0.0, 150.0)
        begin()
        mode = Mode.ROUTE
        sim = RouteSimulator(plan, speed)
        intervalMs = ((args["intervalSec"] as? Number)?.toInt() ?: 1).coerceIn(1, 60) * 1000L
        routeAccuracy = (num(args, "accuracyM") ?: 10.0).coerceIn(1.0, 1000.0)
        restoreOnArrival = args["restoreOnArrival"] == true
        val driftR = (num(args, "driftRadiusM") ?: 0.0).coerceIn(0.0, 100.0)
        drift = if (driftR > 0) SeededDrift((args["driftSeed"] as? Number)?.toInt() ?: 42, driftR) else null
        state = "moving"
        afterStart()
    }

    /** Shared start: checks prerequisites; reuses providers when replacing a running session. */
    private fun begin() {
        prerequisites()
        if (state == "interrupted") resetSession()
        if (providers.isEmpty()) addProviders()
        h.removeCallbacks(tick)
        sessionId = UUID.randomUUID().toString()
        startedAtMs = System.currentTimeMillis()
        startedElapsed = SystemClock.elapsedRealtime()
        error = null
        paused = false
        feedPausedUntil = 0
        jumpPending = null
        sim = null
        drift = null
        lastPublishAt = 0
        observedIntervalMs = null
        updatesSent = 0
        lastTick = SystemClock.elapsedRealtime()
    }

    private fun afterStart() {
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_ACTIVE, true).apply()
        publishNow()
        emit()
        h.postDelayed(tick, TICK_MS)
        main.post {
            try {
                val i = Intent(app, MockLocationService::class.java).setAction(MockLocationService.ACTION_RUN)
                app.startForegroundService(i)
            } catch (e: Exception) {
                Log.w(TAG, "startForegroundService failed", e)
                h.post { interrupt("FOREGROUND_NOT_ALLOWED") }
            }
        }
    }

    fun pause() {
        if (mode != Mode.ROUTE || sim?.arrived == true) return
        paused = true
        emit()
    }

    fun resume() {
        if (mode != Mode.ROUTE) return
        paused = false
        lastTick = SystemClock.elapsedRealtime()
        emit()
    }

    fun setSpeed(kmh: Double) {
        if (!kmh.isFinite()) throw MockError("INVALID_ARGS", "speed")
        sim?.setSpeed(kmh.coerceIn(0.0, 150.0))
        emit()
    }

    fun pauseFeed(seconds: Int) {
        if (mode == null) return
        feedPausedUntil = SystemClock.elapsedRealtime() + seconds.coerceIn(1, 3600) * 1000L
        emit()
    }

    /** Static: moves the static fix. Route: publishes one fix at the point now, then playback continues. */
    fun jumpTo(lat: Double, lon: Double) {
        if (!GeoMath.validLat(lat) || !GeoMath.validLon(lon)) throw MockError("INVALID_ARGS", "Coordinates out of range")
        when (mode) {
            Mode.STATIC -> staticFix = staticFix!!.toMutableMap().apply { put("lat", lat); put("lon", lon) }
            Mode.ROUTE -> jumpPending = GeoPt(lat, lon)
            null -> return
        }
        publishNow()
        emit()
    }

    /** Idempotent: removes DevFriend's test providers, ends fused mock mode, stops the service. */
    fun stop() {
        h.removeCallbacks(tick)
        if (mode != null) {
            state = "stopping"
            emit()
        }
        removeProviders()
        resetSession()
        stopService()
        emit()
    }

    fun currentState(): Map<String, Any?> {
        checkProcessEnded()
        return eventMap()
    }

    /** Called by the service if Android destroys it while a session is active. */
    fun onServiceDestroyed() {
        serviceRunning = false
        h.post { if (mode != null) interrupt("SERVICE_STOPPED") }
    }

    // ── internals ──

    private fun resetSession() {
        mode = null
        state = "idle"
        sessionId = null
        startedAtMs = null
        error = null
        sim = null
        staticFix = null
        drift = null
        paused = false
        feedPausedUntil = 0
        jumpPending = null
        lastPosition = null
        updatesSent = 0
        observedIntervalMs = null
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_ACTIVE, false).apply()
    }

    private fun interrupt(code: String) {
        Log.w(TAG, "interrupted: $code")
        h.removeCallbacks(tick)
        removeProviders()
        val keepId = sessionId; val keepStart = startedAtMs; val keepPos = lastPosition; val keepSent = updatesSent
        resetSession()
        state = "interrupted"
        error = code
        sessionId = keepId; startedAtMs = keepStart; lastPosition = keepPos; updatesSent = keepSent
        stopService()
        emit()
    }

    /** A new process found the "active" flag set but no running engine: the old process died. */
    private fun checkProcessEnded() {
        if (processEndChecked) return
        processEndChecked = true
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (mode == null && prefs.getBoolean(KEY_ACTIVE, false)) {
            for (p in allProviderNames()) try { lm().removeTestProvider(p) } catch (_: Exception) {}
            prefs.edit().putBoolean(KEY_ACTIVE, false).apply()
            state = "interrupted"
            error = "PROCESS_ENDED"
        }
    }

    private fun stopService() {
        main.post {
            try {
                app.stopService(Intent(app, MockLocationService::class.java))
            } catch (_: Exception) {}
        }
    }

    private fun lm() = app.getSystemService(Context.LOCATION_SERVICE) as LocationManager

    private fun allProviderNames(): List<String> {
        val l = mutableListOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) l.add(LocationManager.FUSED_PROVIDER)
        return l
    }

    private fun addProviders() {
        val lm = lm()
        for (name in allProviderNames()) {
            try { lm.removeTestProvider(name) } catch (_: Exception) {}
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    val props = ProviderProperties.Builder()
                        .setHasNetworkRequirement(name == LocationManager.NETWORK_PROVIDER)
                        .setHasSatelliteRequirement(name == LocationManager.GPS_PROVIDER)
                        .setHasAltitudeSupport(true)
                        .setHasSpeedSupport(true)
                        .setHasBearingSupport(true)
                        .setPowerUsage(ProviderProperties.POWER_USAGE_LOW)
                        .setAccuracy(ProviderProperties.ACCURACY_FINE)
                        .build()
                    lm.addTestProvider(name, props)
                } else {
                    addTestProviderLegacy(lm, name)
                }
                lm.setTestProviderEnabled(name, true)
                providers.add(name)
            } catch (e: SecurityException) {
                removeProviders()
                throw MockError("MOCK_NOT_ALLOWED", "Android refused the test provider: ${e.message}")
            } catch (e: Exception) {
                Log.w(TAG, "test provider $name unavailable", e)
            }
        }
        if (providers.isEmpty()) throw MockError("PROVIDER_UNAVAILABLE", "No location test provider could be added on this device.")
        try {
            val f = LocationServices.getFusedLocationProviderClient(app)
            fused = f
            f.setMockMode(true)
                .addOnSuccessListener { h.post { fusedOn = mode != null } }
                .addOnFailureListener { e -> Log.w(TAG, "fused mock mode unavailable", e); h.post { fusedOn = false } }
        } catch (e: Throwable) {
            Log.w(TAG, "fused provider unavailable", e)
            fused = null
        }
    }

    @Suppress("DEPRECATION")
    private fun addTestProviderLegacy(lm: LocationManager, name: String) {
        lm.addTestProvider(
            name,
            name == LocationManager.NETWORK_PROVIDER, name == LocationManager.GPS_PROVIDER, false, false,
            true, true, true, Criteria.POWER_LOW, Criteria.ACCURACY_FINE,
        )
    }

    private fun removeProviders() {
        val lm = lm()
        for (name in providers) {
            try { lm.setTestProviderEnabled(name, false) } catch (_: Exception) {}
            try { lm.removeTestProvider(name) } catch (e: Exception) { Log.w(TAG, "removeTestProvider $name", e) }
        }
        providers.clear()
        val f = fused
        if (f != null) {
            try { f.setMockMode(false) } catch (_: Throwable) {}
        }
        fused = null
        fusedOn = false
    }

    private fun feedPaused() = feedPausedUntil > SystemClock.elapsedRealtime()

    private fun onTick() {
        if (mode == null) return
        if (!mockAllowed()) {
            interrupt("MOCK_NOT_ALLOWED")
            return
        }
        val now = SystemClock.elapsedRealtime()
        val dt = now - lastTick
        lastTick = now
        val s = sim
        if (mode == Mode.ROUTE && s != null && !paused) s.advance(dt) // movement continues during a feed pause (signal loss)
        if (s != null && s.arrived && state != "arrived") {
            state = "arrived"
            publishNow()
            emit()
            if (restoreOnArrival) stop()
            return
        }
        state = computeState()
        if (!feedPaused() && (lastPublishAt == 0L || now - lastPublishAt >= intervalMs - 50)) publishNow()
        emit()
    }

    private fun computeState(): String {
        if (mode == Mode.STATIC) return if (feedPaused()) "feedPaused" else "staticRunning"
        val s = sim ?: return state
        return when {
            s.arrived -> "arrived"
            feedPaused() -> "feedPaused"
            paused -> "paused"
            s.dwelling -> "dwelling"
            else -> "moving"
        }
    }

    private fun publishNow() {
        if (mode == null || feedPaused()) return
        val fix: Map<String, Any?> = when (mode) {
            Mode.STATIC -> staticFix!!
            Mode.ROUTE -> {
                val j = jumpPending
                if (j != null) {
                    jumpPending = null
                    mapOf("lat" to j.lat, "lon" to j.lon, "accuracyM" to routeAccuracy, "altitudeM" to null, "bearingDeg" to null, "speedMps" to null)
                } else {
                    val c = sim!!.current()
                    val p = drift?.apply(c.point) ?: c.point
                    mapOf("lat" to p.lat, "lon" to p.lon, "accuracyM" to routeAccuracy, "altitudeM" to c.altitudeM, "bearingDeg" to c.bearingDeg, "speedMps" to c.speedMps)
                }
            }
            null -> return
        }
        val lm = lm()
        try {
            for (name in providers) lm.setTestProviderLocation(name, buildLocation(name, fix))
            val f = fused
            if (f != null && fusedOn) {
                f.setMockLocation(buildLocation("fused", fix)).addOnFailureListener { e -> Log.w(TAG, "fused setMockLocation failed", e) }
            }
        } catch (e: SecurityException) {
            interrupt("MOCK_NOT_ALLOWED")
            return
        } catch (e: IllegalArgumentException) {
            interrupt("PROVIDER_REMOVED")
            return
        } catch (e: Exception) {
            Log.w(TAG, "publish failed", e)
            interrupt("INTERNAL")
            return
        }
        val now = SystemClock.elapsedRealtime()
        if (lastPublishAt != 0L) observedIntervalMs = now - lastPublishAt
        lastPublishAt = now
        updatesSent++
        lastPosition = fix
    }

    /** A complete Location: accuracy, wall time, elapsed realtime and optional altitude/bearing/speed. */
    private fun buildLocation(provider: String, fix: Map<String, Any?>): Location = Location(provider).apply {
        latitude = fix["lat"] as Double
        longitude = fix["lon"] as Double
        accuracy = (fix["accuracyM"] as Double).toFloat()
        time = System.currentTimeMillis()
        elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos()
        (fix["altitudeM"] as Double?)?.let {
            altitude = it
            verticalAccuracyMeters = accuracy * 1.5f
        }
        (fix["bearingDeg"] as Double?)?.let {
            bearing = it.toFloat()
            bearingAccuracyDegrees = 10f
        }
        (fix["speedMps"] as Double?)?.let {
            speed = it.toFloat()
            speedAccuracyMetersPerSecond = 0.5f
        }
    }

    private fun eventMap(): Map<String, Any?> {
        val s = sim
        val m = HashMap<String, Any?>()
        m["state"] = state
        m["sessionId"] = sessionId
        m["position"] = lastPosition
        m["startedAtMs"] = startedAtMs
        m["updatesSent"] = updatesSent
        m["observedIntervalMs"] = observedIntervalMs
        m["error"] = error
        if (mode == Mode.ROUTE && s != null) {
            m["traveledM"] = s.traveledM
            m["totalM"] = s.plan.totalM
            m["elapsedMs"] = s.elapsedMs
            m["speedKmh"] = s.speedKmh
            m["waypointIndex"] = s.nextVertex
        } else if (mode == Mode.STATIC) {
            m["elapsedMs"] = SystemClock.elapsedRealtime() - startedElapsed
        }
        return m
    }

    private var lastNotifiedState: String? = null
    private var lastNotifiedAt = 0L

    private fun emit() {
        val ev = eventMap()
        main.post { sink?.success(ev) }
        val now = SystemClock.elapsedRealtime()
        if (mode != null && (state != lastNotifiedState || now - lastNotifiedAt > 5000)) {
            lastNotifiedState = state
            lastNotifiedAt = now
            val text = notificationText()
            main.post { MockLocationService.updateNotification(app, text) }
        }
    }

    private fun notificationText(): String {
        val p = lastPosition
        val pos = if (p == null) "" else String.format(java.util.Locale.US, "%.5f, %.5f", p["lat"] as Double, p["lon"] as Double)
        val s = sim
        return when (state) {
            "staticRunning" -> "Static mock · $pos"
            "feedPaused" -> "Mock feed paused (real GPS is not disabled)"
            "paused" -> "Route paused · holding $pos"
            "arrived" -> "Arrived - holding location · $pos"
            "dwelling" -> "Route · stopped at waypoint · $pos"
            else -> if (s != null && s.plan.totalM > 0) {
                String.format(java.util.Locale.US, "Route %.0f%% · %.0f km/h", 100 * s.traveledM / s.plan.totalM, s.speedKmh)
            } else "Mock location running"
        }
    }
}
