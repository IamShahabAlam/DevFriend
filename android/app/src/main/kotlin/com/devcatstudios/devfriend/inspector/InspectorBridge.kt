package com.devcatstudios.devfriend.inspector

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * Channel `devfriend/inspector` + events `devfriend/inspector/events`.
 * The overlay itself lives in [OverlayService]; this bridge only starts/stops it and runs the
 * MediaProjection consent through the Flutter activity.
 */
class InspectorBridge : FlutterPlugin, ActivityAware, PluginRegistry.ActivityResultListener, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var events: EventChannel? = null
    private var context: Context? = null
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingCapture: MethodChannel.Result? = null

    companion object {
        private const val REQ_CAPTURE = 0x1D5C
        val CAPTURE_TOOLS = listOf("picker", "magnifier")
        val NO_CAPTURE_TOOLS = listOf("ruler", "grid", "reference")
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "devfriend/inspector").also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, "devfriend/inspector/events").also {
            it.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
                    InspectorState.sink = sink
                }

                override fun onCancel(arguments: Any?) {
                    InspectorState.sink = null
                }
            })
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        InspectorState.sink = null
        channel = null
        events = null
        context = null
    }

    // ActivityAware
    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context ?: return result.error("NO_CONTEXT", "Inspector is not attached.", null)
        try {
            when (call.method) {
                "support" -> result.success(support(ctx))
                "requestOverlayPermission" -> result.success(openOverlaySettings(ctx))
                "start" -> start(ctx, call, result)
                "requestCapture" -> requestCapture(ctx, result)
                "stop" -> {
                    // Synchronous when the service lives in this process, so the next currentState is accurate.
                    if (!OverlayService.stopNow(ctx) && !OverlayService.isRunning) InspectorState.update(InspectorState.STATE_IDLE)
                    result.success(null)
                }
                "currentState" -> {
                    // The service is authoritative: if it is gone, nothing is running.
                    if (!OverlayService.isRunning && InspectorState.state != InspectorState.STATE_IDLE &&
                        InspectorState.state != InspectorState.STATE_INTERRUPTED && InspectorState.state != InspectorState.STATE_ERROR
                    ) {
                        InspectorState.update(InspectorState.STATE_IDLE)
                    }
                    result.success(InspectorState.toMap())
                }
                "drainPickedColors" -> result.success(InspectorState.drain())
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("INSPECTOR_ERROR", e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun support(ctx: Context): Map<String, Any?> {
        val overlay = if (Settings.canDrawOverlays(ctx)) {
            cap(if (OverlayService.isRunning) "running" else "available")
        } else {
            cap("setupRequired", "Allow \"Display over other apps\" for DevFriend to show the floating toolbox.", "Open settings")
        }
        val mpm = ctx.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        val capture = when {
            mpm == null -> cap("notSupported", "Screen capture is not available on this device. Ruler, grid and reference still work.")
            OverlayService.captureActive -> cap("running", "Screen capture is active for this session.")
            else -> cap("setupRequired", "The colour picker and live magnifier need screen capture. Android asks for consent each session; protected screens are never captured.", "Allow screen capture")
        }
        return mapOf("overlay" to overlay, "capture" to capture, "captureTools" to CAPTURE_TOOLS, "overlayTools" to NO_CAPTURE_TOOLS)
    }

    private fun cap(status: String, reason: String? = null, action: String? = null) = mapOf("status" to status, "reason" to reason, "action" to action)

    private fun openOverlaySettings(ctx: Context): Boolean {
        val intent = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${ctx.packageName}"))
        return try {
            val a = activity
            if (a != null) a.startActivity(intent) else ctx.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (e: ActivityNotFoundException) {
            try {
                ctx.startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                true
            } catch (e2: Exception) {
                false
            }
        }
    }

    private fun start(ctx: Context, call: MethodCall, result: MethodChannel.Result) {
        if (!Settings.canDrawOverlays(ctx)) {
            return result.error("OVERLAY_PERMISSION", "Allow \"Display over other apps\" for DevFriend first.", null)
        }
        val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
        val intent = Intent(ctx, OverlayService::class.java).setAction(OverlayService.ACTION_START)
        intent.putExtra(OverlayService.EXTRA_OPTIONS, OverlayOptions.fromMap(args))
        try {
            ctx.startForegroundService(intent)
            result.success(null)
        } catch (e: Exception) {
            // e.g. ForegroundServiceStartNotAllowedException when not in the foreground
            result.error("START_FAILED", "The floating toolbox could not start: ${e.message ?: e.javaClass.simpleName}", null)
        }
    }

    private fun requestCapture(ctx: Context, result: MethodChannel.Result) {
        if (!OverlayService.isRunning) return result.error("NOT_RUNNING", "Start the floating toolbox first.", null)
        if (OverlayService.captureActive) return result.success(null) // once per capture session
        val a = activity ?: return result.error("NO_ACTIVITY", "Open DevFriend to allow screen capture.", null)
        if (pendingCapture != null) return result.error("BUSY", "A screen capture request is already open.", null)
        val mpm = ctx.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
            ?: return result.error("CAPTURE_UNAVAILABLE", "Screen capture is not available on this device.", null)
        pendingCapture = result
        try {
            a.startActivityForResult(CaptureConsentActivity.consentIntent(mpm), REQ_CAPTURE)
        } catch (e: Exception) {
            pendingCapture = null
            result.error("CAPTURE_UNAVAILABLE", "The screen capture dialog could not be opened.", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_CAPTURE) return false
        val r = pendingCapture ?: return true
        pendingCapture = null
        val ctx = context
        if (resultCode != Activity.RESULT_OK || data == null || ctx == null) {
            r.error("CAPTURE_DENIED", "Screen capture was not allowed.", null)
            return true
        }
        if (!OverlayService.isRunning) {
            r.error("NOT_RUNNING", "The floating toolbox stopped before capture was allowed.", null)
            return true
        }
        OverlayService.deliverConsent(ctx, resultCode, data)
        r.success(null)
        return true
    }
}
