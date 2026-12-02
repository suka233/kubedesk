package com.usekube.kubedesk.texture;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.GestureDescription;
import android.content.Intent;
import android.graphics.Path;
import android.graphics.Rect;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.WindowManager;

/** System-authorized gestures and focused-field text for the phone host. */
public final class InputService extends AccessibilityService {
    static { System.loadLibrary("kd_texture"); }
    private static volatile InputService instance;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private Path path;
    private float x, y;
    private long pressedAt;
    private static native void nativeSetEnabled(boolean enabled);

    public static boolean isConnected() { return instance != null; }
    @Override protected void onServiceConnected() { instance = this; nativeSetEnabled(true); }
    @Override public void onAccessibilityEvent(AccessibilityEvent event) { }
    @Override public void onInterrupt() { path = null; }
    @Override public boolean onUnbind(Intent intent) { disconnect(); return super.onUnbind(intent); }
    @Override public void onDestroy() { disconnect(); super.onDestroy(); }
    private void disconnect() { path = null; instance = null; nativeSetEnabled(false); }

    public static boolean inject(int kind, double a, double b, String text) {
        InputService service = instance;
        if (service == null) return false;
        if (Looper.myLooper() == Looper.getMainLooper()) return service.input(kind, a, b, text);
        return service.handler.post(() -> { if (instance == service) service.input(kind, a, b, text); });
    }
    @SuppressWarnings("deprecation")
    private Rect bounds() {
        WindowManager manager = (WindowManager)getSystemService(WINDOW_SERVICE);
        if (Build.VERSION.SDK_INT >= 30) return manager.getMaximumWindowMetrics().getBounds();
        android.util.DisplayMetrics metrics = new android.util.DisplayMetrics();
        manager.getDefaultDisplay().getRealMetrics(metrics);
        return new Rect(0, 0, metrics.widthPixels, metrics.heightPixels);
    }
    private boolean gesture(Path gesture, long duration) {
        return dispatchGesture(new GestureDescription.Builder()
            .addStroke(new GestureDescription.StrokeDescription(gesture, 0, Math.max(1, Math.min(10000, duration))))
            .build(), null, handler);
    }
    private boolean input(int kind, double a, double b, String text) {
        Rect screen = bounds();
        switch (kind) {
            case 0:
                x = (float)Math.max(0, Math.min(screen.width() - 1, a * screen.width()));
                y = (float)Math.max(0, Math.min(screen.height() - 1, b * screen.height()));
                if (path != null) path.lineTo(x, y);
                return true;
            case 1:
                if (b != 0) { path = new Path(); path.moveTo(x, y); pressedAt = SystemClock.uptimeMillis(); return true; }
                if (path == null) return true;
                Path completed = path; path = null;
                return gesture(completed, a == 1 ? 550 : SystemClock.uptimeMillis() - pressedAt);
            case 2:
                Path scroll = new Path();
                float cx = screen.width() / 2f, cy = screen.height() / 2f;
                scroll.moveTo(cx, cy);
                scroll.lineTo((float)Math.max(1, Math.min(screen.width() - 1, cx - a * screen.width())),
                              (float)Math.max(1, Math.min(screen.height() - 1, cy + b * screen.height())));
                return gesture(scroll, 180);
            case 3:
                if (b != 0) return true;
                if ((int)a == 0x70029) return performGlobalAction(GLOBAL_ACTION_BACK);
                if ((int)a == 0x70028) {
                    AccessibilityNodeInfo node = focused();
                    return node != null && Build.VERSION.SDK_INT >= 30 && node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.getId());
                }
                return edit("", true);
            case 4: return edit(text, false);
            case 5: path = null; return true;
            default: return false;
        }
    }
    private AccessibilityNodeInfo focused() {
        AccessibilityNodeInfo root = getRootInActiveWindow();
        return root == null ? null : root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT);
    }
    private boolean edit(String text, boolean backspace) {
        AccessibilityNodeInfo node = focused();
        if (node == null || !node.isEditable()) return false;
        String current = node.isShowingHintText() || node.getText() == null ? "" : node.getText().toString();
        int start = Math.max(0, Math.min(current.length(), node.getTextSelectionStart()));
        int end = Math.max(start, Math.min(current.length(), node.getTextSelectionEnd()));
        if (node.getTextSelectionStart() < 0) start = end = current.length();
        if (backspace && start == end && start > 0) start = current.offsetByCodePoints(start, -1);
        String replacement = current.substring(0, start) + text + current.substring(end);
        Bundle value = new Bundle(); value.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, replacement);
        if (!node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, value)) return false;
        Bundle selection = new Bundle();
        selection.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, start + text.length());
        selection.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, start + text.length());
        node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selection);
        return true;
    }
}
