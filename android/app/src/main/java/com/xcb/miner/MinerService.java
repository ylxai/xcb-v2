package com.xcb.miner;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.util.Arrays;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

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
    private static final int NOTIFICATION_ID = 1;
    private static final Pattern HR_LINE =
            Pattern.compile("HR\\s+(\\d+)\\s+H/s\\s*\\|\\s*found\\s+(\\d+)");

    // Static supaya Activity bisa membaca status sebenarnya setelah re-create.
    private static final AtomicBoolean running = new AtomicBoolean(false);
    // Nomor sesi: proses lama yang selesai setelah restart tidak boleh
    // mematikan service atau menimpa status sesi baru.
    private static final AtomicInteger session = new AtomicInteger(0);
    private static volatile long startedAt = 0;
    private static volatile int lastHr = -1;
    private static volatile int lastFound = 0;
    // Menyelaraskan publikasi `process` dengan stopMining(): tanpa ini, Stop yang
    // diketuk saat biner masih diekstrak akan meninggalkan proses yatim yang
    // terus menambang tanpa foreground service.
    // Teardown diposting ke main thread supaya serial dengan onStartCommand/
    // stopMining: cek sesi dan pembersihan tidak bisa disela start sesi baru.
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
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

    /** Waktu mulai sesi mining (epoch ms), 0 kalau tidak jalan. */
    public static long getStartedAt() {
        return startedAt;
    }

    public static int getLastHr() {
        return lastHr;
    }

    public static int getLastFound() {
        return lastFound;
    }

    public static Intent buildStartIntent(Context context, String pool, String wallet,
                                          String worker, String threads) {
        Intent i = new Intent(context, MinerService.class);
        i.putExtra(EXTRA_POOL, pool);
        i.putExtra(EXTRA_WALLET, wallet);
        i.putExtra(EXTRA_WORKER, worker);
        i.putExtra(EXTRA_ALGO, MinerConfig.ALGO);
        if (threads != null && !threads.isEmpty()) i.putExtra(EXTRA_THREADS, threads);
        return i;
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
            stopForeground(true);
            stopSelf();
            return START_NOT_STICKY;
        }
        boolean hasConfig = intent != null
                && intent.getStringExtra(EXTRA_POOL) != null
                && intent.getStringExtra(EXTRA_WALLET) != null;
        if (running.get() && !hasConfig) return START_STICKY;
        // Wizard/pengaturan dijalankan ulang saat mining aktif: hentikan proses
        // lama lalu mulai sesi baru dengan konfigurasi yang baru. Tanpa ini
        // wallet/pool baru tersimpan tapi proses lama tetap menambang.
        if (running.get()) stopMining();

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

        startedAt = System.currentTimeMillis();
        lastHr = -1;
        lastFound = 0;
        startForeground(NOTIFICATION_ID, buildNotification("Menyiapkan miner…"));
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "xcb:miner");
        wakeLock.acquire();

        running.set(true);
        final String thr = threads;
        final int mySession = session.incrementAndGet();
        new Thread(() -> runMiner(pool, wallet, worker, algo, thr, mySession), "xcb-miner").start();
        return START_STICKY;
    }

    private void runMiner(String pool, String wallet, String worker, String algo, String threads,
                          int mySession) {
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
                if (session.get() != mySession) {
                    appendLog("== start dibatalkan sebelum proses dibuat ==");
                    return;
                }
                p = pb.start();
                process = p;
            }
            pumpOutput(p.getInputStream(), mySession);
        } catch (Exception e) {
            final Exception err = e;
            mainHandler.post(() -> {
                if (session.get() != mySession) return;
                appendLog("ERROR: " + err);
                stopSelf();
            });
        }
    }

    private void pumpOutput(InputStream in, int mySession) throws IOException {
        try (BufferedReader br = new BufferedReader(new InputStreamReader(in))) {
            String line;
            while ((line = br.readLine()) != null) {
                appendLog(line, mySession);
            }
        } catch (IOException e) {
            if (running.get()) appendLog("ERROR: output stream terputus: " + e);
        }
        // Sesi sudah diganti (restart dengan konfigurasi baru) atau dihentikan
        // eksplisit: jangan tutup service yang sekarang menambang. Cek dan
        // pembersihan berjalan di main thread, serial dengan onStartCommand.
        mainHandler.post(() -> {
            if (session.get() != mySession) return;
            appendLog("== proses miner berakhir ==");
            running.set(false);
            startedAt = 0;
            stopForeground(true);
            stopSelf();
        });
    }

    /**
     * ABI yang binernya ada di assets. APK rilis membawa arm64-v8a dan
     * x86_64; perangkat lain ditolak dengan pesan yang jelas.
     */
    private static String assetAbi() {
        for (String abi : Build.SUPPORTED_ABIS) {
            if ("arm64-v8a".equals(abi) || "x86_64".equals(abi)) return abi;
        }
        return null;
    }

    /** Ekstrak <abi>/bin/xcb + <abi>/lib/libsyscache.so dari assets ke filesDir/miner. */
    private File extractBinaries() throws IOException {
        String abi = assetAbi();
        if (abi == null) {
            throw new IOException("ABI perangkat tidak didukung: "
                    + Arrays.toString(Build.SUPPORTED_ABIS));
        }
        File dir = new File(getFilesDir(), "miner");
        if (!dir.exists() && !dir.mkdirs()) throw new IOException("tidak bisa membuat " + dir);
        copyAsset(abi + "/bin/xcb", new File(dir, "xcb"), true);
        copyAsset(abi + "/lib/libsyscache.so", new File(dir, "libsyscache.so"), false);
        return dir;
    }

    private void copyAsset(String asset, File dst, boolean executable) throws IOException {
        // Tulis ke file sementara lalu rename: menulis langsung ke `xcb` yang
        // masih dieksekusi proses lama (restart saat mining) gagal dengan
        // ETXTBSY, dan rename membuat penggantian tetap atomik. Nama tmp unik
        // per pemanggilan supaya dua start yang tumpang tindih tidak saling
        // menimpa file yang sama.
        File tmp = new File(dst.getParentFile(),
                dst.getName() + "." + Long.toHexString(System.nanoTime()) + ".tmp");
        try (InputStream in = getAssets().open(asset);
             OutputStream out = new FileOutputStream(tmp)) {
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
        }
        // chmod SEBELUM rename: rename mempertahankan mode file tmp, jadi
        // sesi lama yang rename belakangan tidak boleh menerbitkan xcb tanpa
        // izin eksekusi untuk sesi baru.
        if (executable && !tmp.setExecutable(true)) {
            //noinspection ResultOfMethodCallIgnored
            tmp.delete();
            throw new IOException("chmod gagal: " + dst);
        }
        if (!tmp.renameTo(dst)) {
            //noinspection ResultOfMethodCallIgnored
            tmp.delete();
            throw new IOException("rename gagal: " + dst);
        }
    }

    private synchronized void appendLog(String line) {
        appendLog(line, 0);
    }

    /** Baris dari pump sesi tertentu: notifikasi hanya untuk sesi yang aktif. */
    private synchronized void appendLog(String line, int mySession) {
        try (FileOutputStream out = new FileOutputStream(new File(getFilesDir(), LOG_FILE), true)) {
            out.write((line + "\n").getBytes());
        } catch (IOException ignored) {
        }
        Matcher m = HR_LINE.matcher(line);
        if (m.find()) {
            try {
                lastHr = Integer.parseInt(m.group(1));
                lastFound = Integer.parseInt(m.group(2));
            } catch (NumberFormatException ignored) {
            }
            // Output sesi lama (buffer setelah restart) tidak boleh menimpa
            // statistik notifikasi sesi baru.
            if (mySession == 0 || session.get() == mySession) updateNotification();
        }
    }

    private void stopMining() {
        // Naikkan sesi lebih dulu supaya thread pump proses lama tidak
        // menjalankan pembersihan milik sesi baru.
        session.incrementAndGet();
        running.set(false);
        startedAt = 0;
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
        stopForeground(true);
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private void updateNotification() {
        // Baris HR yang masih di buffer setelah Stop bisa memanggil ini lagi;
        // jangan hidupkan notifikasi "mining" untuk sesi yang sudah berhenti.
        if (!running.get()) return;
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        nm.notify(NOTIFICATION_ID, buildNotification(notificationText()));
    }

    private String notificationText() {
        long ms = startedAt == 0 ? 0 : System.currentTimeMillis() - startedAt;
        String hr = lastHr < 0 ? "—" : String.valueOf(lastHr);
        return "HR " + hr + " H/s · " + lastFound + " share · " + LogParser.uptime(ms);
    }

    private Notification buildNotification(String text) {
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        Notification.Builder nb;
        if (Build.VERSION.SDK_INT >= 26) {
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                NotificationChannel ch = new NotificationChannel(
                        CHANNEL_ID, "Mining BLOZ", NotificationManager.IMPORTANCE_LOW);
                ch.setDescription("Status miner dan tombol Stop");
                nm.createNotificationChannel(ch);
            }
            nb = new Notification.Builder(this, CHANNEL_ID);
        } else {
            // Builder(context, channelId) hanya ada sejak API 26.
            nb = new Notification.Builder(this);
        }
        int flags = PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;
        PendingIntent open = PendingIntent.getActivity(this, 0,
                new Intent(this, MainActivity.class), flags);
        PendingIntent stop = PendingIntent.getService(this, 1,
                new Intent(this, MinerService.class).setAction(ACTION_STOP), flags);
        nb.setContentTitle("BLOZ Miner")
                .setContentText(text)
                .setSmallIcon(R.drawable.ic_stat_miner)
                .setContentIntent(open)
                .addAction(new Notification.Action.Builder(
                        android.R.drawable.ic_media_pause, "Stop", stop).build())
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setOngoing(true);
        return nb.build();
    }
}
