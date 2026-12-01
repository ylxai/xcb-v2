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

3. **Verifikasi canary di pool**, bukan dari counter lokal. Untuk BLOZ:

   ```sh
   sh ops/fleet/coin-switch.sh verify-bloz --wallet <WALLET_BLOZ> \
     --workers ~/.config/xcb/bloz-workers --max-age 1800 --sample-interval 60
   ```

   `SHARE_ADVANCED` = lulus. `NO_NEW_SHARE`, `STALE`, atau
   `MISSING_OR_NO_SHARE` = jangan lanjut.

4. **Ketik `CONTINUE`** di prompt skrip untuk rollout serial. Berhenti pada
   kegagalan pertama.

5. **Verifikasi akhir** semua worker di pool dan catat stamp.

## Rollback

```sh
sh ops/fleet/coin-switch.sh rollback \
  --hosts ~/.config/xcb/switch.hosts --stamp <STAMP>
```

Rollback memulihkan snapshot config + state service, bukan biner. Kalau yang
rusak adalah biner, itu urusan [deploy.md](deploy.md).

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
