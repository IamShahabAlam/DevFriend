package com.devcatstudios.devfriend.bridge

import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.os.Bundle
import com.devcatstudios.devfriend.MainActivity

/**
 * Receives the sign-in redirect (`com.devcatstudios.devfriend:/oauth2redirect/...`, RFC 8252 private-use scheme)
 * from the browser, hands it to [AuthBrowserBridge] and brings the app's existing task back to the front.
 * It shows nothing and keeps no history. A redirect that arrives when no sign-in is waiting is ignored.
 */
class AuthRedirectActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        intent?.data?.let { AuthBrowserBridge.deliver(it) }
        bringAppToFront()
        finish()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        intent.data?.let { AuthBrowserBridge.deliver(it) }
        bringAppToFront()
        finish()
    }

    private fun bringAppToFront() {
        val tasks = getSystemService(ActivityManager::class.java)?.appTasks.orEmpty()
        val main = tasks.firstOrNull { it.taskInfo.baseActivity?.className == MainActivity::class.java.name }
        if (main != null) {
            main.moveToFront()
        } else {
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }
}
