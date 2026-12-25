package com.xcb.miner;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Build;

/**
 * Mulai mining setelah reboot hanya jika toggle autostart menyala; setelah
 * APK di-update, lanjutkan mining bila sebelumnya memang sedang diminta jalan.
 */
public class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || intent.getAction() == null) return;
        String action = intent.getAction();
        if (Intent.ACTION_BOOT_COMPLETED.equals(action)) {
            if (!MinerConfig.autostart(context) || !MinerConfig.setupDone(context)) return;
        } else if (Intent.ACTION_MY_PACKAGE_REPLACED.equals(action)) {
            if (!MinerConfig.setupDone(context) || MinerConfig.wallet(context).isEmpty()) {
                return;
            }
            // Versi lama belum menyimpan mining_desired; update dari versi itu
            // dianggap tetap ingin menambang selama setup sudah selesai.
            if (!MinerConfig.hasMiningDesired(context)) {
                MinerConfig.setMiningDesired(context, true);
            }
            if (!MinerConfig.miningDesired(context)) return;
        } else {
            return;
        }
        if (MinerConfig.wallet(context).isEmpty()) return;
        Intent service = MinerService.buildStartIntent(
                context,
                MinerConfig.pool(context),
                MinerConfig.wallet(context),
                MinerConfig.worker(context),
                MinerConfig.threads(context));
        if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(service);
        else context.startService(service);
    }
}
