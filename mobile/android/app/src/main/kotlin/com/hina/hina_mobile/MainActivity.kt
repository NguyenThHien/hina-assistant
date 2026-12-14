package com.hina.hina_mobile

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import com.hina.hina_mobile.devices.DeviceConnectivity

class MainActivity : FlutterActivity() {
    private var connectivity: DeviceConnectivity? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        connectivity = DeviceConnectivity(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onDestroy() {
        connectivity?.close()
        connectivity = null
        super.onDestroy()
    }
}
