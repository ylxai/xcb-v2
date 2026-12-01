# Runbook — miner jalan tapi 0 share

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `00ae3f0`

Pola yang pernah terjadi: hashrate stabil (~2 kH/s), job masuk tiap ~55 detik,
tetapi `found 0` selama 11 menit. Pada difficulty saat itu peluangnya ~0,3%,
jadi itu bukan variasi normal. Restart service memulihkan; share pertama
muncul dalam ~3 menit.

## Triage (berurutan)

1. **Pastikan bukan target baru yang keras.** Bandingkan `diff`/target dengan
   host lain di pool yang sama. Fresh connection di rplant memakai target
   lebih keras selama ~20 menit; itu normal.
2. **Cek satu proses dan satu socket.**

   ```sh
   ps -eo pid,ppid,comm,args | grep -E '[s]ysd|[x]cb'
   ss -tnp | grep -E ':(7170|17194|17197|8008)\b'
   systemctl show -p MainPID -p NRestarts syscached
   ```

3. **Cek job id bergerak.** Kalau job id tidak berubah sementara pool
   mengirim job baru, miner tidak memproses notifikasi.
4. **Cek seed/engine.** Bandingkan seed di journal dengan host lain pada pool
   yang sama. Seed sama tetapi 0 share memperkuat dugaan engine korup.
5. **Cek hugepages dan page mode.** `grep HugePages_Free /proc/meminfo`;
   cari `jatuh ke 4K page`. Page mode menurunkan HR, bukan membuat 0 share,
   tetapi kombinasi dengan target keras bisa memperpanjang kekosongan.
6. **Jalankan `--selftest`** (biner yang sama, bukan build baru) untuk
   memastikan implementasi hash tidak berubah.

## Tindakan

- Kalau langkah 1–4 mengarah ke engine/job korup: `systemctl restart
  syscached`, lalu pantau `found` dan pool-side share.
- Kalau restart tidak memulihkan: jangan restart berulang. Simpan journal
  (job id, seed, target, waktu), lalu eskalasi.

## Setelah pulih

- Catat host, waktu, commit, seed, job id, dan lama kekosongan.
- Kalau pola berulang di host yang sama atau muncul di host lain, itu
  kandidat investigasi job-race: reproduksi dengan unit/repro di `fl`, perbaiki
  di branch, dan jangan deploy tanpa instruksi.
- Jangan menyimpulkan "share ditolak pool" dari `found 0`; `found 0` berarti
  miner tidak menemukan kandidat sama sekali.

## Preseden

- 2026-11-22, `agents-2`: HR ~2 kH/s, job tiap 55 detik, `found 0` selama
  11 menit; `systemctl restart syscached` memulihkan. Investigasi lanjutan
  diparkir sebagai pekerjaan terpisah.
