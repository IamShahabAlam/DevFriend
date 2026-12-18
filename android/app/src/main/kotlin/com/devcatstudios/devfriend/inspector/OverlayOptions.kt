package com.devcatstudios.devfriend.inspector

import android.os.Bundle

/** Mirror of the Dart `OverlayOptions` map (validated and clamped). */
data class OverlayOptions(
    val initialTool: String = "ruler",
    val gridSpacingDp: Int = 8,
    val gridColumns: Int = 4,
    val gridColor: Int = 0x66FF3B6E,
    val gridOpacity: Float = 0.4f,
    val magnification: Int = 4,
    val referenceImagePath: String? = null,
    val referenceOpacity: Float = 0.5f,
) {
    fun toBundle(): Bundle = Bundle().apply {
        putString("initialTool", initialTool)
        putInt("gridSpacingDp", gridSpacingDp)
        putInt("gridColumns", gridColumns)
        putInt("gridColor", gridColor)
        putFloat("gridOpacity", gridOpacity)
        putInt("magnification", magnification)
        putString("referenceImagePath", referenceImagePath)
        putFloat("referenceOpacity", referenceOpacity)
    }

    companion object {
        val TOOLS = listOf("ruler", "picker", "grid", "magnifier", "reference")

        fun fromMap(m: Map<*, *>): Bundle {
            fun int(k: String, d: Int) = (m[k] as? Number)?.toInt() ?: d
            fun float(k: String, d: Float) = (m[k] as? Number)?.toFloat() ?: d
            val tool = (m["initialTool"] as? String)?.takeIf { it in TOOLS } ?: "ruler"
            return OverlayOptions(
                initialTool = tool,
                gridSpacingDp = int("gridSpacingDp", 8).coerceIn(2, 200),
                gridColumns = int("gridColumns", 4).coerceIn(1, 24),
                gridColor = (m["gridColor"] as? Number)?.toLong()?.toInt() ?: 0x66FF3B6E,
                gridOpacity = float("gridOpacity", 0.4f).coerceIn(0.05f, 1f),
                magnification = int("magnification", 4).coerceIn(2, 8),
                referenceImagePath = m["referenceImagePath"] as? String,
                referenceOpacity = float("referenceOpacity", 0.5f).coerceIn(0f, 1f),
            ).toBundle()
        }

        fun fromBundle(b: Bundle?): OverlayOptions {
            if (b == null) return OverlayOptions()
            return OverlayOptions(
                initialTool = b.getString("initialTool")?.takeIf { it in TOOLS } ?: "ruler",
                gridSpacingDp = b.getInt("gridSpacingDp", 8),
                gridColumns = b.getInt("gridColumns", 4),
                gridColor = b.getInt("gridColor", 0x66FF3B6E),
                gridOpacity = b.getFloat("gridOpacity", 0.4f),
                magnification = b.getInt("magnification", 4),
                referenceImagePath = b.getString("referenceImagePath"),
                referenceOpacity = b.getFloat("referenceOpacity", 0.5f),
            )
        }
    }
}
