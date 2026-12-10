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

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.IOException;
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

    private View wizardView, dashboardView, settingsView;
    private LinearLayout walletStep, poolStep, threadsStep;
    private TextView stepLabel, walletError, wizardSummary;
    private EditText walletInput, customPoolInput, workerInput, threadsInput;
    private RadioGroup poolGroup;
    private CheckBox autoThreads;
    private Button backButton, nextButton;

    private TextView statusChip, hrValue, statsLine, poolValue, workerValue;
    private Button toggleButton;
    private TextView tabSummary, tabLog, summaryList, logText;
    private ScrollView summaryScroll, logScroll;
    private LinearLayout updateBanner;
    private TextView updateText;
    private Button updateButton;

    private TextView settingsWallet, settingsVersion, updateStatus;
    private RadioGroup settingsPoolGroup;
    private EditText settingsCustomPool, settingsWorker, settingsThreads;
    private CheckBox settingsAutoThreads;
    private Switch settingsAutostart;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);
        bindViews();
        wireListeners();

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
    }

    @Override
    protected void onPause() {
        handler.removeCallbacks(ticker);
        super.onPause();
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
        poolValue = findViewById(R.id.poolValue);
        workerValue = findViewById(R.id.workerValue);
        toggleButton = findViewById(R.id.toggleButton);
        updateBanner = findViewById(R.id.updateBanner);
        updateText = findViewById(R.id.updateText);
        updateButton = findViewById(R.id.updateButton);
        tabSummary = findViewById(R.id.tabSummary);
        tabLog = findViewById(R.id.tabLog);
        summaryList = findViewById(R.id.summaryList);
        logText = findViewById(R.id.logText);
        summaryScroll = findViewById(R.id.summaryScroll);
        logScroll = findViewById(R.id.logScroll);

        settingsWallet = findViewById(R.id.settingsWallet);
        settingsVersion = findViewById(R.id.settingsVersion);
        updateStatus = findViewById(R.id.updateStatus);
        settingsPoolGroup = findViewById(R.id.settingsPoolGroup);
        settingsCustomPool = findViewById(R.id.settingsCustomPool);
        settingsWorker = findViewById(R.id.settingsWorker);
        settingsThreads = findViewById(R.id.settingsThreads);
        settingsAutoThreads = findViewById(R.id.settingsAutoThreads);
        settingsAutostart = findViewById(R.id.settingsAutostart);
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
                startService(new Intent(this, MinerService.class)
                        .setAction(MinerService.ACTION_STOP));
            } else if (MinerConfig.setupDone(this)) {
                startMining();
            } else {
                prefillWizard();
                showWizard(STEP_WALLET);
            }
        });

        findViewById(R.id.settingsButton).setOnClickListener(v -> openSettings());
        findViewById(R.id.settingsBack).setOnClickListener(v -> showDashboard());
        findViewById(R.id.settingsSave).setOnClickListener(v -> saveSettings());
        findViewById(R.id.resetWizardButton).setOnClickListener(v -> {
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
            if (!validWallet(wallet)) {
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
            if (!validPool(pool)) {
                customPoolInput.setError("contoh: host:port");
                return;
            }
            step = STEP_THREADS;
            updateWizard();
            return;
        }
        String threads = resolveThreads(autoThreads, threadsInput);
        if (threads == null) return;
        MinerConfig.save(this, wizardPool(), normalizeWallet(walletInput.getText().toString().trim()),
                resolvedWorker(), threads);
        startMining();
        showDashboard();
    }

    private static final String BECH32_CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l";
    private static final String BASE58_ALPHABET =
            "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

    /**
     * bz1… (bech32, checksum BIP-173) atau legacy Base58Check `B…`
     * (25 byte: version + 20 payload + 4 checksum SHA256d). Checksum menangkap
     * alamat yang salah ketik sebelum tersimpan dan dipakai menambang.
     */
    private boolean validWallet(String w) {
        // bech32 BLOZ selalu >= 42 karakter, legacy Base58 26–35 karakter.
        // Ambang panjang memisahkan keduanya, jadi alamat legacy yang kebetulan
        // diawali "Bz1" tetap sampai ke validator Base58.
        if (w.length() >= 42) {
            return w.regionMatches(true, 0, "bz1", 0, 3) && bech32Valid(w);
        }
        if (w.length() >= 26 && w.length() <= 35 && w.startsWith("B")) {
            return base58CheckValid(w);
        }
        return false;
    }

    /** Simpan bech32 dalam bentuk huruf kecil kanonik; legacy B… apa adanya. */
    private static String normalizeWallet(String w) {
        // Legacy B… maksimal 35 karakter, jadi ambang 42 memisahkannya dari
        // alamat Base58 yang kebetulan diawali "Bz1".
        if (w.length() >= 42 && w.regionMatches(true, 0, "bz1", 0, 3)) {
            return w.toLowerCase();
        }
        return w;
    }

    /**
     * Aturan yang sama dengan validator bootstrap.sh: BIP-173/350 per versi
     * witness (v0 = bech32 const 1, v1+ = bech32m 0x2bc830a3) + struktur
     * program witness (v0 20/32 byte, v1 32 byte, versi lain 2–40 byte).
     */
    private boolean bech32Valid(String addr) {
        if (!addr.equals(addr.toLowerCase()) && !addr.equals(addr.toUpperCase())) {
            return false;
        }
        String s = addr.toLowerCase();
        int pos = s.lastIndexOf('1');
        if (pos < 1 || pos + 7 > s.length()) return false;
        String hrp = s.substring(0, pos);
        int dataLen = s.length() - pos - 1;
        if (dataLen < 6) return false;
        int[] data = new int[dataLen];
        for (int i = 0; i < dataLen; i++) {
            int v = BECH32_CHARSET.indexOf(s.charAt(pos + 1 + i));
            if (v < 0) return false;
            data[i] = v;
        }
        int witnessVersion = data[0];
        if (witnessVersion > 16) return false;
        int constant = witnessVersion == 0 ? 1 : 0x2bc830a3;
        int[] values = new int[hrp.length() * 2 + 1 + dataLen];
        int k = 0;
        for (int i = 0; i < hrp.length(); i++) values[k++] = hrp.charAt(i) >> 5;
        values[k++] = 0;
        for (int i = 0; i < hrp.length(); i++) values[k++] = hrp.charAt(i) & 31;
        for (int v : data) values[k++] = v;
        if (polymod(values) != constant) return false;
        // Program witness: data[1..dataLen-7]; 6 grup terakhir checksum.
        int acc = 0;
        int bits = 0;
        int progLen = 0;
        for (int i = 1; i < dataLen - 6; i++) {
            acc = (acc << 5) | data[i];
            bits += 5;
            while (bits >= 8) {
                bits -= 8;
                progLen++;
            }
        }
        if (bits >= 5 || ((acc << (8 - bits)) & 0xFF) != 0) return false;
        if (witnessVersion == 0) return progLen == 20 || progLen == 32;
        if (witnessVersion == 1) return progLen == 32;
        return progLen >= 2 && progLen <= 40;
    }

    private static int polymod(int[] values) {
        int[] gen = {0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3};
        int chk = 1;
        for (int v : values) {
            int top = chk >>> 25;
            chk = ((chk & 0x1ffffff) << 5) ^ v;
            for (int i = 0; i < 5; i++) {
                if (((top >>> i) & 1) != 0) chk ^= gen[i];
            }
        }
        return chk;
    }

    private boolean base58CheckValid(String w) {
        java.math.BigInteger n = java.math.BigInteger.ZERO;
        for (int i = 0; i < w.length(); i++) {
            int d = BASE58_ALPHABET.indexOf(w.charAt(i));
            if (d < 0) return false;
            n = n.multiply(java.math.BigInteger.valueOf(58))
                    .add(java.math.BigInteger.valueOf(d));
        }
        // BigInteger membuang nol di depan; Base58 memakai '1' sebagai byte 0x00.
        int zeros = 0;
        while (zeros < w.length() && w.charAt(zeros) == '1') zeros++;
        byte[] raw = n.toByteArray();
        int off = (raw.length > 1 && raw[0] == 0) ? 1 : 0;
        byte[] data = new byte[zeros + raw.length - off];
        System.arraycopy(raw, off, data, zeros, raw.length - off);
        if (data.length != 25) return false;
        try {
            java.security.MessageDigest md = java.security.MessageDigest.getInstance("SHA-256");
            byte[] h2 = md.digest(md.digest(java.util.Arrays.copyOfRange(data, 0, 21)));
            for (int i = 0; i < 4; i++) {
                if (h2[i] != data[21 + i]) return false;
            }
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * Aturan sama dengan splitHostPort() native, tetapi port wajib ditulis
     * (preset dan hint app memakai host:port). Menolak "host:notaport",
     * ":7170", "[]:7170", dan port di luar 1–65535.
     */
    private boolean validPool(String v) {
        if (v.isEmpty()) return false;
        if (v.startsWith("[")) {
            int close = v.indexOf(']');
            if (close <= 1) return false;
            if (close + 1 >= v.length() || v.charAt(close + 1) != ':') return false;
            return validPort(v.substring(close + 2));
        }
        int colon = v.indexOf(':');
        if (colon <= 0 || colon != v.lastIndexOf(':')) return false;
        return validPort(v.substring(colon + 1));
    }

    private boolean validPort(String s) {
        if (s.isEmpty()) return false;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') return false;
        }
        try {
            int p = Integer.parseInt(s);
            return p >= 1 && p <= 65535;
        } catch (NumberFormatException e) {
            return false;
        }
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
        return worker.isEmpty() ? MinerConfig.defaultWorker() : worker;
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
        refreshDashboard();
    }

    private void refreshDashboard() {
        if (dashboardView.getVisibility() != View.VISIBLE) return;
        String log = readLog();
        LogParser.Stats st = LogParser.parse(log);
        boolean running = MinerService.isRunning();

        hrValue.setText(st.hr >= 0 ? NumberFormat.getIntegerInstance().format(st.hr) : "—");
        long ms = running && MinerService.getStartedAt() > 0
                ? System.currentTimeMillis() - MinerService.getStartedAt() : 0;
        statsLine.setText(st.found + " share · " + st.rejected + " ditolak · "
                + (running ? LogParser.uptime(ms) : "berhenti"));

        if (running) {
            boolean ready = st.hr >= 0;
            statusChip.setText(ready ? "MINING" : "MENYIAPKAN");
            statusChip.setTextColor(getColor(ready ? R.color.green : R.color.accent));
        } else {
            statusChip.setText("BERHENTI");
            statusChip.setTextColor(getColor(R.color.red));
        }
        toggleButton.setText(running ? "Stop mining" : "Mulai mining");
        poolValue.setText(MinerConfig.pool(this));
        workerValue.setText(MinerConfig.worker(this));

        if (showLog) {
            // Ikuti log hanya kalau pengguna sedang di dasar; kalau sedang
            // membaca riwayat di atas, jangan lompat ke bawah tiap detik.
            boolean follow = !logScroll.canScrollVertically(1);
            logText.setText(log.isEmpty() ? "Belum ada log." : log);
            if (follow) scrollToBottom(logScroll);
        } else {
            boolean follow = !summaryScroll.canScrollVertically(1);
            summaryList.setText(summaryText(log));
            if (follow) scrollToBottom(summaryScroll);
        }
    }

    private String summaryText(String log) {
        List<String> events = LogParser.events(log, 80);
        if (events.isEmpty()) return "Belum ada aktivitas.";
        StringBuilder sb = new StringBuilder();
        for (String e : events) sb.append("• ").append(e).append('\n');
        return sb.toString().trim();
    }

    private void scrollToBottom(ScrollView view) {
        view.post(() -> view.fullScroll(View.FOCUS_DOWN));
    }

    private String readLog() {
        File f = new File(getFilesDir(), MinerService.LOG_FILE);
        if (!f.exists()) return "";
        StringBuilder sb = new StringBuilder();
        try (BufferedReader br = new BufferedReader(new FileReader(f))) {
            String line;
            while ((line = br.readLine()) != null) sb.append(line).append('\n');
        } catch (IOException ignored) {
        }
        return sb.toString();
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
        settingsWorker.setText(MinerConfig.worker(this));
        String threads = MinerConfig.threads(this);
        settingsAutoThreads.setChecked(threads.isEmpty());
        settingsThreads.setText(threads);
        settingsThreads.setVisibility(threads.isEmpty() ? View.GONE : View.VISIBLE);
        settingsAutostart.setChecked(MinerConfig.autostart(this));
        selectPool(settingsPoolGroup, MinerConfig.pool(this));
        settingsVersion.setText(getString(R.string.version_fmt, versionName()));
        updateStatus.setText("");
        wizardView.setVisibility(View.GONE);
        dashboardView.setVisibility(View.GONE);
        settingsView.setVisibility(View.VISIBLE);
    }

    private void saveSettings() {
        String pool = settingsPool();
        if (!validPool(pool)) {
            settingsCustomPool.setError("contoh: host:port");
            return;
        }
        String worker = settingsWorker.getText().toString().trim();
        if (worker.isEmpty()) worker = MinerConfig.defaultWorker();
        String threads = resolveThreads(settingsAutoThreads, settingsThreads);
        if (threads == null) return;
        MinerConfig.save(this, pool, MinerConfig.wallet(this), worker, threads);
        MinerConfig.setAutostart(this, settingsAutostart.isChecked());
        boolean running = MinerService.isRunning();
        Toast.makeText(this, running
                ? "Tersimpan — restart mining untuk menerapkan"
                : "Tersimpan", Toast.LENGTH_SHORT).show();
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
        int n;
        try {
            n = Integer.parseInt(text);
        } catch (NumberFormatException e) {
            n = -1;
        }
        if (n < 1 || n > 4096) {
            input.setError("isi 1-4096");
            return null;
        }
        return String.valueOf(n);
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
