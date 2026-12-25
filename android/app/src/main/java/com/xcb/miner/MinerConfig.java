package com.xcb.miner;

import android.content.ComponentName;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Build;
import android.provider.Settings;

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
    /** User masih ingin menambang: dipakai watchdog/auto-restart, beda dengan "proses hidup". */
    public static final String KEY_DESIRED = "mining_desired";
    /** Sembunyikan ikon launcher (activity-alias `.Launcher` dimatikan). */
    public static final String KEY_HIDDEN = "hidden";

    public static final String ALGO = "bloz";
    public static final String DEFAULT_POOL = "eu.rplant.xyz:7170";
    public static final String LAUNCHER_ALIAS = "com.xcb.miner.Launcher";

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
        SharedPreferences p = prefs(c);
        String saved = p.getString(KEY_WORKER, "");
        if (saved.isEmpty()) return defaultWorker(c);
        // Versi lama menyimpan nama default hanya dari model perangkat (tanpa
        // pembeda perangkat) sehingga beberapa emulator tergabung jadi satu
        // worker di pool; migrasikan otomatis ke nama default baru.
        if (saved.equals(legacyDefaultWorker())) {
            String migrated = defaultWorker(c);
            p.edit().putString(KEY_WORKER, migrated).apply();
            return migrated;
        }
        return saved;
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

    public static boolean miningDesired(Context c) {
        return prefs(c).getBoolean(KEY_DESIRED, false);
    }

    /** False pada instalasi yang di-upgrade dari versi sebelum KEY_DESIRED ada. */
    public static boolean hasMiningDesired(Context c) {
        return prefs(c).contains(KEY_DESIRED);
    }

    public static void setMiningDesired(Context c, boolean value) {
        prefs(c).edit().putBoolean(KEY_DESIRED, value).apply();
    }

    public static boolean hidden(Context c) {
        return prefs(c).getBoolean(KEY_HIDDEN, false);
    }

    /** Simpan preferensi tersembunyi lalu terapkan ke activity-alias launcher. */
    public static void setHidden(Context c, boolean hidden) {
        prefs(c).edit().putBoolean(KEY_HIDDEN, hidden).apply();
        applyHidden(c);
    }

    /**
     * Ikon launcher ada di activity-alias `.Launcher` (MainActivity sendiri
     * tetap aktif dan bisa dibuka eksplisit lewat notifikasi atau
     * `am start -n com.xcb.miner/.MainActivity`). DONT_KILL_APP supaya mining
     * tidak ikut mati saat ikon diubah.
     */
    public static void applyHidden(Context c) {
        boolean hidden = hidden(c);
        try {
            PackageManager pm = c.getPackageManager();
            ComponentName alias = new ComponentName(c, LAUNCHER_ALIAS);
            int cur = pm.getComponentEnabledSetting(alias);
            if (hidden && cur != PackageManager.COMPONENT_ENABLED_STATE_DISABLED) {
                pm.setComponentEnabledSetting(alias,
                        PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                        PackageManager.DONT_KILL_APP);
            } else if (!hidden && cur == PackageManager.COMPONENT_ENABLED_STATE_DISABLED) {
                pm.setComponentEnabledSetting(alias,
                        PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                        PackageManager.DONT_KILL_APP);
            }
        } catch (Exception ignored) {
        }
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
        SharedPreferences.Editor e = prefs(c).edit()
                .putString(KEY_POOL, pool)
                .putString(KEY_WALLET, wallet == null ? "" : wallet)
                .putString(KEY_WORKER, worker)
                .putString(KEY_THREADS, threads == null ? "" : threads)
                .putString(KEY_ALGO, ALGO);
        if (wallet != null && !wallet.isEmpty()) e.putBoolean(KEY_SETUP_DONE, true);
        e.apply();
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

    /**
     * Nama worker default dari model perangkat + 8 hex (32 bit) dari
     * ANDROID_ID, supaya beberapa emulator dengan model identik tidak
     * bertabrakan di pool.
     */
    public static String defaultWorker(Context c) {
        String s = modelPrefix();
        String id = null;
        try {
            id = Settings.Secure.getString(c.getContentResolver(), Settings.Secure.ANDROID_ID);
        } catch (Exception ignored) {
        }
        if (id == null) id = "";
        String suffix = String.format("%08x", id.hashCode() & 0xffffffffL);
        return s + "-" + suffix;
    }

    private static String modelPrefix() {
        String model = Build.MODEL == null ? "android" : Build.MODEL;
        String s = model.toLowerCase().replaceAll("[^a-z0-9]+", "-");
        s = s.replaceAll("^-+", "").replaceAll("-+$", "");
        if (s.isEmpty()) s = "android";
        if (s.length() > 18) s = s.substring(0, 18);
        return s.replaceAll("-+$", "");
    }

    /** Nama default versi lama (hanya model, maks 24 karakter). */
    private static String legacyDefaultWorker() {
        String model = Build.MODEL == null ? "android" : Build.MODEL;
        String s = model.toLowerCase().replaceAll("[^a-z0-9]+", "-");
        s = s.replaceAll("^-+", "").replaceAll("-+$", "");
        if (s.isEmpty()) s = "android";
        if (s.length() > 24) s = s.substring(0, 24);
        return s;
    }
}
