package com.devcatstudios.devfriend.device

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings

/**
 * Opens a system settings screen for a [target] (SettingsTarget.name in Dart). Returns false when no
 * activity resolves for the intent; the Flutter UI then shows step-by-step instructions instead.
 * Never changes a setting itself.
 */
internal class SettingsOpener(private val ctx: Context, private val activity: Activity?) {

    fun open(target: String, packageName: String?): Boolean {
        val candidates: List<Intent> = when (target) {
            "developer" -> listOf(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS))
            // No public intent opens Wireless debugging directly: the UI explains the path inside Developer options.
            "wirelessDebugging" -> emptyList()
            "appDetails" -> listOf(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName ?: ctx.packageName, null)))
            "display" -> listOf(Intent(Settings.ACTION_DISPLAY_SETTINGS))
            // No public "font size" action: Display settings host font size on stock Android.
            "fontSize" -> listOf(Intent(Settings.ACTION_DISPLAY_SETTINGS))
            "accessibility" -> listOf(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            "locale" -> listOf(Intent(Settings.ACTION_LOCALE_SETTINGS))
            "date" -> listOf(Intent(Settings.ACTION_DATE_SETTINGS))
            "about" -> listOf(Intent(Settings.ACTION_DEVICE_INFO_SETTINGS))
            // Documented action string handled by the Settings app on most devices; resolved before use.
            "systemUpdate" -> listOf(Intent("android.settings.SYSTEM_UPDATE_SETTINGS"))
            "battery" -> listOf(Intent(Intent.ACTION_POWER_USAGE_SUMMARY), Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS))
            "storage" -> listOf(Intent(Settings.ACTION_INTERNAL_STORAGE_SETTINGS))
            "wifi" -> listOf(Intent(Settings.ACTION_WIFI_SETTINGS))
            "network" -> listOf(Intent(Settings.ACTION_WIRELESS_SETTINGS))
            "location" -> listOf(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
            else -> emptyList()
        }
        val pm = ctx.packageManager
        for (intent in candidates) {
            val resolves = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.resolveActivity(intent, PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong())) != null
            } else {
                @Suppress("DEPRECATION") pm.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY) != null
            }
            if (!resolves) continue
            try {
                val a = activity
                if (a != null) a.startActivity(intent) else ctx.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return true
            } catch (_: ActivityNotFoundException) {
                // try the next candidate
            } catch (_: SecurityException) {
                // try the next candidate
            }
        }
        return false
    }
}
