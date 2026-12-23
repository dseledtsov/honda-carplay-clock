package ru.hondaconnect.carplayclock;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.ComponentName;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.SystemClock;
import android.provider.Settings;
import android.util.Log;

import java.io.File;
import java.util.Objects;

/** Repairs only this application's accessibility registration during boot. */
public final class BootGuard extends Service {
    private static final String TAG = "CarPlayClockBoot";
    private static final String CHANNEL = "clock-startup";
    private static final String SERVICES = Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private long deadline;

    static boolean enabled(Context context) {
        File files = context.createDeviceProtectedStorageContext().getFilesDir();
        return new File(files, "enabled").isFile() && new File(files, "root.key").isFile();
    }

    static boolean ensureAccessibility(Context context) {
        if (!enabled(context)) return false;
        ComponentName own = new ComponentName(context, ClockAccessibility.class);
        ContentResolver resolver = context.getContentResolver();
        try {
            for (int attempt = 0; attempt < 3; attempt++) {
                String original = Settings.Secure.getString(resolver, SERVICES);
                String list = original == null ? "" : original;
                for (String item : list.split(":")) {
                    if (own.equals(ComponentName.unflattenFromString(item))) {
                        return true;
                    }
                }
                // Retry a concurrent settings change before appending our own entry.
                if (!Objects.equals(original, Settings.Secure.getString(resolver, SERVICES))) {
                    continue;
                }
                String updated = list.isEmpty() ? own.flattenToString()
                        : list + ":" + own.flattenToString();
                if (Settings.Secure.putString(resolver, SERVICES, updated)) {
                    Settings.Secure.putInt(resolver, Settings.Secure.ACCESSIBILITY_ENABLED, 1);
                    Log.i(TAG, "Own accessibility registration restored");
                    return true;
                }
                return false;
            }
        } catch (SecurityException denied) {
            Log.w(TAG, "Accessibility registration permission unavailable");
        }
        return false;
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        NotificationManager manager = getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel(
                CHANNEL, "CarPlay Clock", NotificationManager.IMPORTANCE_MIN));
        Notification notification = new Notification.Builder(this, CHANNEL)
                .setContentTitle("CarPlay Clock")
                .setContentText("Starting audio correction")
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setOngoing(true)
                .build();
        startForeground(1, notification);
        handler.removeCallbacksAndMessages(null);
        deadline = SystemClock.elapsedRealtime() + 90000;
        handler.post(check);
        return START_NOT_STICKY;
    }

    private final Runnable check = new Runnable() {
        @Override public void run() {
            if (!enabled(BootGuard.this) || SystemClock.elapsedRealtime() >= deadline) {
                stopSelf();
                return;
            }
            ensureAccessibility(BootGuard.this);
            ClockAccessibility.requestStart();
            int boot = Settings.Global.getInt(getContentResolver(), "boot_count", -1);
            int completed = createDeviceProtectedStorageContext()
                    .getSharedPreferences("boot", MODE_PRIVATE).getInt("completed", -2);
            if (boot >= 0 && completed == boot) {
                stopSelf();
                return;
            }
            handler.postDelayed(this, 1000);
        }
    };

    @Override public IBinder onBind(Intent intent) {
        return null;
    }

    @Override public void onDestroy() {
        handler.removeCallbacksAndMessages(null);
        super.onDestroy();
    }
}
