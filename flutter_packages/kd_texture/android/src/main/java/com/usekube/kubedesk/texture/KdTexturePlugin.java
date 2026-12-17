package com.usekube.kubedesk.texture;

import android.Manifest;
import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.net.Uri;
import android.media.projection.MediaProjectionConfig;
import android.media.projection.MediaProjectionManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.view.Surface;
import android.view.Display;
import android.view.Window;
import android.view.WindowManager;
import androidx.annotation.NonNull;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.ConcurrentHashMap;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.PluginRegistry;
import io.flutter.view.TextureRegistry;

/** One engine's surface textures and main-thread core executor. */
public final class KdTexturePlugin implements FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware,
        PluginRegistry.ActivityResultListener, PluginRegistry.RequestPermissionsResultListener {
    static { System.loadLibrary("kd_texture"); }
    private TextureRegistry registry;
    private MethodChannel channel;
    private String dataDirectory;
    private Context context;
    private ActivityPluginBinding activityBinding;
    private MethodChannel.Result consentResult;
    private MethodChannel.Result microphoneResult;
    private static final int CAPTURE_REQUEST = 64221, NOTIFICATION_REQUEST = 64222, MICROPHONE_REQUEST = 64223;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Map<Long, TextureRegistry.SurfaceTextureEntry> entries = new ConcurrentHashMap<>();
    private boolean running;
    private boolean lowLatencyPresentation;
    private boolean keepScreenAwake;
    private Window presentationWindow;
    private float previousRefreshRate;
    private boolean previousKeepScreenAwake;
    private final AtomicLong consumed = new AtomicLong();
    private final Runnable pump = new Runnable() {
        @Override public void run() {
            if (!running) return;
            nativePoll();
            handler.postDelayed(this, 8);
        }
    };
    private native boolean nativeInitialize(Context context);
    private native void nativePoll();
    private native void nativeShutdown();
    private native void nativeCreate(long id, Surface surface);
    private native Map<String, Object> nativeDiagnostics();
    private native int nativeHostPort();
    @Override public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        registry = binding.getTextureRegistry();
        context = binding.getApplicationContext();
        dataDirectory = binding.getApplicationContext().getFilesDir().getAbsolutePath();
        channel = new MethodChannel(binding.getBinaryMessenger(), "kubedesk/texture");
        channel.setMethodCallHandler(this);
    }
    @SuppressWarnings("deprecation")
    public long registerTexture() {
        TextureRegistry.SurfaceTextureEntry entry = registry.createSurfaceTexture();
        entry.setOnFrameConsumedListener(() -> consumed.incrementAndGet());
        entries.put(entry.id(), entry);
        Surface surface = new Surface(entry.surfaceTexture());
        nativeCreate(entry.id(), surface);
        surface.release();
        return entry.id();
    }
    public void unregisterTexture(long id) {
        TextureRegistry.SurfaceTextureEntry entry = entries.remove(id);
        if (entry != null) entry.release();
    }

    @SuppressWarnings("deprecation")
    public Surface newVideoSurface(long id) {
        TextureRegistry.SurfaceTextureEntry entry = entries.get(id);
        return entry == null ? null : new Surface(entry.surfaceTexture());
    }

    // Called on a codec worker by JNI. Pairs contain a component and a marker
    // for Android's low-latency capability.
    public String[] hardwareDecoders(String mime, int width, int height) {
        ArrayList<String> lowLatency = new ArrayList<>();
        ArrayList<String> ordinary = new ArrayList<>();
        for (MediaCodecInfo info : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) {
            if (info.isEncoder()) continue;
            String name = info.getName().toLowerCase(Locale.ROOT);
            boolean hardware = Build.VERSION.SDK_INT >= 29
                    ? info.isHardwareAccelerated()
                    : name.startsWith("omx.") && !name.startsWith("omx.google.")
                        && !name.startsWith("omx.ffmpeg.") && !name.startsWith("omx.pv.");
            if (!hardware) continue;
            for (String type : info.getSupportedTypes()) {
                if (!mime.equalsIgnoreCase(type)) continue;
                MediaCodecInfo.CodecCapabilities capabilities = info.getCapabilitiesForType(type);
                if (!capabilities.getVideoCapabilities().isSizeSupported(width, height)) break;
                boolean supported = Build.VERSION.SDK_INT >= 30
                        && capabilities.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency);
                ArrayList<String> destination = supported ? lowLatency : ordinary;
                destination.add(info.getName());
                destination.add(supported ? "1" : "");
                break;
            }
        }
        lowLatency.addAll(ordinary);
        return lowLatency.toArray(new String[0]);
    }

    @SuppressWarnings("deprecation")
    private static float preferredRefreshRate(Activity activity) {
        Display display = Build.VERSION.SDK_INT >= 30
                ? activity.getDisplay() : activity.getWindowManager().getDefaultDisplay();
        if (display == null) return 60;
        Display.Mode current = display.getMode();
        float rate = current.getRefreshRate();
        for (Display.Mode mode : display.getSupportedModes()) {
            if (mode.getPhysicalWidth() == current.getPhysicalWidth()
                    && mode.getPhysicalHeight() == current.getPhysicalHeight()) {
                rate = Math.max(rate, mode.getRefreshRate());
            }
        }
        return Math.min(rate, 120);
    }

    private void restorePresentation() {
        if (presentationWindow == null) return;
        setPresentationWindow(presentationWindow, previousRefreshRate, previousKeepScreenAwake);
        presentationWindow = null;
    }

    private static void setPresentationWindow(Window window, float rate, boolean keepAwake) {
        WindowManager.LayoutParams attributes = window.getAttributes();
        if (attributes.preferredRefreshRate != rate) {
            attributes.preferredRefreshRate = rate;
            window.setAttributes(attributes);
        }
        if (keepAwake) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }

    private double applyPresentation() {
        if (activityBinding == null) return 0;
        Activity activity = activityBinding.getActivity();
        float rate = preferredRefreshRate(activity);
        if (!lowLatencyPresentation && !keepScreenAwake) {
            restorePresentation();
            return rate;
        }
        if (presentationWindow == null) {
            presentationWindow = activity.getWindow();
            WindowManager.LayoutParams attributes = presentationWindow.getAttributes();
            previousRefreshRate = attributes.preferredRefreshRate;
            previousKeepScreenAwake =
                    (attributes.flags & WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) != 0;
        }
        setPresentationWindow(presentationWindow, lowLatencyPresentation ? rate : previousRefreshRate,
                              keepScreenAwake || previousKeepScreenAwake);
        return rate;
    }
    @Override public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        switch (call.method) {
            case "initialize":
                if (!running) {
                    if (!nativeInitialize(context)) { result.error("native_abi", "Native core initialization failed", null); return; }
                    running = true;
                    handler.post(pump);
                }
                result.success("libkd_flutter.so"); break;
            case "dataDirectory": result.success(dataDirectory); break;
            case "mobilePresentation":
                lowLatencyPresentation = Boolean.TRUE.equals(call.argument("lowLatency"));
                keepScreenAwake = Boolean.TRUE.equals(call.argument("keepAwake"));
                result.success(applyPresentation()); break;
            case "permissions":
                Map<String, Boolean> permissions = new HashMap<>();
                permissions.put("applicable", true);
                permissions.put("screenRecording", ScreenCaptureService.isActive());
                permissions.put("accessibility", InputService.isConnected());
                result.success(permissions); break;
            case "openSettings":
                if ("screenRecording".equals(call.arguments)) requestCapture(result);
                else if ("accessibility".equals(call.arguments)) {
                    context.startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                    result.success(null);
                } else if ("microphone".equals(call.arguments)) {
                    context.startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", context.getPackageName(), null))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                    result.success(null);
                } else result.error("unsupported", "Unknown phone permission", null);
                break;
            case "requestMicrophone":
                requestMicrophone(result);
                break;
            case "stopProjection":
                context.stopService(new Intent(context, ScreenCaptureService.class));
                result.success(null); break;
            case "diagnostics":
                Map<String, Object> diagnostics = nativeDiagnostics();
                diagnostics.put("textures", entries.size());
                diagnostics.put("consumed", consumed.get());
                diagnostics.put("dartPixelBytes", 0);
                diagnostics.put("listenPort", nativeHostPort());
                result.success(diagnostics); break;
            default: result.notImplemented();
        }
    }
    @Override public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        context.stopService(new Intent(context, ScreenCaptureService.class));
        running = false;
        handler.removeCallbacks(pump);
        nativeShutdown();
        restorePresentation();
        for (TextureRegistry.SurfaceTextureEntry entry : entries.values()) entry.release();
        entries.clear();
        channel.setMethodCallHandler(null);
    }
    private void requestCapture(MethodChannel.Result result) {
        if (ScreenCaptureService.isActive()) { result.success(null); return; }
        if (activityBinding == null) { result.error("unavailable", "Open the app before sharing", null); return; }
        if (consentResult != null) { result.error("busy", "A permission request is already open", null); return; }
        consentResult = result;
        Activity activity = activityBinding.getActivity();
        if (Build.VERSION.SDK_INT >= 33 && activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            activity.requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, NOTIFICATION_REQUEST);
        } else captureIntent();
    }
    private void requestMicrophone(MethodChannel.Result result) {
        if (VoiceAudio.hasPermission(context)) { result.success(true); return; }
        if (activityBinding == null) { result.error("unavailable", "Open the app before requesting the microphone", null); return; }
        if (microphoneResult != null) { result.error("busy", "The microphone request is already open", null); return; }
        microphoneResult = result;
        activityBinding.getActivity().requestPermissions(
                new String[]{Manifest.permission.RECORD_AUDIO}, MICROPHONE_REQUEST);
    }
    private void captureIntent() {
        if (activityBinding == null) { finishConsent("unavailable", "The app is no longer open"); return; }
        Activity activity = activityBinding.getActivity();
        MediaProjectionManager manager = (MediaProjectionManager)activity.getSystemService(Context.MEDIA_PROJECTION_SERVICE);
        Intent intent = Build.VERSION.SDK_INT >= 34
            ? manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            : manager.createScreenCaptureIntent();
        activity.startActivityForResult(intent, CAPTURE_REQUEST);
    }
    private void finishConsent(String code, String message) {
        MethodChannel.Result result = consentResult; consentResult = null;
        if (result == null) return;
        if (code == null) result.success(null); else result.error(code, message, null);
    }
    @Override public boolean onActivityResult(int requestCode, int resultCode, Intent data) {
        if (requestCode != CAPTURE_REQUEST || consentResult == null) return false;
        if (resultCode != Activity.RESULT_OK || data == null) {
            finishConsent("permission_denied", "Screen sharing was not authorized"); return true;
        }
        context.startForegroundService(new Intent(context, ScreenCaptureService.class)
            .putExtra("consent", data).putExtra("resultCode", resultCode));
        waitForProjection(0);
        return true;
    }
    private void waitForProjection(int tries) {
        handler.postDelayed(() -> {
            if (consentResult == null) return;
            if (ScreenCaptureService.isActive()) finishConsent(null, null);
            else if (tries >= 24) finishConsent("unavailable", "Screen capture did not start");
            else waitForProjection(tries + 1);
        }, 200);
    }
    @Override public boolean onRequestPermissionsResult(int code, String[] permissions, int[] grants) {
        if (code == MICROPHONE_REQUEST && microphoneResult != null) {
            MethodChannel.Result result = microphoneResult;
            microphoneResult = null;
            result.success(VoiceAudio.hasPermission(context));
            return true;
        }
        if (code != NOTIFICATION_REQUEST || consentResult == null) return false;
        if (grants.length > 0 && grants[0] == PackageManager.PERMISSION_GRANTED) captureIntent();
        else finishConsent("permission_denied", "A visible sharing notification is required");
        return true;
    }
    @Override public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
        activityBinding = binding; binding.addActivityResultListener(this); binding.addRequestPermissionsResultListener(this);
        applyPresentation();
    }
    private void detachActivity() {
        restorePresentation();
        if (activityBinding != null) { activityBinding.removeActivityResultListener(this); activityBinding.removeRequestPermissionsResultListener(this); }
        activityBinding = null;
    }
    @Override public void onDetachedFromActivityForConfigChanges() { detachActivity(); }
    @Override public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) { onAttachedToActivity(binding); }
    @Override public void onDetachedFromActivity() {
        detachActivity();
        finishConsent("unavailable", "The app was closed");
        if (microphoneResult != null) {
            microphoneResult.error("unavailable", "The app was closed", null);
            microphoneResult = null;
        }
    }
}
