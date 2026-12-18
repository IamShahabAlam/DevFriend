package com.devcatstudios.devfriend.location

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.util.Log
import com.devcatstudios.devfriend.R

/**
 * Foreground service (type "location") that keeps the mock-location session alive while DevFriend is
 * in the background or the screen is locked. Shows a persistent notification with the real session
 * state and a Stop action. Playback itself runs in [MockEngine].
 */
class MockLocationService : Service() {
    companion object {
        const val ACTION_RUN = "com.devcatstudios.devfriend.location.RUN"
        const val ACTION_STOP = "com.devcatstudios.devfriend.location.STOP"
        private const val CHANNEL = "devfriend.mock_location"
        private const val NOTIFICATION_ID = 4201
        private const val TAG = "DfMockService"

        private fun channel(ctx: Context) {
            val nm = ctx.getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL) == null) {
                nm.createNotificationChannel(NotificationChannel(CHANNEL, "Mock location", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while DevFriend publishes mock locations"
                    setShowBadge(false)
                })
            }
        }

        private fun build(ctx: Context, text: String): Notification {
            channel(ctx)
            val stop = PendingIntent.getService(
                ctx, 1, Intent(ctx, MockLocationService::class.java).setAction(ACTION_STOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let {
                PendingIntent.getActivity(ctx, 2, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            }
            return Notification.Builder(ctx, CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_devfriend)
                .setContentTitle("DevFriend mock location is on")
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText("$text\nOther apps can see that these locations are mock locations."))
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_SERVICE)
                .setContentIntent(launch)
                .addAction(Notification.Action.Builder(null, "Stop", stop).build())
                .build()
        }

        fun updateNotification(ctx: Context, text: String) {
            if (!MockEngine.serviceRunning) return
            try {
                ctx.getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, build(ctx, text))
            } catch (e: Exception) {
                Log.w(TAG, "notify failed", e)
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        MockEngine.init(this)
        // Always satisfy the startForeground contract first, then act on the intent.
        try {
            startForeground(NOTIFICATION_ID, build(this, "Starting…"), ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            MockEngine.serviceRunning = true
        } catch (e: Exception) {
            Log.w(TAG, "startForeground failed", e)
            MockEngine.exec({ MockEngine.stop() }) {}
            stopSelf()
            return START_NOT_STICKY
        }
        when (intent?.action) {
            ACTION_STOP -> MockEngine.exec({ MockEngine.stop() }) {}
            ACTION_RUN -> MockEngine.exec({ MockEngine.currentState() }) { r ->
                // A redelivered/late start with no active engine session must not linger.
                val st = r.getOrNull()?.get("state")
                if (st == "idle" || st == "interrupted") stopSelf()
            }
            else -> stopSelf() // never auto-resume (e.g. after process restart)
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        MockEngine.onServiceDestroyed()
        super.onDestroy()
    }
}
