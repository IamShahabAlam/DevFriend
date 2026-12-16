package com.example.devfriend

import com.example.devfriend.bridge.AuthBrowserBridge
import com.example.devfriend.device.DeviceBridge
import com.example.devfriend.inspector.InspectorBridge
import com.example.devfriend.location.LocationBridge
import com.example.devfriend.network.NetworkBridge
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Registers one bridge per native module. Each bridge is a FlutterPlugin + ActivityAware so it can
 * receive activity results (VPN consent, MediaProjection consent) and survives engine re-attachment.
 * Native services (VPN, mock location, overlay) are independent of this activity's lifetime.
 */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(DeviceBridge())
        flutterEngine.plugins.add(NetworkBridge())
        flutterEngine.plugins.add(LocationBridge())
        flutterEngine.plugins.add(InspectorBridge())
        flutterEngine.plugins.add(AuthBrowserBridge())
    }
}
