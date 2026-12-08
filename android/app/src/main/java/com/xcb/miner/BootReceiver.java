package com.xcb.miner;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Build;

/** Mulai mining setelah reboot hanya jika toggle-nya dinyalakan user. */
public class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction())) return;
        if (!MinerConfig.autostart(context) || !MinerConfig.setupDone(context)) return;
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
