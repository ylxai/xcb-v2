package com.xcb.miner;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Intent;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Foreground service yang mengekstrak biner xcb dari assets lalu menjalankannya
 * sebagai proses. Pola yang sama dengan Termux: executable diekstrak ke
 * filesDir (bisa dieksekusi) dan dipanggil lewat ProcessBuilder.
 */
public class MinerService extends Service {
    public static final String ACTION_STOP = "com.xcb.miner.STOP";
    public static final String EXTRA_POOL = "pool";
    public static final String EXTRA_WALLET = "wallet";
    public static final String EXTRA_WORKER = "worker";
    public static final String EXTRA_ALGO = "algo";
    public static final String EXTRA_THREADS = "threads";
    public static final String LOG_FILE = "miner.log";

    private static final String CHANNEL_ID = "miner";
    private static final String PREFS = "miner";

    // Static supaya Activity bisa membaca status sebenarnya setelah re-create.
    private static final AtomicBoolean running = new AtomicBoolean(false);
    // Menyelaraskan publikasi `process` dengan stopMining(): tanpa ini, Stop yang
    // diketuk saat biner masih diekstrak akan meninggalkan proses yatim yang
    // terus menambang tanpa foreground service.
    private final Object procLock = new Object();
    private Process process;
    private PowerManager.WakeLock wakeLock;
    // Konfigurasi terakhir, untuk resume saat START_STICKY menghidupkan ulang
    // service setelah sistem membunuhnya. Static hilang bersama proses, jadi
    // yang bertahan lama disimpan ke SharedPreferences.
    private static String lastPool, lastWallet, lastWorker, lastAlgo, lastThreads;

    public static boolean isRunning() {
        return running.get();
    }

    private void saveConfig(String pool, String wallet, String worker, String algo,
                            String threads) {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                .putString("pool", pool)
                .putString("wallet", wallet)
                .putString("worker", worker)
                .putString("algo", algo)
                .putString("threads", threads == null ? "" : threads)
                .apply();
    }

    private boolean restoreConfig() {
        android.content.SharedPreferences p = getSharedPreferences(PREFS, MODE_PRIVATE);
        lastPool = p.getString("pool", null);
        lastWallet = p.getString("wallet", null);
        lastWorker = p.getString("worker", null);
        lastAlgo = p.getString("algo", null);
        String t = p.getString("threads", "");
        lastThreads = (t == null || t.isEmpty()) ? null : t;
        return lastPool != null && lastWallet != null;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_STOP.equals(intent.getAction())) {
            stopMining();
            stopSelf();
            return START_NOT_STICKY;
        }
        if (running.get()) return START_STICKY;

        final String pool;
        final String wallet;
        final String worker;
        final String algo;
        final String threads;
        if (intent == null) {
            // Restart dari START_STICKY setelah sistem membunuh service: lanjutkan
            // konfigurasi terakhir, jangan diam saja tanpa menambang. Static sudah
            // hilang bersama proses lama, jadi pulihkan dari SharedPreferences.
            if (lastPool == null && !restoreConfig()) {
                stopSelf();
                return START_NOT_STICKY;
            }
            pool = lastPool;
            wallet = lastWallet;
            worker = lastWorker;
            algo = lastAlgo;
            threads = lastThreads;
        } else {
            pool = intent.getStringExtra(EXTRA_POOL);
            wallet = intent.getStringExtra(EXTRA_WALLET);
            worker = intent.getStringExtra(EXTRA_WORKER);
            algo = intent.getStringExtra(EXTRA_ALGO);
            threads = intent.getStringExtra(EXTRA_THREADS);
            if (pool == null || wallet == null) {
                stopSelf();
                return START_NOT_STICKY;
            }
            lastPool = pool;
            lastWallet = wallet;
            lastWorker = worker;
            lastAlgo = algo;
            lastThreads = threads;
            saveConfig(pool, wallet, worker, algo, threads);
        }

