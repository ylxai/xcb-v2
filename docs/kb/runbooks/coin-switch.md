# Runbook — pindah coin (XCB ↔ BLOZ)

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `00ae3f0`

Switch hanya menulis `ALGO`/`POOL`/`WALLET` di `/etc/sysd/miner.env` dan
me-restart unit. Binary tidak berubah, jadi binary harus sudah mendukung
kedua backend (`--version` mencantumkan `randomy` dan `bloz`).

## Prasyarat

- [ ] Wallet dan pool tujuan **dikonfirmasi operator**; jangan memakai nilai
      historis dari dokumen.
- [ ] Inventory `~/.config/xcb/switch.hosts` berisi tepat host yang dimaksud,
      format `worker|ssh-destination[|via]`, tanpa `replicas`/`blx2`.
- [ ] `--version` di host memuat kedua algo.
- [ ] Tidak ada rollout lain berjalan (satu rollout pada satu waktu).
- [ ] Snapshot/rollback stamp terakhir diketahui.

## Langkah

1. **Dry-run**

   ```sh
   sh ops/fleet/coin-switch.sh switch --algo bloz \
     --pool eu.rplant.xyz:7170 --wallet <WALLET_BLOZ> \
     --hosts ~/.config/xcb/switch.hosts --canary fl --dry-run
   ```

2. **Switch canary** (tanpa `--dry-run`). Skrip melakukan preflight ke semua
   host, stop canary, snapshot, tulis config atomik 0600, start, lalu tunggu
   login pool + `Dataset siap` (BLOZ juga menunggu `miner jalan`).

3. **Verifikasi canary di pool**, bukan dari counter lokal. `verify-bloz`
   memeriksa **semua** worker di file; sebelum rollout host lain masih di coin
   lama, jadi batasi file ke canary:

   ```sh
   printf '%s\n' fl > /tmp/bloz-canary-workers
   sh ops/fleet/coin-switch.sh verify-bloz --wallet <WALLET_BLOZ> \
     --workers /tmp/bloz-canary-workers --max-age 1800 --sample-interval 60
   ```

   `SHARE_ADVANCED` = lulus. `NO_NEW_SHARE`, `STALE`, atau
   `MISSING_OR_NO_SHARE` = jangan lanjut. Setelah rollout selesai, ulangi
   dengan `--workers ~/.config/xcb/bloz-workers` untuk semua host.

4. **Ketik `CONTINUE`** di prompt skrip untuk rollout serial. Berhenti pada
   kegagalan pertama.

   Kalau verifikasi gagal dan Anda tidak mengetik `CONTINUE`, canary tetap
   mining coin target. Pulihkan dengan
   `coin-switch.sh rollback --hosts ... --stamp <STAMP> --only <canary>`.

5. **Verifikasi akhir** semua worker di pool dan catat stamp.

## Rollback

```sh
sh ops/fleet/coin-switch.sh rollback \
  --hosts ~/.config/xcb/switch.hosts --stamp <STAMP>
```

Rollback memulihkan snapshot config + state service, bukan biner. Kalau yang
rusak adalah biner, itu urusan [deploy.md](deploy.md).

## Batasan

- Tidak ada lock fleet-wide; lock hanya per host (`/root/xcb-switch.lock`).
  Dua operator bisa memulai rollout bersamaan, dan rollout yang menunggu
  `CONTINUE` tidak menahan rollout kedua. Jalankan satu rollout pada satu
  waktu.
- SIGKILL atau host crash setelah `systemctl stop` tidak bisa ditangani trap;
  host bisa tertinggal tanpa miner. Periksa host dan rollback manual.
- Retry setelah respons SSH hilang memakai stamp baru; stamp baru memotret
  config yang sudah berpindah sebagai pre-state. Periksa stamp sebelum retry.

## Catatan khusus

- `micro` memakai jalur SSH sendiri (`eouser@…`) dan pernah punya snapshot
  fase-2 yang sudah BLOZ. Rollback XCB-nya memakai stamp canary yang benar,
  bukan stamp rollout terakhir.
- Alamat wallet terlihat di argumen `ssh`/`awk` di host meskipun output
  diringkas. Alamat mining memang publik, tetapi jangan memakai skrip ini
  untuk secret.
- `Conflicts=` saja tidak memindahkan enablement. Kalau memakai profil
  `syscached@a/b`, pindah dengan `sysd-profile switch`, bukan `systemctl start`
  langsung.
