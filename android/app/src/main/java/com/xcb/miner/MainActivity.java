package com.xcb.miner;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Typeface;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.IOException;

/** Layar tunggal: wallet/pool/worker, tombol start/stop, dan log miner. */
public class MainActivity extends Activity {
    private EditText walletInput;
    private EditText poolInput;
    private EditText workerInput;
    private EditText threadsInput;
    private Button toggleButton;
    private TextView logView;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private boolean mining = false;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(24, 24, 24, 24);

        poolInput = addField(root, "Pool", "eu.rplant.xyz:7170", InputType.TYPE_CLASS_TEXT);
        walletInput = addField(root, "Wallet", "", InputType.TYPE_CLASS_TEXT);
        workerInput = addField(root, "Worker", "apk", InputType.TYPE_CLASS_TEXT);
        threadsInput = addField(root, "Threads (kosong = auto)", "",
                InputType.TYPE_CLASS_NUMBER);
        threadsInput.setHint("auto");

        toggleButton = new Button(this);
        toggleButton.setText("Start mining BLOZ");
        toggleButton.setOnClickListener(this::onToggle);
        root.addView(toggleButton);

        logView = new TextView(this);
        logView.setTypeface(Typeface.MONOSPACE);
        logView.setTextSize(11);
        logView.setPadding(0, 16, 0, 0);

        ScrollView scroll = new ScrollView(this);
        scroll.addView(logView);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f);
        root.addView(scroll, lp);

        setContentView(root);
        handler.postDelayed(this::refreshLog, 500);
    }

    @Override
    protected void onResume() {
        super.onResume();
        // Activity bisa di-recreate (rotasi/buka ulang) sementara service tetap
        // jalan — jangan percaya flag lokal, baca status service.
        setMining(MinerService.isRunning());
    }

    @Override
    protected void onDestroy() {
        // Hentikan polling: kalau tidak, callback terus mem-post dirinya sendiri
        // dan menahan Activity lama beserta view-nya.
        handler.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    private EditText addField(LinearLayout root, String label, String value, int inputType) {
        TextView tv = new TextView(this);
        tv.setText(label);
        tv.setPadding(0, 12, 0, 0);
        root.addView(tv);
        EditText et = new EditText(this);
        et.setSingleLine(true);
        et.setInputType(inputType);
        et.setText(value);
        root.addView(et);
        return et;
    }

    private void onToggle(View v) {
        if (mining) {
            Intent i = new Intent(this, MinerService.class);
            i.setAction(MinerService.ACTION_STOP);
            startService(i);
            setMining(false);
            return;
        }
        String wallet = walletInput.getText().toString().trim();
        if (wallet.isEmpty()) {
            walletInput.setError("wallet wajib diisi");
            return;
        }
        Intent i = new Intent(this, MinerService.class);
        i.putExtra(MinerService.EXTRA_POOL, poolInput.getText().toString().trim());
        i.putExtra(MinerService.EXTRA_WALLET, wallet);
        i.putExtra(MinerService.EXTRA_WORKER, workerInput.getText().toString().trim());
        i.putExtra(MinerService.EXTRA_ALGO, "bloz");
        String threads = threadsInput.getText().toString().trim();
        if (!threads.isEmpty()) {
            // Miner mengubah nilai -t di luar rentang menjadi 0 (auto) tanpa
            // pesan; tolak di sini supaya permintaan user tidak diam-diam berubah.
            int n;
            try {
                n = Integer.parseInt(threads);
            } catch (NumberFormatException e) {
                n = -1;
            }
            if (n < 1 || n > 4096) {
                threadsInput.setError("isi 1-4096");
                return;
            }
            i.putExtra(MinerService.EXTRA_THREADS, threads);
        }
        startService(i);
        setMining(true);
    }

    private void setMining(boolean on) {
        mining = on;
        toggleButton.setText(on ? "Stop" : "Start mining BLOZ");
    }

    private void refreshLog() {
        File f = new File(getFilesDir(), MinerService.LOG_FILE);
        if (f.exists()) {
            StringBuilder sb = new StringBuilder();
            try (BufferedReader br = new BufferedReader(new FileReader(f))) {
                String line;
                while ((line = br.readLine()) != null) sb.append(line).append('\n');
            } catch (IOException ignored) {
            }
            logView.setText(sb.toString());
        }
        handler.postDelayed(this::refreshLog, 1000);
    }
}