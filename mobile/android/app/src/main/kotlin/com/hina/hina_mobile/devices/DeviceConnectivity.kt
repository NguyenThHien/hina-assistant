package com.hina.hina_mobile.devices

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class DeviceConnectivity(context: Context, messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val main = Handler(Looper.getMainLooper())
    private val method = MethodChannel(messenger, "hina/connectivity")
    private val events = EventChannel(messenger, "hina/connectivity_changes")
    private var sink: EventChannel.EventSink? = null
    private var watching = false
    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) { publish() }
        override fun onLost(network: Network) { publish() }
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) { publish() }
    }

    // Không coi Wi-Fi chỉ có mạng nội bộ là đã có Internet.
    private fun connected(): Boolean {
        if (Build.VERSION.SDK_INT < 23) return manager.activeNetworkInfo?.isConnected == true
        val capabilities = manager.getNetworkCapabilities(manager.activeNetwork) ?: return false
        return capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    }

    // Flutter nhận thông báo trên main thread, không phát lại dữ liệu đã thu.
    private fun publish() { main.post { sink?.success(connected()) } }

    init {
        method.setMethodCallHandler { call, result ->
            if (call.method == "check") result.success(connected()) else result.notImplemented()
        }
        events.setStreamHandler(this)
    }

    // Chỉ đăng ký một callback trong vòng đời bộ điều phối App.
    override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink) {
        sink = eventSink
        if (!watching) {
            if (Build.VERSION.SDK_INT >= 24) manager.registerDefaultNetworkCallback(callback)
            else manager.registerNetworkCallback(NetworkRequest.Builder().build(), callback)
            watching = true
        }
        publish()
    }

    // Thu hồi callback khi App hoặc Flutter engine ngừng dùng dịch vụ.
    override fun onCancel(arguments: Any?) {
        sink = null
        if (watching) manager.unregisterNetworkCallback(callback)
        watching = false
    }

    fun close() { onCancel(null); events.setStreamHandler(null); method.setMethodCallHandler(null) }
}
