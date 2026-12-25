package com.xcb.miner;

import android.Manifest;
import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.ImageButton;
import android.widget.LinearLayout;
import android.widget.RadioGroup;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.text.NumberFormat;
import java.util.List;

/**
 * Wizard 3 langkah untuk setup pertama, lalu dashboard mining (HR, share,
 * uptime, log) dan layar pengaturan.
 */
public class MainActivity extends Activity {
    private static final int STEP_WALLET = 0;
    private static final int STEP_POOL = 1;
    private static final int STEP_THREADS = 2;

    // Log dibaca inkremental (hanya byte baru), bukan seluruh file tiap detik.
    private static final int MAX_LOG_READ = 128 * 1024;
    private static final int MAX_LOG_DISPLAY = 64 * 1024;
    private static final int MAX_EVENTS = 80;

    private int step = STEP_WALLET;
    private boolean showLog = false;
    private String updateUrl;
    private boolean checkingUpdate;
    private boolean manualUpdateStatus;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable ticker = new Runnable() {
        @Override
        public void run() {
            refreshDashboard();
            handler.postDelayed(this, 1000);
        }
    };

    private long logOffset = -1;
    private long logIno = -1;
    private String logPending = "";
    private final StringBuilder logDisplay = new StringBuilder();
    private final LogParser.Accumulator logAcc = new LogParser.Accumulator(MAX_EVENTS);
    private String lastLogShown;
    private String lastSummaryShown;

    private View wizardView, dashboardView, settingsView;
    private LinearLayout walletStep, poolStep, threadsStep;
    private TextView stepLabel, walletError, wizardSummary;
    private EditText walletInput, customPoolInput, workerInput, threadsInput;
    private RadioGroup poolGroup;
    private CheckBox autoThreads;
    private Button backButton, nextButton;

    private TextView statusChip, hrValue, statsLine, errorLine, poolValue, workerValue;
    private Button toggleButton;
    private TextView tabSummary, tabLog, summaryList, logText;
    private ScrollView summaryScroll, logScroll;
    private LinearLayout updateBanner, permBanner;
    private TextView updateText;
    private Button updateButton, permButton;

