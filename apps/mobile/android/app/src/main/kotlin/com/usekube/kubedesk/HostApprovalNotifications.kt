package com.usekube.kubedesk

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import com.usekube.kubedesk.texture.R as TextureResources
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class HostApprovalNotifications(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "kubedesk/host_approval_notifications")
    private val notifications = activity.getSystemService(NotificationManager::class.java)
    private val openActionPrefix = "${activity.packageName}.OPEN_HOST_APPROVAL."
    private var openedRequest: String? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    val id = call.argument<String>("id")
                    val name = call.argument<String>("name")
                    val expiresAt = call.argument<Number>("expiresAtMs")
                    if (id != null && name != null && expiresAt != null) {
                        show(id, name, expiresAt.toLong())
                    }
                    result.success(null)
                }
                "cancel" -> {
                    (call.arguments as? String)?.let { notifications.cancel(it, NOTIFICATION_ID) }
                    result.success(null)
                }
                "takeOpenedRequest" -> {
                    val id = openedRequest
                    openedRequest = null
                    result.success(id)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun show(id: String, name: String, expiresAt: Long) {
        if (Build.VERSION.SDK_INT >= 33 &&
            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        if (!notifications.areNotificationsEnabled()) return
        val remaining = expiresAt - System.currentTimeMillis()
        if (remaining <= 0) return

        notifications.createNotificationChannel(NotificationChannel(
            CHANNEL_ID,
            activity.getString(R.string.host_approval_channel),
            NotificationManager.IMPORTANCE_HIGH,
        ))
        val open = Intent(activity, MainActivity::class.java)
            .setAction(openActionPrefix + id)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val tap = PendingIntent.getActivity(activity, 0, open, PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(activity, CHANNEL_ID)
            .setContentTitle(activity.getString(R.string.host_approval_title))
            .setContentText(name)
            .setSmallIcon(TextureResources.drawable.ic_stat_kubedesk)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .setTimeoutAfter(remaining)
            .setContentIntent(tap)
            .build()
        try {
            notifications.notify(id, NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
            // Notification permission may be revoked between the check and posting.
        }
    }

    fun open(intent: Intent?) {
        val action = intent?.action ?: return
        if (!action.startsWith(openActionPrefix)) return
        openedRequest = action.removePrefix(openActionPrefix)
        channel.invokeMethod("opened", null)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    private companion object {
        const val CHANNEL_ID = "host-approval"
        const val NOTIFICATION_ID = 2
    }
}
