package com.devcatstudios.devfriend.inspector

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle

/**
 * Transparent trampoline so the floating toolbox can ask for screen-capture consent without switching
 * back to DevFriend. Shows only the system consent dialog and forwards the result to [OverlayService].
 */
class CaptureConsentActivity : Activity() {
    companion object {
        private const val REQ = 0x1D5D

        /** Full-screen capture is required to sample any app; on Android 14+ request the whole display. */
        fun consentIntent(mpm: MediaProjectionManager): Intent =
            if (Build.VERSION.SDK_INT >= 34) {
                mpm.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            } else {
                mpm.createScreenCaptureIntent()
            }

        fun launch(ctx: Context) {
            ctx.startActivity(
                Intent(ctx, CaptureConsentActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS)
            )
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return // result will still be delivered after recreation
        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        if (mpm == null || !OverlayService.isRunning) {
            finish()
            return
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(consentIntent(mpm), REQ)
        } catch (e: Exception) {
            InspectorState.update(InspectorState.state, error = "CAPTURE_UNAVAILABLE")
            finish()
        }
    }

    @Deprecated("Platform Activity result API")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ) {
            if (resultCode == RESULT_OK && data != null && OverlayService.isRunning) {
                OverlayService.deliverConsent(this, resultCode, data)
            } else if (OverlayService.isRunning) {
                OverlayService.consentDenied(this)
            }
        }
        finish()
    }
}
