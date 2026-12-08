package com.xcb.miner;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;

/** Konfigurasi mining yang bertahan antar sesi (SharedPreferences). */
public final class MinerConfig {
    public static final String PREFS = "miner";
    public static final String KEY_POOL = "pool";
    public static final String KEY_WALLET = "wallet";
    public static final String KEY_WORKER = "worker";
    public static final String KEY_THREADS = "threads";
    public static final String KEY_ALGO = "algo";
    public static final String KEY_SETUP_DONE = "setup_done";
    public static final String KEY_AUTOSTART = "autostart";
    public static final String KEY_UPDATE_CHECK = "update_check";
    public static final String KEY_UPDATE_VERSION = "update_version";
    public static final String KEY_UPDATE_URL = "update_url";

    public static final String ALGO = "bloz";
    public static final String DEFAULT_POOL = "eu.rplant.xyz:7170";

    /** Label + host:port; urutan sama dengan RadioButton di layout. */
    public static final String[][] POOL_PRESETS = {
            {"rplant EU", "eu.rplant.xyz:7170"},
            {"rplant Asia", "asia.rplant.xyz:7170"},
            {"rplant NA", "na.rplant.xyz:7170"},
            {"pool.bloz.org", "pool.bloz.org:3334"},
    };

    private MinerConfig() {
    }

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    public static String pool(Context c) {
        return prefs(c).getString(KEY_POOL, DEFAULT_POOL);
    }

    public static String wallet(Context c) {
        return prefs(c).getString(KEY_WALLET, "");
    }

    public static String worker(Context c) {
        return prefs(c).getString(KEY_WORKER, defaultWorker());
    }

    /** Kosong = auto (kuota cgroup / paralelisme terukur). */
    public static String threads(Context c) {
        return prefs(c).getString(KEY_THREADS, "");
    }

    public static boolean setupDone(Context c) {
        return prefs(c).getBoolean(KEY_SETUP_DONE, false);
    }

    public static boolean autostart(Context c) {
        return prefs(c).getBoolean(KEY_AUTOSTART, false);
    }

    public static long lastUpdateCheck(Context c) {
        return prefs(c).getLong(KEY_UPDATE_CHECK, 0);
    }

    /** Update yang sudah ditemukan, bertahan agar banner tidak hilang saat activity re-create. */
    public static String updateVersion(Context c) {
        return prefs(c).getString(KEY_UPDATE_VERSION, "");
    }

    public static String updateUrl(Context c) {
        return prefs(c).getString(KEY_UPDATE_URL, "");
    }

    public static void setUpdate(Context c, String version, String url) {
        prefs(c).edit()
                .putString(KEY_UPDATE_VERSION, version == null ? "" : version)
                .putString(KEY_UPDATE_URL, url == null ? "" : url)
                .apply();
    }

    public static void save(Context c, String pool, String wallet, String worker, String threads) {
        prefs(c).edit()
                .putString(KEY_POOL, pool)
                .putString(KEY_WALLET, wallet)
                .putString(KEY_WORKER, worker)
                .putString(KEY_THREADS, threads == null ? "" : threads)
                .putString(KEY_ALGO, ALGO)
                .putBoolean(KEY_SETUP_DONE, true)
                .apply();
    }

    public static void setAutostart(Context c, boolean value) {
        prefs(c).edit().putBoolean(KEY_AUTOSTART, value).apply();
    }

    public static void setLastUpdateCheck(Context c, long at) {
        prefs(c).edit().putLong(KEY_UPDATE_CHECK, at).apply();
    }

    public static void clearSetup(Context c) {
        prefs(c).edit().putBoolean(KEY_SETUP_DONE, false).apply();
    }

    /** Nama worker default dari model perangkat, dibersihkan agar aman di pool. */
    public static String defaultWorker() {
        String model = Build.MODEL == null ? "android" : Build.MODEL;
        String s = model.toLowerCase().replaceAll("[^a-z0-9]+", "-");
        s = s.replaceAll("^-+", "").replaceAll("-+$", "");
        if (s.isEmpty()) s = "android";
        if (s.length() > 24) s = s.substring(0, 24);
        return s;
    }
}
