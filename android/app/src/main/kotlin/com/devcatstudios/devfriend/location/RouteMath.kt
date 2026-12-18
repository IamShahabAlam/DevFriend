package com.devcatstudios.devfriend.location

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

// ─────────────────────────────────────────────────────────────────────────────────────────────────
// SHARED PLAYBACK ALGORITHM (identical in lib/features/location_lab/logic/route_math.dart and geo.dart;
// change both together; the Dart unit tests pin the expected numbers).
//
// 1. Plan: consecutive points closer than 0.01 m are merged (dwell seconds summed, capped at 600);
//    in "original timing" mode points are kept. Loop mode closes the path with a final segment back
//    to the first point (unless last == first), so a looping route never teleports.
// 2. Distance: haversine on a sphere of radius 6,371,008.8 m; cumulative distance per vertex.
// 3. Position at distance d: segment k with cum[k] <= d < cum[k+1], fraction f, spherical slerp.
//    Bearing = initial bearing from the interpolated point to the segment end vertex.
// 4. Fixed-speed stepping, advance(dt): while budget > 0: dwell first; speed 0 = stationary hold;
//    else move toward the next vertex; on reaching vertex i start its dwell unless it is the final
//    vertex of an open route (arrived). The start point's dwell applies before departure. In loop
//    mode reaching the closing vertex wraps distance to 0 (lap+1, point 0's dwell applies again).
//    Speed changes only affect future movement. Pause = advance() is not called.
// 5. Original timing: strictly increasing timestamps required; position interpolated by time;
//    dwell and speed changes ignored; loop not allowed.
// 6. Seeded drift: mulberry32(seed); per *published* fix draw u1, u2:
//    r = radius*sqrt(u1), theta = 2*pi*u2, north = r*cos(theta), east = r*sin(theta).
// 7. ETA = remaining distance / speed + remaining dwell.
// ─────────────────────────────────────────────────────────────────────────────────────────────────

data class GeoPt(val lat: Double, val lon: Double)

data class RoutePt(val lat: Double, val lon: Double, val dwellSec: Int = 0, val altitudeM: Double? = null, val timeMs: Long? = null) {
    val pt get() = GeoPt(lat, lon)
}

object GeoMath {
    const val EARTH_RADIUS_M = 6371008.8
    const val DUPLICATE_THRESHOLD_M = 0.01
    const val MAX_DWELL_SEC = 600

    fun rad(d: Double) = d * PI / 180.0
    fun deg(r: Double) = r * 180.0 / PI

    fun normalizeLon(lon: Double): Double = (((lon + 180.0) % 360.0) + 360.0) % 360.0 - 180.0

    fun distanceM(a: GeoPt, b: GeoPt): Double {
        val p1 = rad(a.lat); val p2 = rad(b.lat)
        val dp = p2 - p1
        val dl = rad(b.lon - a.lon)
        val h = sin(dp / 2).let { it * it } + cos(p1) * cos(p2) * sin(dl / 2).let { it * it }
        return 2 * EARTH_RADIUS_M * asin(min(1.0, sqrt(h)))
    }

    fun bearingDeg(a: GeoPt, b: GeoPt): Double {
        val p1 = rad(a.lat); val p2 = rad(b.lat)
        val dl = rad(b.lon - a.lon)
        val y = sin(dl) * cos(p2)
        val x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (deg(atan2(y, x)) + 360.0) % 360.0
    }

    fun interpolate(a: GeoPt, b: GeoPt, f: Double): GeoPt {
        if (f <= 0) return a
        if (f >= 1) return b
        val p1 = rad(a.lat); val l1 = rad(a.lon); val p2 = rad(b.lat); val l2 = rad(b.lon)
        val delta = distanceM(a, b) / EARTH_RADIUS_M
        if (delta < 1e-9) {
            var dLon = b.lon - a.lon
            if (dLon > 180) dLon -= 360
            if (dLon < -180) dLon += 360
            return GeoPt(a.lat + (b.lat - a.lat) * f, normalizeLon(a.lon + dLon * f))
        }
        val sd = sin(delta)
        val wa = sin((1 - f) * delta) / sd
        val wb = sin(f * delta) / sd
        val x = wa * cos(p1) * cos(l1) + wb * cos(p2) * cos(l2)
        val y = wa * cos(p1) * sin(l1) + wb * cos(p2) * sin(l2)
        val z = wa * sin(p1) + wb * sin(p2)
        return GeoPt(deg(atan2(z, sqrt(x * x + y * y))), normalizeLon(deg(atan2(y, x))))
    }

