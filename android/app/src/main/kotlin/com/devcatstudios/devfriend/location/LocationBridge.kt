package com.devcatstudios.devfriend.location

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Channel `devfriend/location` + EventChannel `devfriend/location/events` (contract:
 * lib/core/platform/contracts/location_engine.dart). Every engine call runs off the main thread and
 * every failure is returned as `result.error(code, message, null)`.
 */
class LocationBridge : FlutterPlugin, ActivityAware {
    private var channel: MethodChannel? = null
    private var events: EventChannel? = null
    private var context: Context? = null
    private var activity: Activity? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        MockEngine.init(binding.applicationContext)
        channel = MethodChannel(binding.binaryMessenger, "devfriend/location").also { ch -> ch.setMethodCallHandler(::onCall) }
        events = EventChannel(binding.binaryMessenger, "devfriend/location/events").also { ev ->
            ev.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) = MockEngine.setSink(sink)
                override fun onCancel(arguments: Any?) = MockEngine.setSink(null)
            })
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        MockEngine.setSink(null)
        channel = null
        events = null
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onDetachedFromActivityForConfigChanges() { activity = null }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onDetachedFromActivity() { activity = null }

    private fun <T> run(result: MethodChannel.Result, block: () -> T) {
        MockEngine.exec(block) { r ->
            r.fold(
                onSuccess = { result.success(it.takeUnless { v -> v is Unit }) },
                onFailure = { e ->
                    when (e) {
                        is MockError -> result.error(e.code, e.message, null)
                        is SecurityException -> result.error("MOCK_NOT_ALLOWED", e.message ?: "Not allowed", null)
                        else -> result.error("INTERNAL", e.message ?: e.javaClass.simpleName, null)
                    }
                },
            )
        }
    }

    private fun onCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "capability" -> run(result) { MockEngine.capability() }
                "openDeveloperOptions" -> result.success(openDeveloperOptions())
                "startStatic" -> run(result) { MockEngine.startStatic(call.arguments as? Map<*, *> ?: throw MockError("INVALID_ARGS", "arguments")) }
                "updateStatic" -> run(result) { MockEngine.updateStatic(call.arguments as? Map<*, *> ?: throw MockError("INVALID_ARGS", "arguments")) }
                "startRoute" -> run(result) { MockEngine.startRoute(call.arguments as? Map<*, *> ?: throw MockError("INVALID_ARGS", "arguments")) }
                "pause" -> run(result) { MockEngine.pause() }
                "resume" -> run(result) { MockEngine.resume() }
                "setSpeed" -> run(result) { MockEngine.setSpeed((call.arguments as? Number)?.toDouble() ?: throw MockError("INVALID_ARGS", "speed")) }
                "pauseFeed" -> run(result) { MockEngine.pauseFeed((call.arguments as? Number)?.toInt() ?: throw MockError("INVALID_ARGS", "seconds")) }
                "jumpTo" -> run(result) {
                    val m = call.arguments as? Map<*, *> ?: throw MockError("INVALID_ARGS", "arguments")
                    MockEngine.jumpTo((m["lat"] as? Number)?.toDouble() ?: Double.NaN, (m["lon"] as? Number)?.toDouble() ?: Double.NaN)
                }
                "stop" -> run(result) { MockEngine.stop() }
                "currentState" -> run(result) { MockEngine.currentState() }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            Log.w("DfLocationBridge", "call ${call.method} failed", e)
            result.error("INTERNAL", e.message, null)
        }
    }

    /** True when the Developer options screen opened; false when it is disabled (About phone opened instead) or unavailable. */
    private fun openDeveloperOptions(): Boolean {
        val ctx = activity ?: context ?: return false
        val enabled = MockEngine.devOptionsOn()
        val intent = MockEngine.devOptionsIntent()
        if (activity == null) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            ctx.startActivity(intent)
            enabled
        } catch (e: Exception) {
            Log.w("DfLocationBridge", "settings activity not available", e)
            false
        }
    }
}
