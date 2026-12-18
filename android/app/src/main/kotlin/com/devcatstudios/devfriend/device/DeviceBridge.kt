package com.devcatstudios.devfriend.device

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Channel `devfriend/device` (contract: lib/core/platform/contracts/device_source.dart).
 *
 * Methods:
 *  - `snapshot(List<String> sectionIds)` -> Map<sectionId, List<fieldMap>>
 *  - `installedApps()` -> List<appMap> (launcher-visible packages only; no QUERY_ALL_PACKAGES)
 *  - `openSettings({target, packageName})` -> Boolean (false when the intent does not resolve)
 *  - `sensors()` -> List<sensorMap>
 *
 * Reads run on a background executor; every exception is converted to `result.error` here so a
 * failure never crashes the app. Only public SDK APIs are used.
 */
class DeviceBridge : FlutterPlugin, ActivityAware {
    private var channel: MethodChannel? = null
    private var appContext: Context? = null
    private var activity: Activity? = null
    private var executor: ExecutorService? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        executor = Executors.newSingleThreadExecutor()
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result -> handle(call, result) }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        executor?.shutdown()
        executor = null
        appContext = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val ctx = appContext
        if (ctx == null) {
            result.error("NOT_ATTACHED", "Device bridge is not attached", null)
            return
        }
        try {
            when (call.method) {
                "snapshot" -> {
                    val ids = (call.arguments as? List<*>)?.mapNotNull { it as? String } ?: emptyList()
                    background(result) { DeviceInfoReader(ctx, activity).snapshot(ids) }
                }
                "installedApps" -> background(result) { AppsReader(ctx).launcherApps() }
                "sensors" -> background(result) { SensorsReader(ctx).list() }
                "openSettings" -> {
                    // Must run on the main thread (starts an activity).
                    val target = call.argument<String>("target") ?: ""
                    val pkg = call.argument<String>("packageName")
                    result.success(SettingsOpener(ctx, activity).open(target, pkg))
                }
                else -> result.notImplemented()
            }
        } catch (t: Throwable) {
            Log.w(TAG, "${call.method} failed", t)
            result.error("DEVICE_ERROR", t.message ?: t.javaClass.simpleName, null)
        }
    }

    /** Runs [work] off the main thread and replies on the main thread; errors become `result.error`. */
    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        val ex = executor
        if (ex == null || ex.isShutdown) {
            result.error("NOT_ATTACHED", "Device bridge is shutting down", null)
            return
        }
        ex.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (t: Throwable) {
                Log.w(TAG, "background read failed", t)
                main.post { result.error("DEVICE_ERROR", t.message ?: t.javaClass.simpleName, null) }
            }
        }
    }

    companion object {
        const val CHANNEL = "devfriend/device"
        const val TAG = "DfDevice"
    }
}
