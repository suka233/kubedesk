package com.usekube.kubedesk

import android.content.Intent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var hostApprovals: HostApprovalNotifications? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        hostApprovals = HostApprovalNotifications(this, flutterEngine.dartExecutor.binaryMessenger)
            .also { it.open(intent) }
        // Keeps the screen on while a cast is received or a second screen is shown.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kubedesk/screen_awake")
            .setMethodCallHandler { call, result ->
                if (call.method != "set") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                if (call.argument<Boolean>("on") == true) window.addFlags(flag) else window.clearFlags(flag)
                result.success(null)
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        hostApprovals?.open(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        hostApprovals?.dispose()
        hostApprovals = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
