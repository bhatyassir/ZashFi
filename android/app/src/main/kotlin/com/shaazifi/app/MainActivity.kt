package com.shaazifi.app

import android.content.ComponentName
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Bundle
import android.service.quicksettings.TileService
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address

/**
 * Hosts the Flutter app. FlutterFragmentActivity is needed for the fingerprint / PIN prompt
 * (local_auth). The "com.shaazifi.app/native" channel carries the few things Flutter cannot do
 * by itself; every call is safe to fail on the Dart side.
 */
class MainActivity : FlutterFragmentActivity() {
    private var secureHolds = 0
    private var pendingAction: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        takeExtra(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        takeExtra(intent)
    }

    private fun takeExtra(intent: Intent?) {
        val value = intent?.getStringExtra(QUICK_ACTION) ?: return
        pendingAction = value
        intent.removeExtra(QUICK_ACTION)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    // Screens with a password or QR code hold FLAG_SECURE; released when the last one closes.
                    secureHolds = (secureHolds + if (call.arguments == true) 1 else -1).coerceAtLeast(0)
                    if (secureHolds > 0) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(null)
                }
                "gatewayAddress" -> result.success(gatewayAddress())
                "takeLaunchAction" -> {
                    val action = pendingAction
                    pendingAction = null
                    result.success(action?.let { mapOf(QUICK_ACTION to it) })
                }
                "openUrl" -> result.success(openUrl(call.arguments as? String))
                "refreshTiles" -> {
                    refreshTiles()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** The default gateway of the active network (usually the router), or null. */
    private fun gatewayAddress(): String? = runCatching {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return null
        val props = cm.getLinkProperties(cm.activeNetwork) ?: return null
        props.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress
    }.getOrNull()

    private fun openUrl(url: String?): Boolean {
        val uri = url?.let { Uri.parse(it) } ?: return false
        if (uri.scheme != "https" && uri.scheme != "http") return false
        return runCatching {
            startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        }.getOrDefault(false)
    }

    private fun refreshTiles() {
        for (cls in listOf(AdGuardPauseTileService::class.java, GuestWifiTileService::class.java)) {
            runCatching { TileService.requestListeningState(this, ComponentName(this, cls)) }
        }
    }

    companion object {
        const val CHANNEL = "com.shaazifi.app/native"
        const val QUICK_ACTION = "com.shaazifi.app.QUICK_ACTION"
    }
}
