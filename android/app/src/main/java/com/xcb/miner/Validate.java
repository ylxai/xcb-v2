package com.xcb.miner;

import java.math.BigInteger;
import java.security.MessageDigest;
import java.util.Arrays;

/**
 * Validasi konfigurasi yang dipakai bersama oleh wizard/pengaturan (UI) dan
 * ControlReceiver (kontrol jarak jauh lewat adb). Aturan wallet sama dengan
 * validator bootstrap.sh: bech32 BIP-173/350 untuk bz1… dan Base58Check untuk
 * legacy B….
 */
public final class Validate {
    private static final String BECH32_CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l";
    private static final String BASE58_ALPHABET =
            "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

    private Validate() {
    }

    /**
     * bz1… (bech32, checksum BIP-173) atau legacy Base58Check `B…`
     * (25 byte: version + 20 payload + 4 checksum SHA256d). Checksum menangkap
     * alamat yang salah ketik sebelum tersimpan dan dipakai menambang.
     */
    public static boolean validWallet(String w) {
        if (w == null) return false;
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
    public static String normalizeWallet(String w) {
        if (w == null) return "";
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
    private static boolean bech32Valid(String addr) {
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

    private static boolean base58CheckValid(String w) {
        BigInteger n = BigInteger.ZERO;
        for (int i = 0; i < w.length(); i++) {
            int d = BASE58_ALPHABET.indexOf(w.charAt(i));
            if (d < 0) return false;
            n = n.multiply(BigInteger.valueOf(58))
                    .add(BigInteger.valueOf(d));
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
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            byte[] h2 = md.digest(md.digest(Arrays.copyOfRange(data, 0, 21)));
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
     * ":7170", "[]:7170", host dengan spasi, dan port di luar 1–65535.
     */
    public static boolean validPool(String v) {
        if (v == null || v.isEmpty() || !v.equals(v.trim())) return false;
        if (v.startsWith("[")) {
            int close = v.indexOf(']');
            if (close <= 1) return false;
            if (close + 1 >= v.length() || v.charAt(close + 1) != ':') return false;
            if (!validIpv6(v.substring(1, close))) return false;
            return validPort(v.substring(close + 2));
        }
        int colon = v.indexOf(':');
        if (colon <= 0 || colon != v.lastIndexOf(':')) return false;
        if (!validHost(v.substring(0, colon))) return false;
        return validPort(v.substring(colon + 1));
    }

    private static boolean validHost(String h) {
        if (h.isEmpty() || h.length() > 253) return false;
        boolean alnum = false;
        for (int i = 0; i < h.length(); i++) {
            char c = h.charAt(i);
            boolean alpha = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
            boolean digit = c >= '0' && c <= '9';
            if (!(alpha || digit || c == '-' || c == '.' || c == '_')) return false;
            if (alpha || digit) alnum = true;
        }
        return alnum;
    }

    /**
     * Validasi struktur literal IPv6 (bukan hanya karakter): menolak "::::",
     * "1:::2", "1::2::3", grup > 4 hex, atau jumlah grup > 8. IPv4 di ujung
     * (mis. ::ffff:1.2.3.4) dihitung 2 grup.
     */
    private static boolean validIpv6(String h) {
        if (h.isEmpty() || h.length() > 45 || h.indexOf(':') < 0) return false;
        for (int i = 0; i < h.length(); i++) {
            char c = h.charAt(i);
            boolean ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
                    || (c >= 'A' && c <= 'F') || c == ':' || c == '.';
            if (!ok) return false;
        }
        int dc = h.indexOf("::");
        if (dc >= 0 && h.indexOf("::", dc + 1) >= 0) return false;
        if (dc < 0) return countIpv6Groups(h, true) == 8;
        String left = h.substring(0, dc);
        String right = h.substring(dc + 2);
        int leftGroups = left.isEmpty() ? 0 : countIpv6Groups(left, false);
        if (leftGroups < 0) return false;
        int rightGroups = right.isEmpty() ? 0 : countIpv6Groups(right, true);
        if (rightGroups < 0) return false;
        // "::" harus memadatkan minimal satu grup nol.
        return leftGroups + rightGroups <= 7;
    }

    private static int countIpv6Groups(String s, boolean ipv4AllowedAtEnd) {
        String[] parts = s.split(":", -1);
        int groups = 0;
        for (int i = 0; i < parts.length; i++) {
            String g = parts[i];
            if (g.isEmpty()) return -1;
            boolean last = i == parts.length - 1;
            if (g.indexOf('.') >= 0) {
                if (!last || !ipv4AllowedAtEnd || !validIpv4(g)) return -1;
                groups += 2;
            } else {
                if (g.length() > 4) return -1;
                for (int j = 0; j < g.length(); j++) {
                    char c = g.charAt(j);
                    boolean hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
                            || (c >= 'A' && c <= 'F');
                    if (!hex) return -1;
                }
                groups++;
            }
        }
        return groups;
    }

    private static boolean validIpv4(String s) {
        String[] parts = s.split("\\.", -1);
        if (parts.length != 4) return false;
        for (String part : parts) {
            if (part.isEmpty() || part.length() > 3) return false;
            for (int i = 0; i < part.length(); i++) {
                char c = part.charAt(i);
                if (c < '0' || c > '9') return false;
            }
            if (Integer.parseInt(part) > 255) return false;
        }
        return true;
    }

    private static boolean validPort(String s) {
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

    /** Nama worker: 1–32 karakter huruf/angka/`-_.` (tanpa spasi atau `@`). */
    public static boolean validWorker(String w) {
        if (w == null || w.isEmpty() || w.length() > 32) return false;
        for (int i = 0; i < w.length(); i++) {
            char c = w.charAt(i);
            boolean ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
                    || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.';
            if (!ok) return false;
        }
        return true;
    }

    /** Kosong = auto; selain itu bilangan bulat 1–4096. */
    public static boolean validThreads(String t) {
        if (t == null || t.isEmpty()) return true;
        if (t.length() > 4) return false;
        for (int i = 0; i < t.length(); i++) {
            char c = t.charAt(i);
            if (c < '0' || c > '9') return false;
        }
        try {
            int n = Integer.parseInt(t);
            return n >= 1 && n <= 4096;
        } catch (NumberFormatException e) {
            return false;
        }
    }
}
