package com.usekube.kubedesk.texture;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.graphics.PixelFormat;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.Image;
import android.media.ImageReader;
import android.media.projection.MediaProjection;
import android.media.projection.MediaProjectionManager;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.SystemClock;
import android.util.DisplayMetrics;
import android.util.Log;
import android.view.WindowManager;
import java.nio.ByteBuffer;

/** Consent-scoped screen capture. Stopping the service invalidates hosted sessions. */
public final class ScreenCaptureService extends Service {
    static { System.loadLibrary("kd_texture"); }
    private static volatile boolean active;
    private MediaProjection projection;
    private VirtualDisplay display;
    private ImageReader reader;
    private HandlerThread thread;
    private MediaProjection.Callback callback;
    private long lastFrame;
    private boolean loggedFrame;
    private static native void nativeProjection(int width, int height, boolean active);
    private static native boolean nativeFrame(ByteBuffer bytes, int width, int height, int stride);
    public static boolean isActive() { return active; }
    @Override public IBinder onBind(Intent intent) { return null; }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent == null || "stop".equals(intent.getAction())) { stopSelf(); return START_NOT_STICKY; }
        if (projection != null) return START_NOT_STICKY;
        NotificationManager notifications = (NotificationManager)getSystemService(NOTIFICATION_SERVICE);
        notifications.createNotificationChannel(new NotificationChannel("remote-control", getString(R.string.kd_host_channel), NotificationManager.IMPORTANCE_LOW));
        Intent stop = new Intent(this, ScreenCaptureService.class).setAction("stop");
        PendingIntent action = PendingIntent.getService(this, 0, stop, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        Notification notification = new Notification.Builder(this, "remote-control")
            .setContentTitle(getString(R.string.kd_host_active)).setContentText(getString(R.string.kd_host_notice))
            .setSmallIcon(R.drawable.ic_stat_kubedesk).setOngoing(true)
            .addAction(new Notification.Action.Builder(null, getString(R.string.kd_host_stop), action).build()).build();
        if (Build.VERSION.SDK_INT >= 29) startForeground(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION);
        else startForeground(1, notification);
        try { begin(intent); }
        catch (RuntimeException error) { Log.e("KdCapture", "Screen sharing failed", error); stopSelf(); }
        return START_NOT_STICKY;
    }
    @SuppressWarnings("deprecation")
    private void begin(Intent intent) {
        Intent consent = intent.getParcelableExtra("consent");
        if (consent == null) throw new IllegalArgumentException("Missing projection consent");
        projection = ((MediaProjectionManager)getSystemService(MEDIA_PROJECTION_SERVICE))
            .getMediaProjection(intent.getIntExtra("resultCode", 0), consent);
        if (projection == null) throw new IllegalStateException("Projection consent rejected");
        thread = new HandlerThread("phone-capture"); thread.start();
        Handler handler = new Handler(thread.getLooper());
        DisplayMetrics metrics = new DisplayMetrics();
        ((WindowManager)getSystemService(WINDOW_SERVICE)).getDefaultDisplay().getRealMetrics(metrics);
        float scale = Math.min(1f, 960f / Math.max(metrics.widthPixels, metrics.heightPixels));
        int width = Math.max(2, (int)(metrics.widthPixels * scale) / 2 * 2);
        int height = Math.max(2, (int)(metrics.heightPixels * scale) / 2 * 2);
        callback = new MediaProjection.Callback() {
            @Override public void onStop() { Log.i("KdCapture", "Projection consent ended"); active = false; nativeProjection(0, 0, false); stopSelf(); }
            @Override public void onCapturedContentResize(int w, int h) {
                if (Math.abs((double)w / h - (double)width / height) > 0.02) stopSelf();
            }
        };
        projection.registerCallback(callback, handler);
        reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3);
        reader.setOnImageAvailableListener(source -> {
            try (Image image = source.acquireLatestImage()) {
                if (image == null || !active) return;
                long now = SystemClock.elapsedRealtime();
                if (now - lastFrame < 66) return;
                lastFrame = now;
                Image.Plane plane = image.getPlanes()[0];
                if (plane.getPixelStride() == 4) {
                    boolean accepted = nativeFrame(plane.getBuffer(), image.getWidth(), image.getHeight(), plane.getRowStride());
                    if (!loggedFrame) {
                        Log.i("KdCapture", "First projection frame accepted=" + accepted + " width=" + image.getWidth()
                            + " height=" + image.getHeight() + " stride=" + plane.getRowStride()
                            + " bytes=" + plane.getBuffer().remaining());
                        loggedFrame = true;
                    }
                }
            } catch (IllegalStateException error) { Log.w("KdCapture", "Projection image unavailable", error); }
        }, handler);
        active = true; nativeProjection(width, height, true);
        display = projection.createVirtualDisplay("Phone screen", width, height, metrics.densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, reader.getSurface(), null, handler);
        Log.i("KdCapture", "Projection started " + width + "x" + height);
    }
    @Override public void onDestroy() {
        Log.i("KdCapture", "Projection service stopped");
        active = false; nativeProjection(0, 0, false);
        if (display != null) { display.release(); display = null; }
        if (reader != null) { reader.close(); reader = null; }
        if (projection != null) { projection.unregisterCallback(callback); projection.stop(); projection = null; }
        if (thread != null) { thread.quitSafely(); thread = null; }
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }
}
