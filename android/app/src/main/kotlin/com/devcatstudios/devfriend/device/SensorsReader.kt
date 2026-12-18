package com.devcatstudios.devfriend.device

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorManager

/** Sensor inventory (availability only; live readings come from sensors_plus on the Dart side). */
internal class SensorsReader(private val ctx: Context) {

    private val known = linkedMapOf(
        Sensor.TYPE_ACCELEROMETER to "accelerometer",
        Sensor.TYPE_GYROSCOPE to "gyroscope",
        Sensor.TYPE_MAGNETIC_FIELD to "magnetometer",
        Sensor.TYPE_PROXIMITY to "proximity",
        Sensor.TYPE_LIGHT to "light",
        Sensor.TYPE_PRESSURE to "pressure",
        Sensor.TYPE_GRAVITY to "gravity",
        Sensor.TYPE_LINEAR_ACCELERATION to "linearAcceleration",
        Sensor.TYPE_ROTATION_VECTOR to "rotationVector",
        Sensor.TYPE_STEP_COUNTER to "stepCounter",
        Sensor.TYPE_AMBIENT_TEMPERATURE to "ambientTemperature",
        Sensor.TYPE_RELATIVE_HUMIDITY to "relativeHumidity",
    )

    fun list(): List<Map<String, Any?>> {
        val sm = ctx.getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return known.values.map { absent(it) }
        val all = sm.getSensorList(Sensor.TYPE_ALL)
        val out = mutableListOf<Map<String, Any?>>()
        val seen = mutableSetOf<String>()
        for (s in all) {
            val type = known[s.type] ?: s.stringType ?: "type${s.type}"
            seen += type
            out += mapOf(
                "type" to type,
                "name" to s.name,
                "vendor" to s.vendor,
                "version" to s.version,
                "available" to true,
                "maxRange" to s.maximumRange.toDouble(),
                "resolution" to s.resolution.toDouble(),
                "powerMa" to s.power.toDouble(),
                "minDelayUs" to s.minDelay,
                "wakeUp" to s.isWakeUpSensor,
            )
        }
        for (t in known.values) if (t !in seen) out += absent(t)
        return out
    }

    private fun absent(type: String): Map<String, Any?> = mapOf("type" to type, "available" to false)
}
