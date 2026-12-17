package com.usekube.kubedesk

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var hostApprovals: HostApprovalNotifications? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        hostApprovals = HostApprovalNotifications(this, flutterEngine.dartExecutor.binaryMessenger)
            .also { it.open(intent) }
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
