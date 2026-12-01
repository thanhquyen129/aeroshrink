package com.tbapp.aeroshrink

import com.tbapp.aeroshrink.bridge.MediaEngineBridge
import com.tbapp.aeroshrink.bridge.MediaEngineHostApi
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var mediaEngineBridge: MediaEngineBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        mediaEngineBridge?.dispose()
        val bridge = MediaEngineBridge(
            applicationContext = applicationContext,
            binaryMessenger = flutterEngine.dartExecutor.binaryMessenger,
        )
        MediaEngineHostApi.setUp(flutterEngine.dartExecutor.binaryMessenger, bridge)
        bridge.start()
        mediaEngineBridge = bridge
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        mediaEngineBridge?.dispose()
        mediaEngineBridge = null
        MediaEngineHostApi.setUp(flutterEngine.dartExecutor.binaryMessenger, null)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