    private EditText settingsWallet, settingsCustomPool, settingsWorker, settingsThreads;
    private TextView settingsWalletError, settingsVersion, updateStatus, batteryStatus;
    private RadioGroup settingsPoolGroup;
    private CheckBox settingsAutoThreads;
    private Switch settingsAutostart, settingsHidden;
    private Button batteryButton, copyLogButton;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);
        bindViews();
        wireListeners();
        MinerConfig.applyHidden(this);

        if (MinerConfig.setupDone(this)) {
            showDashboard();
        } else {
            prefillWizard();
            showWizard(STEP_WALLET);
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        handler.removeCallbacks(ticker);
        handler.post(ticker);
        if (dashboardView.getVisibility() == View.VISIBLE) maybeCheckUpdate();
        if (settingsView.getVisibility() == View.VISIBLE) updateBatteryStatus();
        StatusWriter.write(this);
    }

    @Override
    protected void onPause() {
        handler.removeCallbacks(ticker);
        super.onPause();
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions,
                                           int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        refreshDashboard();
    }

    private void bindViews() {
        wizardView = findViewById(R.id.wizardView);
        dashboardView = findViewById(R.id.dashboardView);
        settingsView = findViewById(R.id.settingsView);

        stepLabel = findViewById(R.id.stepLabel);
        walletStep = findViewById(R.id.walletStep);
        poolStep = findViewById(R.id.poolStep);
        threadsStep = findViewById(R.id.threadsStep);
        walletInput = findViewById(R.id.walletInput);
        walletError = findViewById(R.id.walletError);
        customPoolInput = findViewById(R.id.customPoolInput);
        workerInput = findViewById(R.id.workerInput);
        threadsInput = findViewById(R.id.threadsInput);
        autoThreads = findViewById(R.id.autoThreads);
        poolGroup = findViewById(R.id.poolGroup);
        wizardSummary = findViewById(R.id.wizardSummary);
        backButton = findViewById(R.id.backButton);
        nextButton = findViewById(R.id.nextButton);

        statusChip = findViewById(R.id.statusChip);
        hrValue = findViewById(R.id.hrValue);
        statsLine = findViewById(R.id.statsLine);
        errorLine = findViewById(R.id.errorLine);
        poolValue = findViewById(R.id.poolValue);
        workerValue = findViewById(R.id.workerValue);
        toggleButton = findViewById(R.id.toggleButton);
        updateBanner = findViewById(R.id.updateBanner);
        updateText = findViewById(R.id.updateText);
        updateButton = findViewById(R.id.updateButton);
        permBanner = findViewById(R.id.permBanner);
        permButton = findViewById(R.id.permButton);
        tabSummary = findViewById(R.id.tabSummary);
        tabLog = findViewById(R.id.tabLog);
        summaryList = findViewById(R.id.summaryList);
        logText = findViewById(R.id.logText);
        summaryScroll = findViewById(R.id.summaryScroll);
        logScroll = findViewById(R.id.logScroll);

        settingsWallet = findViewById(R.id.settingsWallet);
        settingsWalletError = findViewById(R.id.settingsWalletError);
        settingsVersion = findViewById(R.id.settingsVersion);
        updateStatus = findViewById(R.id.updateStatus);
        settingsPoolGroup = findViewById(R.id.settingsPoolGroup);
        settingsCustomPool = findViewById(R.id.settingsCustomPool);
        settingsWorker = findViewById(R.id.settingsWorker);
        settingsThreads = findViewById(R.id.settingsThreads);
        settingsAutoThreads = findViewById(R.id.settingsAutoThreads);
        settingsAutostart = findViewById(R.id.settingsAutostart);
        settingsHidden = findViewById(R.id.settingsHidden);
        batteryStatus = findViewById(R.id.batteryStatus);
        batteryButton = findViewById(R.id.batteryButton);
        copyLogButton = findViewById(R.id.copyLogButton);
    }

    private void wireListeners() {
        findViewById(R.id.pasteButton).setOnClickListener(v -> pasteWallet());
        poolGroup.setOnCheckedChangeListener((g, id) ->
                customPoolInput.setVisibility(id == R.id.poolCustom ? View.VISIBLE : View.GONE));
        autoThreads.setOnCheckedChangeListener((b, checked) ->
                threadsInput.setVisibility(checked ? View.GONE : View.VISIBLE));
        backButton.setOnClickListener(v -> {
            if (step > STEP_WALLET) {
                step--;
                updateWizard();
            }
        });
        nextButton.setOnClickListener(v -> onNext());

        toggleButton.setOnClickListener(v -> {
            if (MinerService.isRunning()) {
                MinerService.requestStop(this);
            } else if (MinerConfig.setupDone(this)) {
                startMining();
            } else {
                prefillWizard();
                showWizard(STEP_WALLET);
            }
        });
        permButton.setOnClickListener(v -> {
            if (Build.VERSION.SDK_INT >= 33) {
                requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 1);
            }
        });

        findViewById(R.id.settingsButton).setOnClickListener(v -> openSettings());
        findViewById(R.id.settingsBack).setOnClickListener(v -> showDashboard());
        findViewById(R.id.settingsSave).setOnClickListener(v -> saveSettings());
        findViewById(R.id.resetWizardButton).setOnClickListener(v -> {
            // Wizard ulang berarti konfigurasi lama tidak dipakai lagi; hentikan
            // mining dulu supaya tidak ada proses yatim dengan wallet lama.
            MinerService.requestStop(this);
            MinerConfig.clearSetup(this);
            prefillWizard();
            showWizard(STEP_WALLET);
        });
        settingsPoolGroup.setOnCheckedChangeListener((g, id) ->
                settingsCustomPool.setVisibility(
                        id == R.id.settingsPoolCustom ? View.VISIBLE : View.GONE));
        settingsAutoThreads.setOnCheckedChangeListener((b, checked) ->
                settingsThreads.setVisibility(checked ? View.GONE : View.VISIBLE));
        findViewById(R.id.checkUpdateButton).setOnClickListener(v -> checkUpdate(true));
        batteryButton.setOnClickListener(v -> openBatterySettings());
        copyLogButton.setOnClickListener(v -> copyLog());

        tabSummary.setOnClickListener(v -> setTab(false));
        tabLog.setOnClickListener(v -> setTab(true));
        updateButton.setOnClickListener(v -> {
            if (updateUrl != null) {
                startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(updateUrl)));
            }
        });
    }

    // ---------------------------------------------------------------- wizard

    private void prefillWizard() {
        String wallet = MinerConfig.wallet(this);
        if (!wallet.isEmpty()) walletInput.setText(wallet);
        workerInput.setText(MinerConfig.worker(this));
        selectPool(poolGroup, MinerConfig.pool(this));
        String threads = MinerConfig.threads(this);
        autoThreads.setChecked(threads.isEmpty());
        threadsInput.setVisibility(threads.isEmpty() ? View.GONE : View.VISIBLE);
        threadsInput.setText(threads);
        walletError.setVisibility(View.GONE);
        step = STEP_WALLET;
    }

    private void showWizard(int newStep) {
        step = newStep;
        wizardView.setVisibility(View.VISIBLE);
        dashboardView.setVisibility(View.GONE);
        settingsView.setVisibility(View.GONE);
        updateWizard();
    }

    private void updateWizard() {
        walletStep.setVisibility(step == STEP_WALLET ? View.VISIBLE : View.GONE);
        poolStep.setVisibility(step == STEP_POOL ? View.VISIBLE : View.GONE);
        threadsStep.setVisibility(step == STEP_THREADS ? View.VISIBLE : View.GONE);
        stepLabel.setText("Langkah " + (step + 1) + " dari 3");
        backButton.setVisibility(step == STEP_WALLET ? View.INVISIBLE : View.VISIBLE);
        nextButton.setText(step == STEP_THREADS ? "Mulai mining" : "Lanjut");
        if (step == STEP_THREADS) wizardSummary.setText(buildSummary());
    }

    private String buildSummary() {
        String wallet = walletInput.getText().toString().trim();
        String shown = wallet.length() > 16
                ? wallet.substring(0, 10) + "…" + wallet.substring(wallet.length() - 6)
                : wallet;
        String threads = autoThreads.isChecked() ? "otomatis"
                : threadsInput.getText().toString().trim();
        return "Wallet   " + shown + "\n"
                + "Pool     " + wizardPool() + "\n"
                + "Worker   " + resolvedWorker() + "\n"
                + "Threads  " + threads;
    }

    private void onNext() {
        if (step == STEP_WALLET) {
            String wallet = walletInput.getText().toString().trim();
            if (!Validate.validWallet(wallet)) {
                walletError.setVisibility(View.VISIBLE);
                return;
            }
            walletError.setVisibility(View.GONE);
            step = STEP_POOL;
            updateWizard();
            return;
        }
        if (step == STEP_POOL) {
            String pool = wizardPool();
            if (!Validate.validPool(pool)) {
                customPoolInput.setError("contoh: host:port");
                return;
            }
            if (!Validate.validWorker(resolvedWorker())) {
                workerInput.setError("huruf/angka/-_. maks 32");
                return;
            }
            step = STEP_THREADS;
            updateWizard();
            return;
        }
        String threads = resolveThreads(autoThreads, threadsInput);
        if (threads == null) return;
        MinerConfig.save(this, wizardPool(),
                Validate.normalizeWallet(walletInput.getText().toString().trim()),
                resolvedWorker(), threads);
        startMining();
        showDashboard();
    }

    private String wizardPool() {
        int id = poolGroup.getCheckedRadioButtonId();
        if (id == R.id.poolCustom) return customPoolInput.getText().toString().trim();
        if (id == R.id.poolAsia) return MinerConfig.POOL_PRESETS[1][1];
        if (id == R.id.poolNa) return MinerConfig.POOL_PRESETS[2][1];
        if (id == R.id.poolOfficial) return MinerConfig.POOL_PRESETS[3][1];
        return MinerConfig.POOL_PRESETS[0][1];
    }

    private String resolvedWorker() {
        String worker = workerInput.getText().toString().trim();
        return worker.isEmpty() ? MinerConfig.defaultWorker(this) : worker;
    }

    private void pasteWallet() {
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null || !cm.hasPrimaryClip()) return;
        ClipData clip = cm.getPrimaryClip();
        if (clip == null || clip.getItemCount() == 0) return;
        CharSequence text = clip.getItemAt(0).coerceToText(this);
        if (text != null) walletInput.setText(text.toString().trim());
    }

    // ------------------------------------------------------------- dashboard

    private void showDashboard() {
        wizardView.setVisibility(View.GONE);
        settingsView.setVisibility(View.GONE);
        dashboardView.setVisibility(View.VISIBLE);
        refreshDashboard();
        maybeCheckUpdate();
    }

    private void setTab(boolean log) {
        showLog = log;
        tabSummary.setTextColor(getColor(log ? R.color.muted : R.color.accent));
        tabSummary.setTypeface(null, log ? Typeface.NORMAL : Typeface.BOLD);
        tabLog.setTextColor(getColor(log ? R.color.accent : R.color.muted));
        tabLog.setTypeface(null, log ? Typeface.BOLD : Typeface.NORMAL);
        summaryScroll.setVisibility(log ? View.GONE : View.VISIBLE);
        logScroll.setVisibility(log ? View.VISIBLE : View.GONE);
        // Tab yang baru terlihat bisa tertinggal dari update yang sudah
        // dikonsumsi saat tab lain tampil; paksa render ulang.
        lastLogShown = null;
        lastSummaryShown = null;
        refreshDashboard();
    }

    private void refreshDashboard() {
        if (dashboardView.getVisibility() != View.VISIBLE) return;
        boolean logChanged = syncLog();
        LogParser.Stats st = logAcc.stats;
        String state = MinerService.getState();
        boolean active = MinerService.isRunning();

        hrValue.setText(st.hr >= 0 ? NumberFormat.getIntegerInstance().format(st.hr) : "—");
        long ms = active && MinerService.getStartedAt() > 0
                ? System.currentTimeMillis() - MinerService.getStartedAt() : 0;
        statsLine.setText(st.found + " share · " + st.rejected + " ditolak · "
                + (active ? LogParser.uptime(ms) : "berhenti"));

        if (MinerService.STATE_MINING.equals(state)) {
            statusChip.setText("MINING");
            statusChip.setTextColor(getColor(R.color.green));
        } else if (MinerService.STATE_STARTING.equals(state)) {
            statusChip.setText("MENYIAPKAN");
            statusChip.setTextColor(getColor(R.color.accent));
        } else if (MinerService.STATE_RESTARTING.equals(state)) {
            statusChip.setText("MENYAMBUNG");
            statusChip.setTextColor(getColor(R.color.accent));
        } else if (MinerService.STATE_ERROR.equals(state)) {
            statusChip.setText("GAGAL");
            statusChip.setTextColor(getColor(R.color.red));
        } else {
            statusChip.setText("BERHENTI");
            statusChip.setTextColor(getColor(R.color.red));
        }

        String err = MinerService.getLastError();
        if (MinerService.STATE_RESTARTING.equals(state)) {
            long wait = MinerService.getNextRetryAt() > 0
                    ? Math.max(0, (MinerService.getNextRetryAt()
                    - System.currentTimeMillis() + 999) / 1000) : 0;
            errorLine.setTextColor(getColor(R.color.accent));
            errorLine.setText("Restart dalam " + wait + " dtk · " + err
                    + " · percobaan " + MinerService.getRestarts());
            errorLine.setVisibility(View.VISIBLE);
        } else if (err != null && !err.isEmpty()) {
            errorLine.setTextColor(getColor(R.color.red));
            errorLine.setText(err);
            errorLine.setVisibility(View.VISIBLE);
        } else {
            errorLine.setVisibility(View.GONE);
        }

        toggleButton.setText(active ? "Stop mining" : "Mulai mining");
        poolValue.setText(MinerConfig.pool(this));
        workerValue.setText(MinerConfig.worker(this));

        boolean needPerm = Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED;
        permBanner.setVisibility(needPerm ? View.VISIBLE : View.GONE);

        if (showLog) {
            if (logChanged || lastLogShown == null) {
                String text = logDisplay.length() == 0 ? "Belum ada log." : logDisplay.toString();
                lastLogShown = text;
                // Ikuti log hanya kalau pengguna sedang di dasar; kalau sedang
                // membaca riwayat di atas, jangan lompat ke bawah tiap detik.
                boolean follow = !logScroll.canScrollVertically(1);
                logText.setText(text);
                if (follow) scrollToBottom(logScroll);
            }
        } else if (logChanged || lastSummaryShown == null) {
            String text = summaryText(logAcc.events());
            lastSummaryShown = text;
            boolean follow = !summaryScroll.canScrollVertically(1);
            summaryList.setText(text);
            if (follow) scrollToBottom(summaryScroll);
        }
    }

    /**
     * Baca hanya byte baru dari miner.log (offset disimpan), lalu feed baris
     * lengkap ke Accumulator. Jika file dirotasi/dipotong, mulai dari awal.
     * Mengembalikan true bila tampilan log berubah.
     */
    private boolean syncLog() {
        File f = new File(getFilesDir(), MinerService.LOG_FILE);
        if (!f.exists()) {
            if (logOffset >= 0) {
                resetLog();
                return true;
            }
            return false;
        }
        long len = f.length();
        long ino = fileIno(f);
        boolean changed = false;
        // Rotasi mengganti miner.log dengan file baru (inode beda); cek inode
        // supaya file pengganti yang sudah lebih panjang dari offset lama
        // tetap dibaca dari awal. Panjang < offset menangani pemotongan file.
        boolean replaced = logOffset >= 0
                && ((logIno >= 0 && ino >= 0 && ino != logIno) || len < logOffset);
        if (logOffset < 0 || replaced) {
            resetLog();
            long start = replaced ? 0 : Math.max(0, len - MAX_LOG_READ);
            if (start > 0) {
                try (RandomAccessFile raf = new RandomAccessFile(f, "r")) {
                    raf.seek(start);
                    int b;
                    while ((b = raf.read()) >= 0 && b != '\n') {
                        // buang potongan baris pertama
                    }
                    start = raf.getFilePointer();
                } catch (IOException e) {
                    start = 0;
                }
            }
            logOffset = start;
            logIno = ino;
            changed = true;
        } else if (ino >= 0) {
            logIno = ino;
        }
        if (len <= logOffset) return changed;
        int want = (int) Math.min(len - logOffset, MAX_LOG_READ);
        byte[] buf = new byte[want];
        int n = 0;
        try (RandomAccessFile raf = new RandomAccessFile(f, "r")) {
            raf.seek(logOffset);
            while (n < want) {
                int r = raf.read(buf, n, want - n);
                if (r < 0) break;
                n += r;
            }
        } catch (IOException e) {
            return changed;
        }
        if (n <= 0) return changed;
        logOffset += n;
        changed = true;
        logPending += new String(buf, 0, n, StandardCharsets.UTF_8);
        int nl;
        while ((nl = logPending.indexOf('\n')) >= 0) {
            String line = logPending.substring(0, nl);
            logPending = logPending.substring(nl + 1);
            logDisplay.append(line).append('\n');
            logAcc.feedLine(line);
        }
        if (logPending.length() > 8192) {
            logDisplay.append(logPending).append('\n');
            logAcc.feedLine(logPending);
            logPending = "";
        }
        if (logDisplay.length() > MAX_LOG_DISPLAY) {
            int cut = logDisplay.length() - MAX_LOG_DISPLAY;
            int next = logDisplay.indexOf("\n", cut);
            if (next >= 0) cut = next + 1;
            logDisplay.delete(0, cut);
        }
        return changed;
    }

    private void resetLog() {
        logOffset = 0;
        logIno = -1;
        logPending = "";
        logDisplay.setLength(0);
        logAcc.clear();
        lastLogShown = null;
        lastSummaryShown = null;
    }

    /** Inode file log (0 bila tidak tersedia) untuk mendeteksi rotasi. */
    private static long fileIno(File f) {
        try {
            return android.system.Os.stat(f.getAbsolutePath()).st_ino;
        } catch (Exception e) {
            return -1;
        }
    }

    private String summaryText(List<String> events) {
        if (events.isEmpty()) return "Belum ada aktivitas.";
        StringBuilder sb = new StringBuilder();
        for (String e : events) sb.append("• ").append(e).append('\n');
        return sb.toString().trim();
    }

    private void scrollToBottom(ScrollView view) {
        view.post(() -> view.fullScroll(View.FOCUS_DOWN));
    }

    private String readLogTail(int maxBytes) {
        File f = new File(getFilesDir(), MinerService.LOG_FILE);
        if (!f.exists()) return "";
        try (RandomAccessFile raf = new RandomAccessFile(f, "r")) {
            long len = raf.length();
            long start = Math.max(0, len - maxBytes);
            raf.seek(start);
            byte[] b = new byte[(int) (len - start)];
            int n = raf.read(b);
            if (n <= 0) return "";
            String s = new String(b, 0, n, StandardCharsets.UTF_8);
            if (start > 0) {
                int nl = s.indexOf('\n');
                if (nl >= 0) s = s.substring(nl + 1);
            }
            return s;
        } catch (IOException e) {
            return "";
        }
    }

    private void copyLog() {
        String log = readLogTail(200 * 1024);
        if (log.isEmpty()) {
            Toast.makeText(this, "Log kosong", Toast.LENGTH_SHORT).show();
            return;
        }
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null) return;
        cm.setPrimaryClip(ClipData.newPlainText("bloz-miner-log", log));
        Toast.makeText(this, "Log disalin (" + log.length() + " karakter)",
                Toast.LENGTH_SHORT).show();
    }

    private void startMining() {
        // Android 13+ menyembunyikan notifikasi (termasuk notifikasi service
        // foreground) sampai izin POST_NOTIFICATIONS diberikan. targetSdk 28
        // tidak memunculkan dialog otomatis di semua perangkat, jadi minta
        // eksplisit; service tetap jalan walau izin ditolak.
        if (Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                        != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 1);
        }
        Intent i = MinerService.buildStartIntent(this,
                MinerConfig.pool(this), MinerConfig.wallet(this),
                MinerConfig.worker(this), MinerConfig.threads(this));
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i);
        else startService(i);
    }

    // -------------------------------------------------------------- settings

    private void openSettings() {
        settingsWallet.setText(MinerConfig.wallet(this));
        settingsWalletError.setVisibility(View.GONE);
        settingsWorker.setText(MinerConfig.worker(this));
        String threads = MinerConfig.threads(this);
        settingsAutoThreads.setChecked(threads.isEmpty());
        settingsThreads.setText(threads);
        settingsThreads.setVisibility(threads.isEmpty() ? View.GONE : View.VISIBLE);
        settingsAutostart.setChecked(MinerConfig.autostart(this));
        settingsHidden.setChecked(MinerConfig.hidden(this));
        selectPool(settingsPoolGroup, MinerConfig.pool(this));
        settingsVersion.setText(getString(R.string.version_fmt, versionName()));
        updateStatus.setText("");
        updateBatteryStatus();
        wizardView.setVisibility(View.GONE);
        dashboardView.setVisibility(View.GONE);
        settingsView.setVisibility(View.VISIBLE);
    }

    private void saveSettings() {
        String wallet = settingsWallet.getText().toString().trim();
        if (!Validate.validWallet(wallet)) {
            settingsWalletError.setVisibility(View.VISIBLE);
            return;
        }
        settingsWalletError.setVisibility(View.GONE);
        wallet = Validate.normalizeWallet(wallet);
        String pool = settingsPool();
        if (!Validate.validPool(pool)) {
            settingsCustomPool.setError("contoh: host:port");
            return;
        }
        String worker = settingsWorker.getText().toString().trim();
        if (worker.isEmpty()) worker = MinerConfig.defaultWorker(this);
        if (!Validate.validWorker(worker)) {
            settingsWorker.setError("huruf/angka/-_. maks 32");
            return;
        }
        String threads = resolveThreads(settingsAutoThreads, settingsThreads);
        if (threads == null) return;
        boolean wasRunning = MinerService.isRunning();
        MinerConfig.save(this, pool, wallet, worker, threads);
        MinerConfig.setAutostart(this, settingsAutostart.isChecked());
        MinerConfig.setHidden(this, settingsHidden.isChecked());
        if (wasRunning) {
            // Terapkan konfigurasi baru sekarang juga: service menghentikan
            // sesi lama lalu mulai sesi baru dengan wallet/pool/worker baru.
            startMining();
            Toast.makeText(this, "Tersimpan — mining dimulai ulang", Toast.LENGTH_SHORT).show();
        } else {
            Toast.makeText(this, "Tersimpan", Toast.LENGTH_SHORT).show();
        }
        showDashboard();
    }

    private String settingsPool() {
        int id = settingsPoolGroup.getCheckedRadioButtonId();
        if (id == R.id.settingsPoolCustom) {
            return settingsCustomPool.getText().toString().trim();
        }
        if (id == R.id.settingsPoolAsia) return MinerConfig.POOL_PRESETS[1][1];
        if (id == R.id.settingsPoolNa) return MinerConfig.POOL_PRESETS[2][1];
        if (id == R.id.settingsPoolOfficial) return MinerConfig.POOL_PRESETS[3][1];
        return MinerConfig.POOL_PRESETS[0][1];
    }

    private void selectPool(RadioGroup group, String pool) {
        int idEu = group == poolGroup ? R.id.poolEu : R.id.settingsPoolEu;
        int idAsia = group == poolGroup ? R.id.poolAsia : R.id.settingsPoolAsia;
        int idNa = group == poolGroup ? R.id.poolNa : R.id.settingsPoolNa;
        int idOfficial = group == poolGroup ? R.id.poolOfficial : R.id.settingsPoolOfficial;
        int idCustom = group == poolGroup ? R.id.poolCustom : R.id.settingsPoolCustom;
        EditText custom = group == poolGroup ? customPoolInput : settingsCustomPool;

        if (MinerConfig.POOL_PRESETS[1][1].equals(pool)) group.check(idAsia);
        else if (MinerConfig.POOL_PRESETS[2][1].equals(pool)) group.check(idNa);
        else if (MinerConfig.POOL_PRESETS[3][1].equals(pool)) group.check(idOfficial);
        else if (MinerConfig.POOL_PRESETS[0][1].equals(pool)) group.check(idEu);
        else {
            custom.setText(pool);
            group.check(idCustom);
            custom.setVisibility(View.VISIBLE);
        }
    }

    private String resolveThreads(CheckBox auto, EditText input) {
        if (auto.isChecked()) return "";
        String text = input.getText().toString().trim();
        if (text.isEmpty() || !Validate.validThreads(text)) {
            input.setError("isi 1-4096");
            return null;
        }
        return text;
    }

    private void updateBatteryStatus() {
        boolean ok = StatusWriter.batteryWhitelisted(this);
        batteryStatus.setText(ok
                ? "Optimasi baterai: nonaktif (aplikasi dikecualikan)"
                : "Optimasi baterai: aktif — Doze bisa menunda mining di latar belakang");
        batteryButton.setText(ok ? "Sudah dikecualikan" : "Kecualikan dari optimasi baterai");
        batteryButton.setEnabled(!ok);
        batteryButton.setAlpha(ok ? 0.5f : 1f);
    }

    private void openBatterySettings() {
        if (StatusWriter.batteryWhitelisted(this)) {
            updateBatteryStatus();
            return;
        }
        try {
            startActivity(new Intent(
                    android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:" + getPackageName())));
        } catch (Exception e) {
            try {
                startActivity(new Intent(
                        android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS));
            } catch (Exception ignored) {
                Toast.makeText(this,
                        "Buka Pengaturan → Baterai → Optimasi baterai",
                        Toast.LENGTH_LONG).show();
            }
        }
    }

    private String versionName() {
        try {
            PackageInfo pi = getPackageManager().getPackageInfo(getPackageName(), 0);
            return pi.versionName == null ? "—" : pi.versionName;
        } catch (Exception e) {
            return "—";
        }
    }

    // ---------------------------------------------------------------- update

    private void maybeCheckUpdate() {
        restoreUpdateBanner();
        long last = MinerConfig.lastUpdateCheck(this);
        if (System.currentTimeMillis() - last < 6L * 60 * 60 * 1000) return;
        checkUpdate(false);
    }

    /** Tampilkan lagi update yang sudah ditemukan (activity bisa re-create). */
    private void restoreUpdateBanner() {
        String version = MinerConfig.updateVersion(this);
        String url = MinerConfig.updateUrl(this);
        if (version.isEmpty() || url.isEmpty()) return;
        if (!UpdateChecker.newer(version, versionName())) {
            // Versi itu sudah terpasang (mis. APK baru): bersihkan cache.
            MinerConfig.setUpdate(this, "", "");
            updateBanner.setVisibility(View.GONE);
            return;
        }
        updateUrl = url;
        updateBanner.setVisibility(View.VISIBLE);
        updateText.setText("Versi baru " + version + " tersedia");
    }

    private void checkUpdate(boolean manual) {
        if (manual) {
            manualUpdateStatus = true;
            updateStatus.setText("Memeriksa…");
        }
        // showDashboard() dan onResume() bisa sama-sama memanggil dalam satu
        // pembukaan; jangan kirim dua request GitHub untuk satu jendela cek.
        if (checkingUpdate) return;
        checkingUpdate = true;
        UpdateChecker.check(this, (update, ok) -> {
            checkingUpdate = false;
            boolean report = manualUpdateStatus;
            manualUpdateStatus = false;
            if (!ok) {
                // Jaringan/HTTP gagal: jangan catat waktu, jangan klaim
                // "versi terbaru", dan biarkan percobaan berikutnya jalan.
                if (report) updateStatus.setText("Gagal memeriksa update.");
                return;
            }
            MinerConfig.setLastUpdateCheck(this, System.currentTimeMillis());
            if (update == null) {
                MinerConfig.setUpdate(this, "", "");
                updateBanner.setVisibility(View.GONE);
                if (report) updateStatus.setText("Sudah versi terbaru.");
                return;
            }
            updateUrl = update.url;
            MinerConfig.setUpdate(this, update.version, update.url);
            updateBanner.setVisibility(View.VISIBLE);
            updateText.setText("Versi baru " + update.version + " tersedia");
            if (report) updateStatus.setText("Tersedia " + update.version);
        });
    }
}
