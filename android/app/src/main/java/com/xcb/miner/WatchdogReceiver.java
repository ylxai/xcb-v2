package com.xcb.miner;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Build;

/**
 * Alarm periodik (anti-kill): kalau service mining mati padahal user masih
 * ingin menambang (mis. proses dibunuh sistem/OEM), service dihidupkan lagi
 * dari konfigurasi tersimpan. Alarm dijadwalkan ulang tiap tick.
 */
public class WatchdogReceiver extends BroadcastReceiver {
    public static final String ACTION_TICK = "com.xcb.miner.WATCHDOG";
    public static final long INTERVAL_MS = 10L * 60 * 1000;

    @Override
    public void onReceive(Context context, Intent intent) {
        if (MinerConfig.miningDesired(context)
                && MinerConfig.setupDone(context)
                && !MinerConfig.wallet(context).isEmpty()
                && !MinerService.isRunning()) {
            Intent service = MinerService.buildStartIntent(
                    context,
                    MinerConfig.pool(context),
                    MinerConfig.wallet(context),
                    MinerConfig.worker(context),
                    MinerConfig.threads(context));
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(service);
            else context.startService(service);
        }
        if (MinerConfig.miningDesired(context)) schedule(context);
        StatusWriter.write(context);
    }

    public static void schedule(Context context) {
        AlarmManager am = (AlarmManager) context.getSystemService(Context.ALARM_SERVICE);
        if (am == null) return;
        long at = System.currentTimeMillis() + INTERVAL_MS;
        PendingIntent pi = pending(context);
        // setAndAllowWhileIdle tetap ditembakkan saat Doze (minSdk 24).
        am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi);
    }

    public static void cancel(Context context) {
        AlarmManager am = (AlarmManager) context.getSystemService(Context.ALARM_SERVICE);
        if (am != null) am.cancel(pending(context));
    }

    private static PendingIntent pending(Context context) {
        Intent i = new Intent(context, WatchdogReceiver.class).setAction(ACTION_TICK);
        return PendingIntent.getBroadcast(context, 2, i,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }
}
