package com.xcb.miner;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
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
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Foreground service yang mengekstrak biner xcb dari assets lalu menjalankannya
 * sebagai proses. Pola yang sama dengan Termux: executable diekstrak ke
 * filesDir (bisa dieksekusi) dan dipanggil lewat ProcessBuilder.
 *
 * Keandalan: proses yang berhenti sendiri di-restart dengan backoff selama
 * user masih ingin menambang (mining_desired), dan WatchdogReceiver menghidupkan
 * lagi service yang dibunuh sistem. Status terstruktur ditulis ke status.json.
 */
public class MinerService extends Service {
    public static final String ACTION_STOP = "com.xcb.miner.STOP";
    public static final String EXTRA_POOL = "pool";
    public static final String EXTRA_WALLET = "wallet";
    public static final String EXTRA_WORKER = "worker";
    public static final String EXTRA_ALGO = "algo";
    public static final String EXTRA_THREADS = "threads";
    public static final String LOG_FILE = "miner.log";
    public static final String LOG_PREV = "miner.log.1";
    /** Log dirotasi ke miner.log.1 saat melewati batas ini. */
    public static final long MAX_LOG_BYTES = 1024L * 1024L;

    public static final String STATE_STOPPED = "STOPPED";
    public static final String STATE_STARTING = "STARTING";
    public static final String STATE_MINING = "MINING";
    public static final String STATE_RESTARTING = "RESTARTING";
    public static final String STATE_ERROR = "ERROR";

    private static final String CHANNEL_ID = "miner";
    private static final int NOTIFICATION_ID = 1;
    private static final long RETRY_BASE_MS = 5000;
    private static final long RETRY_MAX_MS = 60000;
    // Proses yang hidup tapi tidak mengeluarkan output sama sekali dianggap
    // hang dan dimatikan supaya di-restart lewat jalur backoff.
    private static final long HANG_TIMEOUT_MS = 5L * 60 * 1000;
    private static final long LIVENESS_INTERVAL_MS = 60L * 1000;
    private static final Pattern HR_LINE =
            Pattern.compile("HR\\s+(\\d+)\\s+H/s\\s*\\|\\s*found\\s+(\\d+)");
    private static final Pattern REJECTED_LINE = Pattern.compile("ditolak\\s+(\\d+)");

    // Static supaya Activity, ControlReceiver, dan Watchdog bisa membaca status
    // sebenarnya (satu proses dengan service).
    private static volatile boolean running = false;
    private static volatile String state = STATE_STOPPED;
    private static volatile long startedAt = 0;
    private static volatile int lastHr = -1;
    private static volatile int lastFound = 0;
    private static volatile int lastRejected = 0;
    private static volatile long lastHrAt = 0;
    private static volatile long lastOutputAt = 0;
    private static volatile String lastError = "";
    private static volatile int lastExit = Integer.MIN_VALUE;
    private static volatile int restarts = 0;
    private static volatile long nextRetryAt = 0;
    private static volatile int pid = -1;
    // Nomor sesi: proses lama yang selesai setelah restart tidak boleh
    // mematikan service atau menimpa status sesi baru.
    private static final AtomicInteger session = new AtomicInteger(0);

    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final Object procLock = new Object();
    private Process process;
    private PowerManager.WakeLock wakeLock;
    private Runnable retryRunnable;
    private Runnable livenessRunnable;
    // Berapa kali berturut-turut sesi gagal tanpa pernah mencapai HR; untuk backoff.
    private int consecutiveFailures = 0;
    // Sesi berjalan sudah pernah mencapai HR (mining sehat) → backoff direset.
    private volatile boolean sessionMining = false;
    // Sudah memicu kill karena hang; tunggu onProcessExit sebelum menilai lagi.
    private volatile boolean hangRestartPending = false;

    private static final class FatalMinerException extends Exception {
        FatalMinerException(String message) {
            super(message);
        }
    }

    public static boolean isRunning() {
        return running;
    }

