package com.devcatstudios.devfriend.network.debug

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import android.os.Bundle
import android.util.Base64
import android.util.Log
import com.devcatstudios.devfriend.network.DfVpnService
import com.devcatstudios.devfriend.network.NetworkSession
import com.devcatstudios.devfriend.network.SimConfig

/**
 * DEBUG BUILDS ONLY (src/debug): drives the Network Lab engine without the Flutter UI for emulator verification.
 *
 *   adb shell am start -n com.devcatstudios.devfriend/.network.debug.NetDebugActivity --es action start --es b64 <base64 json>
 *   adb shell am start -n com.devcatstudios.devfriend/.network.debug.NetDebugActivity --es action update --es b64 <...>
 *   adb shell am start -n com.devcatstudios.devfriend/.network.debug.NetDebugActivity --es action stop
 *   adb shell am start -n com.devcatstudios.devfriend/.network.debug.NetDebugActivity --es action state
 *
 * Results are logged under the tag DfNetDebug. The JSON is the NetworkSimConfig.toMap shape.
 * Not part of release builds (no manifest entry, no class).
 */
class NetDebugActivity : Activity() {
    private var pendingConfig: SimConfig? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val action = intent.getStringExtra("action") ?: "state"
        try {
            when (action) {
                "start", "update" -> {
                    val json = intent.getStringExtra("json")
                        ?: intent.getStringExtra("b64")?.let { String(Base64.decode(it, Base64.DEFAULT)) }
                        ?: throw IllegalArgumentException("json or b64 extra required")
                    val cfg = SimConfig.fromJson(json)
                    if (action == "update") {
                        DfVpnService.update(cfg) { c, m -> done("update", c, m) }
                    } else {
                        val consent = VpnService.prepare(this)
                        if (consent != null) {
                            pendingConfig = cfg
                            Log.i(TAG, "requesting VPN consent")
                            startActivityForResult(consent, 1)
                        } else {
                            DfVpnService.start(this, cfg) { c, m -> done("start", c, m) }
                        }
                    }
                }
                "stop" -> DfVpnService.stop(this) { c, m -> done("stop", c, m) }
                else -> done("state", null, null)
            }
        } catch (e: Exception) {
            done(action, "DEBUG_ERROR", e.message)
        }
    }

    @Deprecated("Debug hook only")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val cfg = pendingConfig ?: return finish()
        if (resultCode != RESULT_OK) return done("start", "VPN_CONSENT_DENIED", "consent dialog result $resultCode")
        DfVpnService.start(this, cfg) { c, m -> done("start", c, m) }
    }

    private fun done(action: String, code: String?, msg: String?) {
        Log.i(TAG, "$action -> ${code ?: "OK"} ${msg ?: ""}")
        Log.i(TAG, "state ${NetworkSession.snapshot()}")
        finish()
    }

    companion object {
        private const val TAG = "DfNetDebug"
    }
}
