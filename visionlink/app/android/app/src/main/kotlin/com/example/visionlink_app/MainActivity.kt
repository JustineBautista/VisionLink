package com.example.visionlink_app

import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var hands: HandTracker? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val tracker = HandTracker(applicationContext)
        hands = tracker
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "visionlink/hands")
            .setMethodCallHandler(tracker)
        // Small phone-settings shortcuts the app needs.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "visionlink/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openLocationSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "openWifiPanel" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                // Android 10+: apps may not switch Wi-Fi on, so show the
                                // small Wi-Fi panel with its switch.
                                startActivity(Intent(Settings.Panel.ACTION_WIFI))
                            } else {
                                @Suppress("DEPRECATION")
                                (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                                    .isWifiEnabled = true
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            try {
                                startActivity(Intent(Settings.ACTION_WIFI_SETTINGS))
                                result.success(true)
                            } catch (e2: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        hands?.dispose()
        hands = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
