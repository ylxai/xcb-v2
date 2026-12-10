package com.xcb.miner;

import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Membaca log miner: HR/found terakhir, status akhir, dan ringkasan event. */
public final class LogParser {
    private static final Pattern HR = Pattern.compile("HR\\s+(\\d+)\\s+H/s\\s*\\|\\s*found\\s+(\\d+)");
    private static final Pattern REJECTED = Pattern.compile("ditolak\\s+(\\d+)");

    public static final class Stats {
        public int hr = -1;
        public int found = 0;
        public int rejected = 0;
        public boolean ended = false;
        public boolean loginOk = false;
        public String dataset = "";
        public String lastLine = "";
    }

    private LogParser() {
    }

    public static Stats parse(String log) {
        Stats s = new Stats();
        if (log == null || log.isEmpty()) return s;
        for (String raw : log.split("\n")) {
            String line = raw.trim();
            if (line.isEmpty()) continue;
            s.lastLine = line;
            Matcher m = HR.matcher(line);
            if (m.find()) {
                try {
                    s.hr = Integer.parseInt(m.group(1));
                    s.found = Integer.parseInt(m.group(2));
                } catch (NumberFormatException ignored) {
                }
            }
            Matcher r = REJECTED.matcher(line);
            if (r.find()) {
                try {
                    s.rejected = Integer.parseInt(r.group(1));
                } catch (NumberFormatException ignored) {
                }
            }
            if (line.contains("login pool OK")) s.loginOk = true;
            if (line.contains("Dataset siap")) s.dataset = line;
            if (line.contains("== proses miner berakhir ==")) s.ended = true;
            if (line.contains("== service dihentikan ==")) s.ended = true;
        }
        return s;
    }

    /** Event penting untuk tab Ringkasan, terbaru di akhir; null = bukan event. */
    public static List<String> events(String log, int max) {
        List<String> out = new ArrayList<>();
        if (log == null) return out;
        for (String raw : log.split("\n")) {
            String line = raw.trim();
            if (line.isEmpty()) continue;
            String ev = eventFor(line);
            if (ev != null) out.add(ev);
        }
        if (out.size() > max) return new ArrayList<>(out.subList(out.size() - max, out.size()));
        return out;
    }

    private static String eventFor(String line) {
        if (line.startsWith("$ ")) return "Miner dijalankan";
        if (line.contains("login pool OK")) return "Terhubung ke pool";
        if (line.contains("Dataset siap")) {
            return line.contains("hugepages") ? "Dataset siap (hugepages)" : "Dataset siap (4K pages)";
        }
        if (line.contains("miner jalan")) return "Mining berjalan";
        if (line.contains("[share]")) {
            int i = line.indexOf("[share]");
            return "Share ditemukan " + line.substring(i + 7).trim();
        }
        if (line.contains("ERROR") || line.contains("gagal") || line.contains("login ditolak")
                || line.contains("Share rejected")) return line;
        if (line.contains("== proses miner berakhir ==")) return "Proses miner berakhir";
        if (line.contains("== service dihentikan ==")) return "Service dihentikan";
        return null;
    }

    public static String uptime(long ms) {
        if (ms <= 0) return "0 mnt";
        long total = ms / 1000;
        long h = total / 3600;
        long m = (total % 3600) / 60;
        long s = total % 60;
        if (h > 0) return h + " j " + m + " mnt";
        if (m > 0) return m + " mnt";
        return s + " dtk";
    }
}
