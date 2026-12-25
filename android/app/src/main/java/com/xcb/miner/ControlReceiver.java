package com.xcb.miner;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;

/**
 * Kontrol jarak jauh untuk arm lewat adb (tanpa tap UI):
 *
 *   am broadcast -n com.xcb.miner/.ControlReceiver -a com.xcb.miner.CONTROL \
 *       --es cmd start --es wallet bz1... --es pool eu.rplant.xyz:7170 \
 *       --es worker bloz-n1 --es threads 6 --ez autostart true --ez hidden true
 *
 * cmd: start | stop | restart | config | status | hidden
 * Hanya menerima pengirim tepercaya (adb shell/root/app sendiri). Hasilnya
 * JSON status (termasuk field wallet) di result data; result=1 + pesan bila
 * perintah/argumen tidak valid.
 */
public class ControlReceiver extends BroadcastReceiver {
    public static final String ACTION_CONTROL = "com.xcb.miner.CONTROL";

    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !ACTION_CONTROL.equals(intent.getAction())) return;
        // Hanya adb shell (uid 2000), root, atau aplikasi sendiri yang boleh
        // mengendalikan miner; aplikasi lain tidak bisa mengganti wallet.
        if (!isTrustedSender()) {
            setResultCode(1);
            setResultData("ERROR: pengirim tidak diizinkan");
            return;
        }
        try {
            String cmd = strExtra(intent, "cmd");
            if (cmd == null || cmd.isEmpty()) cmd = "status";
            switch (cmd.toLowerCase()) {
                case "start":
                case "restart":
                    handleStart(context, intent);
                    break;
                case "stop":
                    MinerService.requestStop(context);
                    break;
                case "config":
                    handleConfig(context, intent);
                    break;
                case "hidden":
                    handleHidden(context, intent);
                    break;
                case "status":
                    break;
                default:
                    throw new IllegalArgumentException("cmd tidak dikenal: " + cmd);
            }
            StatusWriter.write(context);
            setResultCode(0);
            setResultData(StatusWriter.buildJson(context, true));
        } catch (Exception e) {
            setResultCode(1);
            setResultData("ERROR: " + e.getMessage());
        }
    }

    private boolean isTrustedSender() {
        int uid = getSentFromUid();
        return uid == android.os.Process.myUid() || uid == 0 || uid == 2000;
    }

    private void handleStart(Context context, Intent intent) {
        String err = applyConfig(context, intent);
        if (err != null) throw new IllegalArgumentException(err);
        if (MinerConfig.wallet(context).isEmpty()) {
            throw new IllegalArgumentException("wallet belum diisi");
        }
        MinerConfig.setMiningDesired(context, true);
        Intent svc = MinerService.buildStartIntent(
                context,
                MinerConfig.pool(context),
                MinerConfig.wallet(context),
                MinerConfig.worker(context),
                MinerConfig.threads(context));
        if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(svc);
        else context.startService(svc);
        MinerService.markStarting();
    }

    private void handleConfig(Context context, Intent intent) {
        String err = applyConfig(context, intent);
        if (err != null) throw new IllegalArgumentException(err);
        if (!MinerService.isRunning()) return;
        if (MinerConfig.wallet(context).isEmpty()) {
            throw new IllegalArgumentException("wallet belum diisi");
        }
        Intent svc = MinerService.buildStartIntent(
                context,
                MinerConfig.pool(context),
                MinerConfig.wallet(context),
                MinerConfig.worker(context),
                MinerConfig.threads(context));
        if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(svc);
        else context.startService(svc);
        MinerService.markStarting();
    }

    private void handleHidden(Context context, Intent intent) {
        Boolean hidden = boolExtra(intent, "hidden");
        if (hidden == null) {
            throw new IllegalArgumentException("sertakan --ez hidden true|false");
        }
        MinerConfig.setHidden(context, hidden);
    }

    /** Validasi argumen yang diberikan, lalu simpan gabungan dengan config lama. */
    private String applyConfig(Context context, Intent intent) {
        String pool = strExtra(intent, "pool");
        if (pool != null && !pool.isEmpty() && !Validate.validPool(pool)) {
            return "pool tidak valid (contoh host:port)";
        }
        String wallet = strExtra(intent, "wallet");
        if (wallet != null && !wallet.isEmpty()) {
            wallet = Validate.normalizeWallet(wallet);
            if (!Validate.validWallet(wallet)) return "wallet tidak valid";
        }
        String worker = strExtra(intent, "worker");
        if (worker != null && !worker.isEmpty() && !Validate.validWorker(worker)) {
            return "worker tidak valid (huruf/angka/-_. maks 32)";
        }
        boolean hasThreads = intent.getExtras() != null
                && intent.getExtras().containsKey("threads");
        String threads = strExtra(intent, "threads");
        if (hasThreads && !Validate.validThreads(threads)) {
            return "threads harus 1-4096 atau kosong (auto)";
        }

        // Parse semua boolean dulu sebelum menyimpan apa pun supaya perintah
        // yang ditolak tidak meninggalkan perubahan sebagian.
        Boolean autostart;
        Boolean hidden;
        try {
            autostart = boolExtra(intent, "autostart");
            hidden = boolExtra(intent, "hidden");
        } catch (IllegalArgumentException e) {
            return e.getMessage();
        }

        String effPool = pool != null && !pool.isEmpty() ? pool : MinerConfig.pool(context);
        String effWallet = wallet != null && !wallet.isEmpty()
                ? wallet : MinerConfig.wallet(context);
        String effWorker = worker != null && !worker.isEmpty()
                ? worker : MinerConfig.worker(context);
        String effThreads = hasThreads
                ? (threads == null ? "" : threads) : MinerConfig.threads(context);
        MinerConfig.save(context, effPool, effWallet, effWorker, effThreads);
        if (autostart != null) MinerConfig.setAutostart(context, autostart);
        if (hidden != null) MinerConfig.setHidden(context, hidden);
        return null;
    }

    private static String strExtra(Intent intent, String key) {
        Bundle b = intent.getExtras();
        if (b == null || !b.containsKey(key)) return null;
        Object v = b.get(key);
        return v == null ? null : String.valueOf(v).trim();
    }

    private static Boolean boolExtra(Intent intent, String key) {
        Bundle b = intent.getExtras();
        if (b == null || !b.containsKey(key)) return null;
        Object v = b.get(key);
        if (v instanceof Boolean) return (Boolean) v;
        if (v instanceof String) {
            String s = ((String) v).trim().toLowerCase();
            if (s.equals("true") || s.equals("1") || s.equals("on") || s.equals("yes")) {
                return Boolean.TRUE;
            }
            if (s.equals("false") || s.equals("0") || s.equals("off") || s.equals("no")) {
                return Boolean.FALSE;
            }
        }
        throw new IllegalArgumentException(key + " harus true/false");
    }
}