    public static String getState() {
        return state;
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

    public static int getLastRejected() {
        return lastRejected;
    }

    public static long getLastHrAt() {
        return lastHrAt;
    }

    public static String getLastError() {
        return lastError;
    }

    public static int getLastExit() {
        return lastExit;
    }

    public static int getRestarts() {
        return restarts;
    }

    public static long getNextRetryAt() {
        return nextRetryAt;
    }

    public static int getSession() {
        return session.get();
    }

    public static int getPid() {
        return pid;
    }

    /**
     * Dipanggil ControlReceiver sesaat setelah startForegroundService supaya
     * hasil broadcast dan status.json langsung menunjukkan STARTING, bukan
     * state lama sebelum service sempat memproses intent.
     */
    public static void markStarting() {
        running = true;
        state = STATE_STARTING;
        lastError = "";
        nextRetryAt = 0;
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

    /**
     * Hentikan mining atas permintaan eksplisit (tombol Stop, remote stop,
     * reset wizard). Mematikan niat menambang supaya watchdog tidak
     * menghidupkannya lagi.
     */
    public static void requestStop(Context context) {
        MinerConfig.setMiningDesired(context, false);
        WatchdogReceiver.cancel(context);
        running = false;
        state = STATE_STOPPED;
        startedAt = 0;
        lastHr = -1;
        lastError = "";
        nextRetryAt = 0;
        context.stopService(new Intent(context, MinerService.class));
        StatusWriter.write(context);
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_STOP.equals(intent.getAction())) {
            MinerConfig.setMiningDesired(this, false);
            WatchdogReceiver.cancel(this);
            state = STATE_STOPPED;
            startedAt = 0;
            lastHr = -1;
            lastError = "";
            stopMining();
            stopForeground(true);
            stopSelf();
            StatusWriter.write(this);
            return START_NOT_STICKY;
        }
        boolean hasConfig = intent != null
                && intent.getStringExtra(EXTRA_POOL) != null
                && intent.getStringExtra(EXTRA_WALLET) != null;
        if (running && !hasConfig) return START_STICKY;
        if (running) stopMining();

        String pool;
        String wallet;
        String worker;
        String algo;
        String threads;
        if (hasConfig) {
            pool = intent.getStringExtra(EXTRA_POOL);
            wallet = intent.getStringExtra(EXTRA_WALLET);
            worker = intent.getStringExtra(EXTRA_WORKER);
            algo = intent.getStringExtra(EXTRA_ALGO);
            threads = intent.getStringExtra(EXTRA_THREADS);
            String normWallet = Validate.normalizeWallet(wallet == null ? "" : wallet.trim());
            if (!Validate.validPool(pool) || !Validate.validWallet(normWallet)) {
                lastError = "konfigurasi tidak valid";
                state = STATE_ERROR;
                running = false;
                startedAt = 0;
                MinerConfig.setMiningDesired(this, false);
                WatchdogReceiver.cancel(this);
                stopSelf();
                StatusWriter.write(this);
                return START_NOT_STICKY;
            }
            wallet = normWallet;
            String w = worker == null || worker.isEmpty()
                    ? MinerConfig.defaultWorker(this) : worker;
            if (!Validate.validWorker(w)) {
                lastError = "worker tidak valid";
                state = STATE_ERROR;
                running = false;
                startedAt = 0;
                MinerConfig.setMiningDesired(this, false);
                WatchdogReceiver.cancel(this);
                stopSelf();
                StatusWriter.write(this);
                return START_NOT_STICKY;
            }
            worker = w;
            if (algo == null || algo.isEmpty()) algo = MinerConfig.ALGO;
            MinerConfig.save(this, pool, wallet, worker, threads);
        } else {
            // Restart dari START_STICKY setelah sistem membunuh proses/service:
            // lanjutkan konfigurasi terakhir hanya bila user masih ingin
            // menambang — jangan hidupkan lagi setelah Stop eksplisit.
            if (!MinerConfig.miningDesired(this) || !MinerConfig.setupDone(this)) {
                stopSelf();
                return START_NOT_STICKY;
            }
            pool = MinerConfig.pool(this);
            wallet = MinerConfig.wallet(this);
            worker = MinerConfig.worker(this);
            algo = MinerConfig.ALGO;
            threads = MinerConfig.threads(this);
            if (pool == null || wallet == null || wallet.isEmpty()) {
                MinerConfig.setMiningDesired(this, false);
                WatchdogReceiver.cancel(this);
                stopSelf();
                return START_NOT_STICKY;
            }
        }

        MinerConfig.setMiningDesired(this, true);
        consecutiveFailures = 0;
        restarts = 0;
        lastError = "";
        lastExit = Integer.MIN_VALUE;
        lastRejected = 0;
        startedAt = System.currentTimeMillis();
        lastHr = -1;
        lastFound = 0;
        lastHrAt = 0;
        nextRetryAt = 0;
        WatchdogReceiver.schedule(this);
        MinerConfig.applyHidden(this);

        state = STATE_STARTING;
        running = true;
        startForeground(NOTIFICATION_ID, buildNotification("Menyiapkan miner…"));
        acquireWakeLock();
        startSession(pool, wallet, worker, algo, threads);
        StatusWriter.write(this);
        return START_STICKY;
    }

    private void startSession(String pool, String wallet, String worker, String algo,
                              String threads) {
        final int mySession = session.incrementAndGet();
        sessionMining = false;
        hangRestartPending = false;
        lastHr = -1;
        lastFound = 0;
        lastRejected = 0;
        lastHrAt = 0;
        lastOutputAt = System.currentTimeMillis();
        nextRetryAt = 0;
        state = STATE_STARTING;
        updateNotification();
        StatusWriter.write(this);
        startLiveness();
        new Thread(() -> runMiner(pool, wallet, worker, algo, threads, mySession), "xcb-miner")
                .start();
    }

    private void runMiner(String pool, String wallet, String worker, String algo, String threads,
                          int mySession) {
        try {
            File dir = extractBinaries();
            File bin = new File(dir, "xcb");

            List<String> cmd = new ArrayList<>();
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

            appendLog("$ " + String.join(" ", pb.command()), mySession);
            Process p;
            synchronized (procLock) {
                if (session.get() != mySession || !MinerConfig.miningDesired(this)) {
                    appendLog("== start dibatalkan sebelum proses dibuat ==", mySession);
                    return;
                }
                p = pb.start();
                process = p;
                pid = processPid(p);
            }
            int exit = pumpOutput(p, mySession);
            mainHandler.post(() -> onProcessExit(exit, mySession));
        } catch (FatalMinerException e) {
            final String msg = e.getMessage();
            mainHandler.post(() -> onFatal(msg, mySession));
        } catch (Exception e) {
            final Exception err = e;
            mainHandler.post(() -> onStartFailure(err, mySession));
        }
    }

    private int pumpOutput(Process p, int mySession) {
        try (BufferedReader br = new BufferedReader(new InputStreamReader(p.getInputStream()))) {
            String line;
            while ((line = br.readLine()) != null) {
                appendLog(line, mySession);
            }
        } catch (IOException e) {
            if (running) appendLog("ERROR: output stream terputus: " + e, mySession);
        }
        int exit = Integer.MIN_VALUE;
        try {
            exit = p.waitFor();
        } catch (InterruptedException ignored) {
            Thread.currentThread().interrupt();
        }
        return exit;
    }

    /** Proses miner berakhir (sendiri atau dibunuh) — dijalankan di main thread. */
    private void onProcessExit(int exit, int mySession) {
        if (session.get() != mySession) return;
        synchronized (procLock) {
            process = null;
            pid = -1;
        }
        lastExit = exit;
        appendLog("== proses miner berakhir ==", mySession);
        if (!MinerConfig.miningDesired(this)) {
            running = false;
            state = STATE_STOPPED;
            startedAt = 0;
            stopForeground(true);
            stopSelf();
            StatusWriter.write(this);
            return;
        }
        // Restart otomatis: sesi yang pernah mencapai HR mulai lagi dari
        // backoff terpendek; kegagalan beruntun naik 5s → 10s → … → 60s.
        consecutiveFailures = sessionMining ? 1 : consecutiveFailures + 1;
        long delay = retryDelay(consecutiveFailures);
        String exitErr = "proses miner berhenti (exit " + exitLabel(exit) + ")";
        // Alasan hang sudah dicatat; jangan timpa dengan label exit saja.
        if (lastError == null || !lastError.startsWith("miner tidak merespons")) {
            lastError = exitErr;
        }
        state = STATE_RESTARTING;
        restarts++;
        nextRetryAt = System.currentTimeMillis() + delay;
        appendLog("== miner berhenti; restart dalam " + (delay / 1000)
                + " dtk (percobaan " + consecutiveFailures + ") ==", mySession);
        updateNotification();
        StatusWriter.write(this);
        scheduleRetry(mySession, delay);
    }

    private void onStartFailure(Exception e, int mySession) {
        if (session.get() != mySession) return;
        appendLog("ERROR: " + e, mySession);
        if (!MinerConfig.miningDesired(this)) {
            running = false;
            state = STATE_STOPPED;
            startedAt = 0;
            stopForeground(true);
            stopSelf();
            StatusWriter.write(this);
            return;
        }
        consecutiveFailures = sessionMining ? 1 : consecutiveFailures + 1;
        long delay = retryDelay(consecutiveFailures);
        lastError = "gagal memulai miner: " + e.getMessage();
        state = STATE_RESTARTING;
        restarts++;
        nextRetryAt = System.currentTimeMillis() + delay;
        appendLog("== start gagal; restart dalam " + (delay / 1000)
                + " dtk (percobaan " + consecutiveFailures + ") ==", mySession);
        updateNotification();
        StatusWriter.write(this);
        scheduleRetry(mySession, delay);
    }

    private void onFatal(String msg, int mySession) {
        if (session.get() != mySession) return;
        appendLog("FATAL: " + msg, mySession);
        lastError = msg;
        state = STATE_ERROR;
        running = false;
        startedAt = 0;
        MinerConfig.setMiningDesired(this, false);
        WatchdogReceiver.cancel(this);
        stopForeground(true);
        stopSelf();
        StatusWriter.write(this);
    }

    private static int processPid(Process p) {
        try {
            java.lang.reflect.Field f = p.getClass().getDeclaredField("pid");
            f.setAccessible(true);
            return f.getInt(p);
        } catch (Exception e) {
            return -1;
        }
    }

    private static long retryDelay(int failures) {
        int shift = Math.max(0, Math.min(failures - 1, 4));
        return Math.min(RETRY_MAX_MS, RETRY_BASE_MS << shift);
    }

    private static String exitLabel(int exit) {
        return exit == Integer.MIN_VALUE ? "?" : String.valueOf(exit);
    }

    private void scheduleRetry(int mySession, long delay) {
        if (retryRunnable != null) mainHandler.removeCallbacks(retryRunnable);
        retryRunnable = () -> {
            if (session.get() != mySession || !MinerConfig.miningDesired(this)) return;
            startSession(MinerConfig.pool(this), MinerConfig.wallet(this),
                    MinerConfig.worker(this), MinerConfig.ALGO, MinerConfig.threads(this));
        };
        mainHandler.postDelayed(retryRunnable, delay);
    }

    /** Cek berkala apakah proses miner masih mengeluarkan output. */
    private void startLiveness() {
        if (livenessRunnable != null) mainHandler.removeCallbacks(livenessRunnable);
        livenessRunnable = () -> {
            if (!running) {
                livenessRunnable = null;
                return;
            }
            checkLiveness();
            if (running && livenessRunnable != null) {
                mainHandler.postDelayed(livenessRunnable, LIVENESS_INTERVAL_MS);
            }
        };
        mainHandler.postDelayed(livenessRunnable, LIVENESS_INTERVAL_MS);
    }

    private void checkLiveness() {
        if (!running || !MinerConfig.miningDesired(this) || hangRestartPending) return;
        if (!STATE_MINING.equals(state) && !STATE_STARTING.equals(state)) return;
        long now = System.currentTimeMillis();
        long last = lastOutputAt;
        boolean noOutput = last > 0 && now - last > HANG_TIMEOUT_MS;
        // Proses bisa tetap menulis log error/reconnect tapi tidak pernah
        // mencapai baris HR lagi; itu juga dianggap macet.
        long hrAt = lastHrAt;
        boolean noHr = STATE_MINING.equals(state) && hrAt > 0
                && now - hrAt > HANG_TIMEOUT_MS;
        if (!noOutput && !noHr) return;
        hangRestartPending = true;
        appendLog("== miner tidak merespons " + (HANG_TIMEOUT_MS / 60000)
                + " mnt; restart ==", session.get());
        lastError = "miner tidak merespons (timeout)";
        Process p;
        synchronized (procLock) {
            p = process;
        }
        if (p != null) p.destroy();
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
    private File extractBinaries() throws IOException, FatalMinerException {
        String abi = assetAbi();
        if (abi == null) {
            throw new FatalMinerException("ABI perangkat tidak didukung: "
                    + Arrays.toString(Build.SUPPORTED_ABIS));
        }
        File dir = new File(getFilesDir(), "miner");
        if (!dir.exists() && !dir.mkdirs()) throw new IOException("tidak bisa membuat " + dir);
        File bin = new File(dir, "xcb");
        File lib = new File(dir, "libsyscache.so");
        File marker = new File(dir, ".assets");
        // Auto-restart tidak perlu menyalin ulang biner tiap percobaan: cukup
        // ekstrak saat pertama kali atau setelah APK di-update.
        String stamp = abi + ":" + assetStamp();
        if (bin.isFile() && bin.canExecute() && lib.isFile()
                && stamp.equals(readSmall(marker))) {
            return dir;
        }
        copyAsset(abi + "/bin/xcb", bin, true);
        copyAsset(abi + "/lib/libsyscache.so", lib, false);
        writeSmall(marker, stamp);
        return dir;
    }

    private String assetStamp() {
        try {
            PackageInfo pi = getPackageManager().getPackageInfo(getPackageName(), 0);
            return (pi.versionName == null ? "?" : pi.versionName) + ":" + pi.lastUpdateTime;
        } catch (Exception e) {
            return "?";
        }
    }

    private static String readSmall(File f) {
        try (InputStream in = new java.io.FileInputStream(f)) {
            byte[] b = new byte[256];
            int n = in.read(b);
            return n <= 0 ? "" : new String(b, 0, n, StandardCharsets.UTF_8);
        } catch (IOException e) {
            return "";
        }
    }

    private static void writeSmall(File f, String s) {
        try (FileOutputStream out = new FileOutputStream(f)) {
            out.write(s.getBytes(StandardCharsets.UTF_8));
        } catch (IOException ignored) {
        }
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
        writeLogLine(line);
        boolean current = mySession == 0 || session.get() == mySession;
        if (current) lastOutputAt = System.currentTimeMillis();
        // Parse counter ditolak dulu supaya snapshot status yang ditulis
        // setelah baris HR memuat angka ditolak terbaru dari baris yang sama.
        Matcher r = REJECTED_LINE.matcher(line);
        if (r.find() && current) {
            try {
                lastRejected = Integer.parseInt(r.group(1));
            } catch (NumberFormatException ignored) {
            }
        }
        Matcher m = HR_LINE.matcher(line);
        if (m.find() && current && running) {
            try {
                lastHr = Integer.parseInt(m.group(1));
                lastFound = Integer.parseInt(m.group(2));
            } catch (NumberFormatException ignored) {
            }
            lastHrAt = System.currentTimeMillis();
            sessionMining = true;
            if (STATE_STARTING.equals(state)) state = STATE_MINING;
            lastError = "";
            updateNotification();
            StatusWriter.write(this);
        }
    }

    /**
     * Log append-only antar sesi (supaya alasan crash tetap ada setelah
     * auto-restart) dengan rotasi ke miner.log.1 saat melewati MAX_LOG_BYTES.
     */
    private synchronized void writeLogLine(String line) {
        File dir = getFilesDir();
        File f = new File(dir, LOG_FILE);
        try {
            if (f.length() > MAX_LOG_BYTES) {
                File prev = new File(dir, LOG_PREV);
                //noinspection ResultOfMethodCallIgnored
                if (prev.exists()) prev.delete();
                //noinspection ResultOfMethodCallIgnored
                f.renameTo(prev);
                f = new File(dir, LOG_FILE);
            }
            try (FileOutputStream out = new FileOutputStream(f, true)) {
                out.write((line + "\n").getBytes(StandardCharsets.UTF_8));
            }
        } catch (IOException ignored) {
        }
    }

    private void acquireWakeLock() {
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        if (pm == null) return;
        if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "xcb:miner");
        wakeLock.setReferenceCounted(false);
        wakeLock.acquire();
    }

    private void stopMining() {
        // Naikkan sesi lebih dulu supaya thread pump proses lama tidak
        // menjalankan pembersihan milik sesi baru.
        session.incrementAndGet();
        running = false;
        if (retryRunnable != null) {
            mainHandler.removeCallbacks(retryRunnable);
            retryRunnable = null;
        }
        if (livenessRunnable != null) {
            mainHandler.removeCallbacks(livenessRunnable);
            livenessRunnable = null;
        }
        Process p;
        synchronized (procLock) {
            p = process;
            process = null;
            pid = -1;
        }
        if (p != null) p.destroy();
        if (wakeLock != null && wakeLock.isHeld()) {
            wakeLock.release();
        }
        wakeLock = null;
        nextRetryAt = 0;
    }

    @Override
    public void onTaskRemoved(Intent rootIntent) {
        // Swipe dari recents: service foreground tetap hidup, tapi pasang
        // watchdog lagi kalau OEM membunuhnya.
        if (MinerConfig.miningDesired(this)) WatchdogReceiver.schedule(this);
        super.onTaskRemoved(rootIntent);
    }

    @Override
    public void onDestroy() {
        stopMining();
        appendLog("== service dihentikan ==");
        stopForeground(true);
        if (!STATE_ERROR.equals(state)) {
            state = STATE_STOPPED;
            startedAt = 0;
            lastHr = -1;
            lastError = "";
        }
        StatusWriter.write(this);
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private void updateNotification() {
        // Baris HR yang masih di buffer setelah Stop bisa memanggil ini lagi;
        // jangan hidupkan notifikasi "mining" untuk sesi yang sudah berhenti.
        if (!running) return;
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        nm.notify(NOTIFICATION_ID, buildNotification(notificationText()));
    }

    private String notificationText() {
        if (STATE_RESTARTING.equals(state)) {
            long wait = nextRetryAt > 0
                    ? Math.max(0, (nextRetryAt - System.currentTimeMillis() + 999) / 1000) : 0;
            return "Restart dalam " + wait + " dtk: " + lastError;
        }
        if (STATE_STARTING.equals(state)) return "Menyiapkan miner…";
        long ms = startedAt == 0 ? 0 : System.currentTimeMillis() - startedAt;
        String hr = lastHr < 0 ? "—" : String.valueOf(lastHr);
        return "HR " + hr + " H/s · " + lastFound + " share · "
                + LogParser.uptime(ms) + " · " + MinerConfig.worker(this);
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