    fun offsetM(p: GeoPt, northM: Double, eastM: Double): GeoPt {
        val dLat = deg(northM / EARTH_RADIUS_M)
        val cosLat = abs(cos(rad(p.lat))).coerceIn(1e-6, 1.0)
        val dLon = deg(eastM / (EARTH_RADIUS_M * cosLat))
        return GeoPt((p.lat + dLat).coerceIn(-90.0, 90.0), normalizeLon(p.lon + dLon))
    }

    fun validLat(v: Double) = v.isFinite() && v >= -90 && v <= 90
    fun validLon(v: Double) = v.isFinite() && v >= -180 && v <= 180
}

class RoutePlan private constructor(val points: List<RoutePt>, val cumulative: DoubleArray, val closed: Boolean, val timed: Boolean) {
    val totalM get() = if (cumulative.isEmpty()) 0.0 else cumulative.last()
    val vertexCount get() = cumulative.size

    fun vertex(i: Int) = points[i % points.size]

    fun dwellAt(i: Int): Int {
        if (!closed && i == vertexCount - 1) return 0
        return vertex(i).dwellSec.coerceIn(0, GeoMath.MAX_DWELL_SEC)
    }

    fun segmentAt(d: Double): Int {
        if (vertexCount < 2 || d <= 0) return 0
        if (d >= totalM) return vertexCount - 2
        var lo = 0; var hi = vertexCount - 1
        while (hi - lo > 1) {
            val mid = (lo + hi) ushr 1
            if (cumulative[mid] <= d) lo = mid else hi = mid
        }
        return lo
    }

    fun positionAt(d: Double): GeoPt {
        if (vertexCount < 2) return vertex(0).pt
        val dd = d.coerceIn(0.0, totalM)
        val k = segmentAt(dd)
        val len = cumulative[k + 1] - cumulative[k]
        val f = if (len <= 0) 0.0 else (dd - cumulative[k]) / len
        return GeoMath.interpolate(vertex(k).pt, vertex(k + 1).pt, f)
    }

    fun bearingAt(d: Double): Double {
        if (vertexCount < 2) return 0.0
        val k = segmentAt(d.coerceIn(0.0, totalM))
        val pos = positionAt(d)
        val end = vertex(k + 1).pt
        return if (GeoMath.distanceM(pos, end) < 0.01) GeoMath.bearingDeg(vertex(k).pt, end) else GeoMath.bearingDeg(pos, end)
    }

    fun altitudeAt(d: Double): Double? {
        if (vertexCount < 2) return vertex(0).altitudeM
        val dd = d.coerceIn(0.0, totalM)
        val k = segmentAt(dd)
        val a = vertex(k).altitudeM; val b = vertex(k + 1).altitudeM
        if (a == null || b == null) return a ?: b
        val len = cumulative[k + 1] - cumulative[k]
        val f = if (len <= 0) 0.0 else (dd - cumulative[k]) / len
        return a + (b - a) * f
    }

    companion object {
        fun build(input: List<RoutePt>, loop: Boolean, useOriginalTiming: Boolean): RoutePlan {
            val pts = ArrayList<RoutePt>()
            for (p in input) {
                require(GeoMath.validLat(p.lat) && GeoMath.validLon(p.lon)) { "Invalid coordinate" }
                if (!useOriginalTiming && pts.isNotEmpty() && GeoMath.distanceM(pts.last().pt, p.pt) < GeoMath.DUPLICATE_THRESHOLD_M) {
                    val last = pts.removeAt(pts.size - 1)
                    pts.add(RoutePt(last.lat, last.lon, min(GeoMath.MAX_DWELL_SEC, last.dwellSec + p.dwellSec), last.altitudeM ?: p.altitudeM, last.timeMs))
                } else {
                    pts.add(p)
                }
            }
            require(pts.isNotEmpty()) { "Empty route" }
            val closed = loop && !useOriginalTiming && pts.size >= 2 && GeoMath.distanceM(pts.last().pt, pts.first().pt) >= GeoMath.DUPLICATE_THRESHOLD_M
            val cum = ArrayList<Double>()
            cum.add(0.0)
            for (i in 1 until pts.size) cum.add(cum.last() + GeoMath.distanceM(pts[i - 1].pt, pts[i].pt))
            if (closed) cum.add(cum.last() + GeoMath.distanceM(pts.last().pt, pts.first().pt))
            return RoutePlan(pts, cum.toDoubleArray(), closed, useOriginalTiming)
        }

        /** Null when valid; otherwise the reason original timing cannot be used. */
        fun timingError(points: List<RoutePt>): String? {
            if (points.size < 2) return "At least two timed points are needed."
            for (i in points.indices) {
                val t = points[i].timeMs ?: return "Point ${i + 1} has no timestamp."
                if (i > 0 && t <= points[i - 1].timeMs!!) return "Timestamps are not strictly increasing at point ${i + 1}."
            }
            return null
        }
    }
}

