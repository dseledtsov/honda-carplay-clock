package ru.hondaconnect.carplayclock;

import android.accessibilityservice.AccessibilityService;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.provider.Settings;
import android.util.Log;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

public final class ClockAccessibility extends AccessibilityService {
    private static final String TAG = "CarPlayClockBoot";
    private static final String DIAGNOSIS = "com.hsae.diagnosis";
    private static volatile ClockAccessibility instance;
    private final Handler main = new Handler(Looper.getMainLooper());
    private static final AtomicBoolean running = new AtomicBoolean(false);

    static void requestStart() {
        ClockAccessibility service = instance;
        if (service != null) service.startOnce();
    }

    @Override protected void onServiceConnected() {
        super.onServiceConnected();
        instance = this;
        startOnce();
    }

    @Override public void onAccessibilityEvent(AccessibilityEvent event) {}
    @Override public void onInterrupt() {}

    @Override public void onDestroy() {
        if (instance == this) instance = null;
        super.onDestroy();
    }

    private void startOnce() {
        Context storage = createDeviceProtectedStorageContext();
        File key = new File(storage.getFilesDir(), "root.key");
        if (!key.isFile() || !new File(storage.getFilesDir(), "enabled").isFile()) {
            return;
        }
        int boot = Settings.Global.getInt(getContentResolver(), "boot_count", -1);
        SharedPreferences state = storage.getSharedPreferences("boot", MODE_PRIVATE);
        if (boot >= 0 && state.getInt("completed", -2) == boot) return;
        if (!running.compareAndSet(false, true)) return;
        new Thread(() -> {
            boolean opened = false;
            try {
                String password = new String(Files.readAllBytes(key.toPath()),
                        StandardCharsets.UTF_8);
                if (password.isEmpty()) throw new IllegalStateException("Root credential missing");
                if (waitPort(23000)) {
                    try {
                        if (LocalAdb.start(password)) {
                            complete(state, boot, "existing ADB connection");
                            return;
                        }
                    } catch (IOException e) {
                        Log.w(TAG, "Existing ADB shell disconnected or refused startup");
                    }
                    Log.w(TAG, "Existing ADB shell did not confirm startup");
                    // In Device Mode a failed root command is not fixed by changing USB mode.
                    if (LocalAdb.available()) return;
                }

                // At most one engineering-menu attempt per actual Android boot.
                if (boot < 0 || state.getInt("attempted", -2) == boot) {
                    Log.w(TAG, "Automatic Device Mode attempt already used or boot count unavailable");
                    return;
                }
                state.edit().putInt("attempted", boot).commit();
                if (!openDiagnosis()) return;
                if (!waitClick("develop_grid", true, 6000)) return;
                if (!waitClick("device_btn", false, 5000)) return;
                opened = true;
                if (waitPort(8000) && LocalAdb.start(password)) {
                    complete(state, boot, "temporary Device Mode");
                } else {
                    Log.w(TAG, "Temporary Device Mode did not confirm startup");
                }
            } catch (Exception e) {
                // Never print shell output or credentials.
                Log.w(TAG, "Boot start failed: " + e.getClass().getSimpleName());
            } finally {
                if (opened) {
                    // Let other boot tasks that use local ADB finish as well.
                    SystemClock.sleep(15000);
                    if (waitClick("host_btn", false, 3000)) {
                        SystemClock.sleep(1000);
                        waitClick("return_btn", false, 2000);
                        SystemClock.sleep(700);
                        waitClick("return_btn", false, 2000);
                    } else {
                        Log.w(TAG, "Host button not visible; restore through the engineering menu");
                    }
                }
                running.set(false);
            }
        }, "clock-boot").start();
    }

    private void complete(SharedPreferences state, int boot, String route) {
        if (boot >= 0) state.edit().putInt("completed", boot).commit();
        Log.i(TAG, "Clock worker confirmed via " + route);
    }

    private static boolean waitPort(long duration) {
        long end = SystemClock.elapsedRealtime() + duration;
        do {
            if (LocalAdb.available()) return true;
            SystemClock.sleep(350);
        } while (SystemClock.elapsedRealtime() < end);
        return false;
    }

    private boolean openDiagnosis() throws InterruptedException {
        return onMain(() -> {
            Intent intent = new Intent("android.intent.action.develop");
            intent.setClassName(DIAGNOSIS, DIAGNOSIS + ".DiagnoseService");
            try {
                startService(intent);
                return true;
            } catch (RuntimeException e) {
                Log.w(TAG, "Diagnosis service unavailable");
                return false;
            }
        });
    }

    private interface MainAction { boolean run(); }

    private boolean onMain(MainAction action) throws InterruptedException {
        CountDownLatch latch = new CountDownLatch(1);
        AtomicBoolean result = new AtomicBoolean(false);
        main.post(() -> {
            try {
                result.set(action.run());
            } finally {
                latch.countDown();
            }
        });
        return latch.await(2, TimeUnit.SECONDS) && result.get();
    }

    private boolean waitClick(String id, boolean grid, long duration) {
        long end = SystemClock.elapsedRealtime() + duration;
        try {
            do {
                if (onMain(() -> {
                    ClockAccessibility service = instance;
                    return service != null && service.click(id, grid);
                })) return true;
                SystemClock.sleep(300);
            } while (SystemClock.elapsedRealtime() < end);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        return false;
    }

    private boolean click(String id, boolean grid) {
        AccessibilityNodeInfo root = getRootInActiveWindow();
        if (root == null || !DIAGNOSIS.contentEquals(root.getPackageName())) return false;
        try {
            List<AccessibilityNodeInfo> nodes =
                    root.findAccessibilityNodeInfosByViewId(DIAGNOSIS + ":id/" + id);
            if (nodes == null || nodes.isEmpty()) return false;
            AccessibilityNodeInfo node = nodes.get(0);
            if (grid) {
                // The verified Honda version places Device Mode at index 4.
                if (node.getChildCount() <= 4) return false;
                node = node.getChild(4);
                if (node == null || !isDeviceMode(node)) return false;
            }
            return node.isEnabled() && node.performAction(AccessibilityNodeInfo.ACTION_CLICK);
        } finally {
            root.recycle();
        }
    }

    private static boolean isDeviceMode(AccessibilityNodeInfo node) {
        CharSequence text = node.getText();
        if (text != null) {
            String label = text.toString().toLowerCase(Locale.ROOT).replace(" ", "");
            if (label.equals("devicemode") || label.equals("设备模式")
                    || label.equals("режимустройства")) return true;
        }
        for (int i = 0; i < node.getChildCount(); i++) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child != null && isDeviceMode(child)) return true;
        }
        return false;
    }
}