        startForeground(1, buildNotification("Mining " + algo + " …"));
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "xcb:miner");
        wakeLock.acquire();

        running.set(true);
        final String thr = threads;
        new Thread(() -> runMiner(pool, wallet, worker, algo, thr), "xcb-miner").start();
        return START_STICKY;
    }

    private void runMiner(String pool, String wallet, String worker, String algo, String threads) {
        try {
            // Batasi pertumbuhan log: mulai dari kosong tiap sesi, jangan menumpuk
            // selamanya di penyimpanan aplikasi.
            //noinspection ResultOfMethodCallIgnored
            new File(getFilesDir(), LOG_FILE).delete();
            File dir = extractBinaries();
            File bin = new File(dir, "xcb");

            java.util.List<String> cmd = new java.util.ArrayList<>();
            cmd.add(bin.getAbsolutePath());
            cmd.add("-a");
            cmd.add(algo);
            cmd.add("-o");
            cmd.add(pool);
            cmd.add("-u");
            cmd.add(wallet);
            cmd.add("--worker");
            cmd.add(worker);
            cmd.add("--ui=log");
            // Threads kosong = auto (kuota cgroup / paralelisme terukur).
            if (threads != null && !threads.isEmpty()) {
                cmd.add("-t");
                cmd.add(threads);
            }
            ProcessBuilder pb = new ProcessBuilder(cmd);
            // $ORIGIN RPATH tidak selalu dihormati linker Android, jadi arahkan
            // pemuatan libsyscache.so lewat LD_LIBRARY_PATH.
            pb.environment().put("LD_LIBRARY_PATH", dir.getAbsolutePath());
            pb.environment().put("HOME", getFilesDir().getAbsolutePath());
            pb.directory(getFilesDir());
            pb.redirectErrorStream(true);

            appendLog("$ " + String.join(" ", pb.command()));
            Process p;
            synchronized (procLock) {
                if (!running.get()) {
                    appendLog("== start dibatalkan sebelum proses dibuat ==");
                    return;
                }
                p = pb.start();
                process = p;
            }
            pumpOutput(p.getInputStream());
        } catch (Exception e) {
            appendLog("ERROR: " + e);
            stopSelf();
        }
    }

    private void pumpOutput(InputStream in) throws IOException {
        try (BufferedReader br = new BufferedReader(new InputStreamReader(in))) {
            String line;
            while ((line = br.readLine()) != null) {
                appendLog(line);
            }
        } catch (IOException e) {
            if (running.get()) appendLog("ERROR: output stream terputus: " + e);
        }
        appendLog("== proses miner berakhir ==");
        running.set(false);
        stopSelf();
    }

    /** Ekstrak bin/xcb + lib/libsyscache.so dari assets ke filesDir/miner. */
    private File extractBinaries() throws IOException {
        File dir = new File(getFilesDir(), "miner");
        if (!dir.exists() && !dir.mkdirs()) throw new IOException("tidak bisa membuat " + dir);
        copyAsset("bin/xcb", new File(dir, "xcb"));
        copyAsset("lib/libsyscache.so", new File(dir, "libsyscache.so"));
        if (!new File(dir, "xcb").setExecutable(true)) throw new IOException("chmod xcb gagal");
        return dir;
    }

    private void copyAsset(String asset, File dst) throws IOException {
        try (InputStream in = getAssets().open(asset);
             OutputStream out = new FileOutputStream(dst)) {
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
        }
    }

    private synchronized void appendLog(String line) {
        try (FileOutputStream out = new FileOutputStream(new File(getFilesDir(), LOG_FILE), true)) {
            out.write((line + "\n").getBytes());
        } catch (IOException ignored) {
        }
    }

    private void stopMining() {
        running.set(false);
        Process p;
        synchronized (procLock) {
            p = process;
            process = null;
        }
        if (p != null) p.destroy();
        if (wakeLock != null && wakeLock.isHeld()) {
            wakeLock.release();
            wakeLock = null;
        }
    }

    @Override
    public void onDestroy() {
        stopMining();
        appendLog("== service dihentikan ==");
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private Notification buildNotification(String text) {
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        Notification.Builder nb;
        if (Build.VERSION.SDK_INT >= 26) {
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                NotificationChannel ch = new NotificationChannel(
                        CHANNEL_ID, "Mining", NotificationManager.IMPORTANCE_LOW);
                nm.createNotificationChannel(ch);
            }
            nb = new Notification.Builder(this, CHANNEL_ID);
        } else {
            // Builder(context, channelId) hanya ada sejak API 26.
            nb = new Notification.Builder(this);
        }
        nb.setContentTitle("xcb miner")
                .setContentText(text)
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setOngoing(true);
        return nb.build();
    }
}