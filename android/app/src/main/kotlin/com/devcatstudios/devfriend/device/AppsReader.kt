package com.devcatstudios.devfriend.device

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.os.Build

/**
 * Launcher-visible apps only. The manifest `<queries>` declares the MAIN/LAUNCHER intent, so Android 11+
 * package visibility allows exactly these packages; DevFriend does not request QUERY_ALL_PACKAGES.
 */
internal class AppsReader(private val ctx: Context) {

    fun launcherApps(): List<Map<String, Any?>> {
        val pm = ctx.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved: List<ResolveInfo> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION") pm.queryIntentActivities(intent, 0)
        }
        val packages = resolved.mapNotNull { it.activityInfo?.packageName }.distinct()
        val out = ArrayList<Map<String, Any?>>(packages.size)
        for (pkg in packages) {
            try {
                out += describe(pm, pkg)
            } catch (_: Exception) {
                // Package disappeared or is no longer visible between the query and this call: skip it.
            }
        }
        out.sortBy { (it["label"] as? String)?.lowercase() ?: "" }
        return out
    }

    private fun describe(pm: PackageManager, pkg: String): Map<String, Any?> {
        val info: PackageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS.toLong()))
        } else {
            @Suppress("DEPRECATION") pm.getPackageInfo(pkg, PackageManager.GET_PERMISSIONS)
        }
        val app: ApplicationInfo? = info.applicationInfo
        val requested = info.requestedPermissions ?: emptyArray()
        val flags = info.requestedPermissionsFlags ?: IntArray(0)
        val perms = requested.mapIndexed { i, name ->
            mapOf("name" to name, "granted" to ((flags.getOrNull(i) ?: 0) and PackageInfo.REQUESTED_PERMISSION_GRANTED != 0))
        }
        return mapOf(
            "packageName" to pkg,
            "label" to (app?.loadLabel(pm)?.toString() ?: pkg),
            "versionName" to info.versionName,
            "versionCode" to info.longVersionCode,
            "targetSdk" to app?.targetSdkVersion,
            "minSdk" to app?.minSdkVersion,
            "firstInstallMs" to info.firstInstallTime,
            "lastUpdateMs" to info.lastUpdateTime,
            "isSystem" to ((app?.flags ?: 0) and ApplicationInfo.FLAG_SYSTEM != 0),
            "permissions" to perms,
        )
    }
}