class SimFix(val point: GeoPt, val bearingDeg: Double, val speedMps: Double, val altitudeM: Double?)

/** Native playback state machine; mirrors RouteSimulator in route_math.dart. */
class RouteSimulator(val plan: RoutePlan, speedKmh: Double) {
    var speedKmh = speedKmh.coerceIn(0.0, 150.0); private set
    var traveledM = 0.0; private set
    var nextVertex = 1; private set
    private var dwellLeftMs = 0.0
    var lap = 0; private set
    var elapsedMs = 0L; private set
    private var t0 = 0L
    private var seg = 0 // current time segment in original-timing mode
    var arrived = false; private set

    init {
        if (plan.timed) {
            t0 = plan.points.first().timeMs ?: 0L
        } else {
            dwellLeftMs = plan.dwellAt(0) * 1000.0
        }
        if (plan.vertexCount < 2) arrived = true
    }

    val dwelling get() = !arrived && dwellLeftMs > 0
    val holding get() = !arrived && !plan.timed && dwellLeftMs <= 0 && speedKmh <= 0

    fun setSpeed(kmh: Double) { speedKmh = kmh.coerceIn(0.0, 150.0) }

    fun advance(dtMs: Long) {
        if (dtMs <= 0 || arrived) return
        elapsedMs += dtMs
        if (plan.timed) {
            val now = t0 + elapsedMs
            if (now >= plan.points.last().timeMs!!) {
                traveledM = plan.totalM
                arrived = true
            } else {
                traveledM = timedDistance(now)
            }
            return
        }
        var budget = dtMs.toDouble()
        var guard = 0
        while (budget > 0 && !arrived && guard++ < 100000) {
            if (dwellLeftMs > 0) {
                val use = min(budget, dwellLeftMs)
                dwellLeftMs -= use
                budget -= use
                continue
            }
            val mps = speedKmh / 3.6
            if (mps <= 0) break
            val toNext = plan.cumulative[nextVertex] - traveledM
            val need = toNext / mps * 1000.0
            if (budget >= need) {
                budget -= need
                arriveAt(nextVertex)
            } else {
                traveledM += mps * budget / 1000.0
                budget = 0.0
            }
        }
    }

    private fun arriveAt(v: Int) {
        traveledM = plan.cumulative[v]
        val last = plan.vertexCount - 1
        if (v == last) {
            if (plan.closed) {
                lap++
                traveledM = 0.0
                nextVertex = 1
                dwellLeftMs = plan.dwellAt(0) * 1000.0
            } else {
                arrived = true
            }
            return
        }
        nextVertex = v + 1
        dwellLeftMs = plan.dwellAt(v) * 1000.0
    }

    private fun timedDistance(t: Long): Double {
        val pts = plan.points
        var k = 0
        while (k < pts.size - 2 && pts[k + 1].timeMs!! <= t) k++
        val ta = pts[k].timeMs!!; val tb = pts[k + 1].timeMs!!
        val f = ((t - ta).toDouble() / (tb - ta).toDouble()).coerceIn(0.0, 1.0)
        nextVertex = k + 1
        seg = k
        return plan.cumulative[k] + (plan.cumulative[k + 1] - plan.cumulative[k]) * f
    }

    fun current(): SimFix {
        val p = plan.positionAt(traveledM)
        val speed = if (plan.timed) {
            val k = seg
            val dt = (plan.points[k + 1].timeMs!! - plan.points[k].timeMs!!) / 1000.0
            if (arrived || dt <= 0) 0.0 else (plan.cumulative[k + 1] - plan.cumulative[k]) / dt
        } else if (arrived || dwelling || holding) 0.0 else speedKmh / 3.6
        return SimFix(p, plan.bearingAt(traveledM), speed, plan.altitudeAt(traveledM))
    }
}

/** mulberry32 with 32-bit Int arithmetic (matches Mulberry32 in route_math.dart). */
class Mulberry32(seed: Int) {
    private var a: Int = seed

    fun next(): Double {
        a += 0x6D2B79F5
        var t = a
        t = (t xor (t ushr 15)) * (t or 1)
        t = t xor (t + (t xor (t ushr 7)) * (t or 61))
        val r = t xor (t ushr 14)
        return (r.toLong() and 0xFFFFFFFFL).toDouble() / 4294967296.0
    }
}

class SeededDrift(seed: Int, private val radiusM: Double) {
    private val rng = Mulberry32(seed)

    fun apply(p: GeoPt): GeoPt {
        val u1 = rng.next(); val u2 = rng.next()
        if (radiusM <= 0) return p
        val r = radiusM * sqrt(u1)
        val th = 2 * PI * u2
        return GeoMath.offsetM(p, r * cos(th), r * sin(th))
    }
}

