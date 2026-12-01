# Runbook — deploy biner ke fleet

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `00ae3f0`

Deploy mengganti **biner + library + unit**, bukan config coin. Untuk pindah
coin, pakai [coin-switch.md](coin-switch.md).

## Prasyarat

- [ ] Perubahan sudah di `main` dan CI hijau.
- [ ] Artefak dari job `build-2204` (normal) atau `build-2204-sd`
      (self-defense). Jangan memakai build lokal 24.04.
- [ ] `SHA256SUMS` ada di direktori artefak.
- [ ] Commit yang diharapkan diketahui. Pada artefak PR, `VERSION` berisi
      merge-ref sha, bukan head branch — itu normal.
- [ ] Inventory `~/.config/xcb/fleet.hosts` benar dan bisa dijangkau.
- [ ] Tiap host menjalankan tepat satu miner.
- [ ] Rollback manifest terakhir diketahui.

## Langkah

1. **Dry-run canary**

   ```bash
   cd ops/fleet
   ./deploy.sh --from <artefak> --only fl --dry-run --expect <commit>
   ```

2. **Deploy canary** (`fl` atau host pertama). `deploy.sh` melakukan stop →
   backup → install → cek `ldd`/`--version` → start → tunggu `Dataset siap`.

3. **Verifikasi canary** sebelum rollout:
   - `systemctl is-active syscached` = `active`
   - satu proses `sysd`, PPID 1, `MainPID` cocok
   - journal: login pool + `Dataset siap (FAST, hugepages)`
   - share pertama diterima pool (bisa beberapa menit pada target awal yang
     keras)
   - tidak ada `submit pool gagal` berulang

4. **Rollout** host sisanya (serial, canary-first). Berhenti pada kegagalan
   pertama.

5. **Verifikasi pool-side** setelah ~15–30 menit: worker muncul dan
   `last_share` maju. Untuk XCB gunakan `pool-workers.sh`; untuk BLOZ gunakan
   `verify-bloz`.

6. **Catat** commit, stamp backup, dan hasil di PR/issue terkait.

## Kalau gagal

`deploy.sh` otomatis rollback host yang gagal dan berhenti; host lain tidak
disentuh. Kalau rollback otomatis juga gagal, ikuti
[rollback.md](rollback.md) dan jangan lanjutkan rollout.

## Jangan

- Jangan `--skip-canary` di fleet produksi.
- Jangan mencampur deploy biner dengan perubahan `miner.env` di langkah yang
  sama; kalau perlu keduanya, deploy dulu lalu switch.
- Jangan memakai artefak tanpa `SHA256SUMS`.
- Jangan merge PR hanya karena deploy berhasil; merge tetap menunggu
  instruksi.
