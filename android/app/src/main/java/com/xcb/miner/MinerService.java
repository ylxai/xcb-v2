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
    public static final String LOG_FILE = "miner.log";

    private static final String CHANNEL_ID = "miner";

    // Static supaya Activity bisa membaca status sebenarnya setelah re-create.
    private static final AtomicBoolean running = new AtomicBoolean(false);
    // Menyelaraskan publikasi `process` dengan stopMining(): tanpa ini, Stop yang
    // diketuk saat biner masih diekstrak akan meninggalkan proses yatim yang
    // terus menambang tanpa foreground service.
    private final Object procLock = new Object();
    private Process process;
    private PowerManager.WakeLock wakeLock;
    // Konfigurasi terakhir, untuk resume saat START_STICKY menghidupkan ulang
    // service setelah sistem membunuhnya.
    private static String lastPool, lastWallet, lastWorker, lastAlgo;

    public static boolean isRunning() {
        return running.get();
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
        if (intent == null) {
            // Restart dari START_STICKY setelah sistem membunuh service: lanjutkan
            // konfigurasi terakhir, jangan diam saja tanpa menambang.
            if (lastPool == null) {
                stopSelf();
                return START_NOT_STICKY;
            }
            pool = lastPool;
            wallet = lastWallet;
            worker = lastWorker;
            algo = lastAlgo;
        } else {
            pool = intent.getStringExtra(EXTRA_POOL);
            wallet = intent.getStringExtra(EXTRA_WALLET);
            worker = intent.getStringExtra(EXTRA_WORKER);
            algo = intent.getStringExtra(EXTRA_ALGO);
            if (pool == null || wallet == null) {
                stopSelf();
                return START_NOT_STICKY;
            }
            lastPool = pool;
            lastWallet = wallet;
            lastWorker = worker;
            lastAlgo = algo;
        }

        startForeground(1, buildNotification("Mining " + algo + " …"));
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "xcb:miner");
        wakeLock.acquire();

        running.set(true);
        new Thread(() -> runMiner(pool, wallet, worker, algo), "xcb-miner").start();
        return START_STICKY;
    }

    private void runMiner(String pool, String wallet, String worker, String algo) {
        try {
            // Batasi pertumbuhan log: mulai dari kosong tiap sesi, jangan menumpuk
            // selamanya di penyimpanan aplikasi.
            //noinspection ResultOfMethodCallIgnored
            new File(getFilesDir(), LOG_FILE).delete();
            File dir = extractBinaries();
            File bin = new File(dir, "xcb");

            ProcessBuilder pb = new ProcessBuilder(
                    bin.getAbsolutePath(),
                    "-a", algo,
                    "-o", pool,
                    "-u", wallet,
                    "--worker", worker,
                    "--ui=log");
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