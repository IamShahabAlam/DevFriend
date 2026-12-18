package com.devcatstudios.devfriend.bridge

import android.app.Activity
import android.app.Application
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Channel `devfriend/auth_browser` (contract: lib/core/platform/auth_browser.dart).
 *
 * `authorize({url, callbackScheme})` opens an https authorization URL in the user's default browser (never a
 * web view, so the app cannot see the password) and answers with the full redirect URL that comes back to
 * [AuthRedirectActivity], or the error code `cancelled` when the user returns to the app without finishing.
 * Only one sign-in can wait at a time, and a redirect is accepted only while one is waiting; the Dart side
 * still validates the exact address, `state` and `iss` of whatever arrives.
 */
class AuthBrowserBridge : FlutterPlugin, ActivityAware, Application.ActivityLifecycleCallbacks {
    private var channel: MethodChannel? = null
    private var activity: Activity? = null
    private val main = Handler(Looper.getMainLooper())

    private var pending: MethodChannel.Result? = null
    private var expectedScheme: String? = null
    private var leftApp = false
    private var cancelCheck: Runnable? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        instance = this
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result -> handle(call, result) }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        finish(null, "detached")
        if (instance === this) instance = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = attach(binding.activity)

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = attach(binding.activity)

    override fun onDetachedFromActivityForConfigChanges() = detach()

    override fun onDetachedFromActivity() = detach()

    private fun attach(a: Activity) {
        activity = a
        a.application.registerActivityLifecycleCallbacks(this)
    }

    private fun detach() {
        activity?.application?.unregisterActivityLifecycleCallbacks(this)
        activity = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "authorize") {
            result.notImplemented()
            return
        }
        val url = call.argument<String>("url")
        val scheme = call.argument<String>("callbackScheme")
        val uri = url?.let { Uri.parse(it) }
        if (uri == null || uri.scheme != "https" || scheme.isNullOrEmpty()) {
            result.error("bad_args", "Invalid sign-in request", null)
            return
        }
        val a = activity
        if (a == null) {
            result.error("no_activity", "The app is not in the foreground", null)
            return
        }
        if (pending != null) {
            result.error("busy", "A sign-in is already open in the browser", null)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE)
            pending = result
            expectedScheme = scheme
            leftApp = false
            a.startActivity(intent)
        } catch (e: ActivityNotFoundException) {
            pending = null
            expectedScheme = null
            result.error("no_browser", "No browser is installed to sign in with", null)
        }
    }

    /** Called by [AuthRedirectActivity]. Returns true when a sign-in was waiting for this redirect. */
    private fun complete(uri: Uri): Boolean {
        if (pending == null || uri.scheme != expectedScheme) return false
        finish(uri.toString(), null)
        return true
    }

    private fun finish(url: String?, error: String?) {
        val r = pending ?: return
        pending = null
        expectedScheme = null
        leftApp = false
        cancelCheck?.let { main.removeCallbacks(it) }
        cancelCheck = null
        if (error != null) r.error(error, "Sign-in was not completed", null) else r.success(url)
    }

    // The user came back to the app without a redirect: the browser was closed (cancelled). The redirect
    // activity runs before the app resumes, so a short grace period is enough.
    override fun onActivityPaused(a: Activity) {
        if (a === activity && pending != null) leftApp = true
    }

    override fun onActivityResumed(a: Activity) {
        if (a !== activity || pending == null || !leftApp) return
        cancelCheck?.let { main.removeCallbacks(it) }
        val check = Runnable { if (pending != null) finish(null, "cancelled") }
        cancelCheck = check
        main.postDelayed(check, 800)
    }

    override fun onActivityCreated(a: Activity, savedInstanceState: Bundle?) {}
    override fun onActivityStarted(a: Activity) {}
    override fun onActivityStopped(a: Activity) {}
    override fun onActivitySaveInstanceState(a: Activity, outState: Bundle) {}
    override fun onActivityDestroyed(a: Activity) {}

    companion object {
        const val CHANNEL = "devfriend/auth_browser"

        @Volatile
        private var instance: AuthBrowserBridge? = null

        /** Main thread only (activity callbacks). */
        fun deliver(uri: Uri): Boolean = instance?.complete(uri) ?: false
    }
}
