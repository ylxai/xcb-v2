package com.xcb.miner;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.os.Build;
import android.os.PowerManager;

import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;

/**
 * Status terstruktur untuk kontrol jarak jauh: ditulis ke
 * /sdcard/Android/data/com.xcb.miner/files/status.json (getExternalFilesDir)
 * supaya bisa dibaca `adb shell cat ...` tanpa UI/uiautomator, atau lewat
 * `am broadcast -n com.xcb.miner/.ControlReceiver -a com.xcb.miner.CONTROL
 * --es cmd status`.
 *
 * File eksternal tidak memuat wallet (bisa dibaca aplikasi lain yang punya
 * READ_EXTERNAL_STORAGE di Android 7–10); wallet hanya ada di hasil broadcast
 * yang sudah dibatasi ke pengirim tepercaya (adb shell/root/app sendiri).
 */
public final class StatusWriter {
    public static final String FILE = "status.json";

    private StatusWriter() {
    }

    public static String buildJson(Context c) {
        return buildJson(c, false);
    }

    public static String buildJson(Context c, boolean includeWallet) {
        JSONObject o = new JSONObject();
        try {
            long now = System.currentTimeMillis();
            o.put("state", MinerService.getState());
            o.put("running", MinerService.isRunning());
            o.put("hr", MinerService.getLastHr());
            o.put("found", MinerService.getLastFound());
            o.put("rejected", MinerService.getLastRejected());
            o.put("session", MinerService.getSession());
            o.put("pid", MinerService.getPid());
            long startedAt = MinerService.getStartedAt();
            o.put("started_at", startedAt);
            o.put("uptime_ms", startedAt > 0 ? Math.max(0, now - startedAt) : 0);
            o.put("restarts", MinerService.getRestarts());
            int exit = MinerService.getLastExit();
            if (exit == Integer.MIN_VALUE) o.put("last_exit", JSONObject.NULL);
            else o.put("last_exit", exit);
            o.put("last_error", MinerService.getLastError());
            o.put("next_retry_at", MinerService.getNextRetryAt());
            o.put("last_hr_at", MinerService.getLastHrAt());
            o.put("pool", MinerConfig.pool(c));
            if (includeWallet) o.put("wallet", MinerConfig.wallet(c));
            o.put("worker", MinerConfig.worker(c));
            o.put("threads", MinerConfig.threads(c));
            o.put("desired", MinerConfig.miningDesired(c));
            o.put("hidden", MinerConfig.hidden(c));
            o.put("autostart", MinerConfig.autostart(c));
            o.put("battery_whitelisted", batteryWhitelisted(c));
            o.put("version", versionName(c));
            o.put("model", Build.MODEL == null ? "" : Build.MODEL);
            File log = new File(c.getFilesDir(), MinerService.LOG_FILE);
            o.put("log_bytes", log.exists() ? log.length() : 0);
            o.put("updated_at", now);
        } catch (Exception ignored) {
        }
        return o.toString();
    }

    public static synchronized void write(Context c) {
        String json = buildJson(c);
        File dir = c.getExternalFilesDir(null);
        if (dir == null) dir = c.getFilesDir();
        if (!dir.exists() && !dir.mkdirs()) return;
        File dst = new File(dir, FILE);
        File tmp = new File(dir, FILE + ".tmp");
        byte[] bytes = json.getBytes(StandardCharsets.UTF_8);
        try {
            try (FileOutputStream out = new FileOutputStream(tmp)) {
                out.write(bytes);
            }
            if (!tmp.renameTo(dst)) {
                try (FileOutputStream out = new FileOutputStream(dst)) {
                    out.write(bytes);
                }
                //noinspection ResultOfMethodCallIgnored
                tmp.delete();
            }
        } catch (Exception ignored) {
            //noinspection ResultOfMethodCallIgnored
            tmp.delete();
        }
    }

    public static boolean batteryWhitelisted(Context c) {
        try {
            PowerManager pm = (PowerManager) c.getSystemService(Context.POWER_SERVICE);
            return pm != null && pm.isIgnoringBatteryOptimizations(c.getPackageName());
        } catch (Exception e) {
            return false;
        }
    }

    private static String versionName(Context c) {
        try {
            PackageInfo pi = c.getPackageManager().getPackageInfo(c.getPackageName(), 0);
            return pi.versionName == null ? "" : pi.versionName;
        } catch (Exception e) {
            return "";
        }
    }
}
