package com.xcb.miner;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.os.Handler;
import android.os.Looper;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.net.HttpURLConnection;
import java.net.URL;

/**
 * Cek rilis GitHub. Hanya rilis yang punya aset .apk yang dianggap update,
 * jadi rilis tarball Linux tidak memicu banner.
 */
public final class UpdateChecker {
    public interface Callback {
        /** ok=false: pemeriksaan gagal (jaringan/HTTP), bukan "tidak ada update". */
        void onResult(Update update, boolean ok);
    }

    public static final class Update {
        public final String version;
        public final String url;

        Update(String version, String url) {
            this.version = version;
            this.url = url;
        }
    }

    private static final String API =
            "https://api.github.com/repos/ylxai/xcb-v2/releases?per_page=20";

    private UpdateChecker() {
    }

    public static void check(Context context, Callback callback) {
        final Context app = context.getApplicationContext();
        final Handler main = new Handler(Looper.getMainLooper());
        new Thread(() -> {
            Update result = null;
            boolean ok = false;
            try {
                String current = versionName(app);
                HttpURLConnection c = (HttpURLConnection) new URL(API).openConnection();
                c.setConnectTimeout(8000);
                c.setReadTimeout(8000);
                c.setRequestProperty("User-Agent", "bloz-miner-android");
                c.setRequestProperty("Accept", "application/vnd.github+json");
                if (c.getResponseCode() == 200) {
                    StringBuilder sb = new StringBuilder();
                    try (BufferedReader br =
                                 new BufferedReader(new InputStreamReader(c.getInputStream()))) {
                        String line;
                        while ((line = br.readLine()) != null) sb.append(line);
                    }
                    JSONArray releases = new JSONArray(sb.toString());
                    for (int i = 0; i < releases.length(); i++) {
                        JSONObject rel = releases.getJSONObject(i);
                        // Draft dan prerelease (mis. rolling "latest") tidak
                        // ditawarkan sebagai update stabil.
                        if (rel.optBoolean("draft") || rel.optBoolean("prerelease")) continue;
                        String apkUrl = apkAsset(rel.optJSONArray("assets"));
                        if (apkUrl == null) continue;
                        String tag = rel.optString("tag_name", "");
                        String version = tag.startsWith("v") ? tag.substring(1) : tag;
                        if (!newer(version, current)) continue;
                        // Daftar GitHub urut terbaru dulu, tetapi tetap pilih
                        // versi tertinggi supaya satu rilis lama tidak menutupi
                        // rilis stabil yang lebih baru di bawahnya.
                        if (result == null || newer(version, result.version)) {
                            String page = rel.optString("html_url", apkUrl);
                            result = new Update(tag, page);
                        }
                    }
                    ok = true;
                }
                c.disconnect();
            } catch (Exception ignored) {
            }
            final Update res = result;
            final boolean success = ok;
            main.post(() -> callback.onResult(res, success));
        }, "update-check").start();
    }

    private static String apkAsset(JSONArray assets) {
        if (assets == null) return null;
        for (int j = 0; j < assets.length(); j++) {
            JSONObject a = assets.optJSONObject(j);
            if (a == null) continue;
            if (a.optString("name", "").endsWith(".apk")) {
                return a.optString("browser_download_url", null);
            }
        }
        return null;
    }

    private static String versionName(Context c) {
        try {
            PackageInfo pi = c.getPackageManager().getPackageInfo(c.getPackageName(), 0);
            return pi.versionName == null ? "0" : pi.versionName;
        } catch (Exception e) {
            return "0";
        }
    }

    /** Bandingkan versi numerik sederhana: "1.10" > "1.9", "2.0" > "1.99". */
    static boolean newer(String remote, String local) {
        // Tag rilis memakai awalan "v"; tanpa ini "v1.2" terbaca sebagai
        // [kosong, 1, 2] dan tidak pernah dianggap lebih baru dari "1.1".
        String a0 = stripV(remote);
        String b0 = stripV(local);
        String[] a = a0.split("[^0-9]+");
        String[] b = b0.split("[^0-9]+");
        int n = Math.max(a.length, b.length);
        for (int i = 0; i < n; i++) {
            int x = numberAt(a, i);
            int y = numberAt(b, i);
            if (x != y) return x > y;
        }
        return false;
    }

    private static String stripV(String v) {
        if (v == null) return "";
        return (v.startsWith("v") || v.startsWith("V")) ? v.substring(1) : v;
    }

    private static int numberAt(String[] parts, int i) {
        if (i >= parts.length || parts[i].isEmpty()) return 0;
        try {
            return Integer.parseInt(parts[i]);
        } catch (NumberFormatException e) {
            return 0;
        }
    }
}
