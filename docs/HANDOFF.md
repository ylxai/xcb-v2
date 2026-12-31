# Handoff — Agent Coding Berikutnya

Dokumen ini merangkum kondisi repo dan pekerjaan yang terbuka. Untuk detail,
`docs/kb/` adalah sumber kanonik:

- [`docs/kb/architecture/overview.md`](kb/architecture/overview.md) — satu biner, lima backend.
- [`docs/kb/architecture/backends.md`](kb/architecture/backends.md) — protokol dan aturan share per algo.
- [`docs/kb/operations/fleet.md`](kb/operations/fleet.md) — inventory, deploy, coin switch, verifikasi pool.
- [`docs/kb/operations/host-layout.md`](kb/operations/host-layout.md) — path terpasang, unit, hidepid.
- [`docs/kb/runbooks/`](kb/runbooks/) — deploy, coin switch, rollback, insiden.
- [`docs/kb/reference/`](kb/reference/) — config, log counter, glossary.

**Status terakhir:** 2026-12-01, basis `main` = `fbd083f`.

---

## 1. Snapshot kondisi

| Item | Kondisi |
|---|---|
| `main` | `fbd083f`, sinkron dengan `origin/main` |
| CI `main` | Hijau (run `46643344510`) |
| Fleet | 10 host fleet + `micro`; mining **BLOZ** di `eu.rplant.xyz:7170` |
| Biner terpasang | `xcb 1.0.0 (randomy, conn, bloz, zcd; 364fd69)` sebagai `/usr/local/sbin/sysd` |
| Unit | legacy `syscached.service` di semua host; `syscached@a/b` sudah di `main`, **belum dipasang** |
| PR terbuka | #23, #28, #32 |
| Knowledge base | `docs/kb/` (PR #43, `579260d`) |

---

## 2. Aturan kerja yang wajib diikuti

1. **Jangan push langsung ke `main`.** Buat branch dari `main`, buka PR, tunggu
   CI hijau. Pengecualian hanya instruksi eksplisit operator.
2. **Jangan build/test di mesin lokal.** Build, `ctest`, dan `shellcheck`
   dijalankan di `fl`.
3. **Satu miner per host**, selalu lewat unit systemd; jangan jalankan manual.
4. **Jangan commit secret, wallet, alamat host, atau SSH key.** Data privat ada
   di `~/.config/xcb/`; environment unit di `/etc/sysd/miner.env`.
5. **`AGENTS.md` adalah file lokal** (di `.gitignore`). Jangan commit.
6. **Shell script wajib lolos** `git ls-files -z '*.sh' | xargs -0 -r shellcheck -S style`.
7. **Artefak deploy dibangun di Ubuntu 22.04 / glibc 2.35**, bukan host 24.04.

---

## 3. Arsitektur singkat

- **Bahasa/build:** C++17, CMake, OpenSSL, pthread.
- **Satu biner, lima backend:** `randomy` (XCB), `conn`, `bloz`, `zcd`, `zmr`
  (Zecnero; branch `feat/zmr-backend`, belum di-merge). Pilih dengan
  `-a <algo>` atau `ALGO=` di `miner.env`.
- **Sumber utama:** `src/` (`Config`, `Miner`, `StratumClient`, `ConnMiner`,
  `bloz/`, `zcd/`, `zmr/`, `Hashing/`).
- **Dependensi:** `external/RandomY` dan `external/FTXUI` submodule;
  `external/randomx-v2` vendored.
- **Config precedence:** CLI > env > `pool.cfg`; detail di
  [`docs/kb/reference/config.md`](kb/reference/config.md).
- **Terpasang:** binary `/usr/local/sbin/sysd` (0750), `libsyscache.so` (0640)
  di direktori yang sama (RPATH `$ORIGIN`), config `/etc/sysd/miner.env` (0600),
  unit tanpa wrapper dan tanpa argv.
- **Clangd:** `compile_flags.txt` di root; tidak perlu build untuk navigasi.

---

## 4. Build & test

Di `fl`. Build inkremental ada di `~/xcb-harden`; clone deploy di
`~/xcb-deploy`.

```bash
# sinkronkan sumber ke fl, lalu:
cd ~/xcb-harden
cmake -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel 4
./build/xcb --selftest
(cd build && ctest --output-on-failure)
```

- `ctest` kini menjalankan unit test nyata (json-escape, hostport, config-merge,
  config-parse, target-norm, bloz-job, zcd-*, zmr-*), bukan hanya `--selftest`.
- Build memakai 4 core dan bersaing dengan miner; HR turun sementara. Wajar.
- SHA di `--version` di-bake saat configure; build inkremental bisa melaporkan
  SHA lama.

Job CI yang harus hijau: ShellCheck, glibc, CONN, musl, artefak 22.04,
self-defense 22.04, dan test suite (`xcb-status`, `coin-switch`, `sysd-profile`).

---

## 5. Deploy, coin switch, monitoring

- **Deploy satu run per subtree gateway:** `fl` untuk `fl` + `ai-workers-1..4`,
  `security-learning` untuk dirinya + `agents-1..4`. `micro` dikelola manual.
- **Canary:** `deploy.sh` hanya `sleep 5` setelah host pertama, tanpa gate
  pool-side. Verifikasi share di pool sebelum melanjutkan.
- **Coin switch:** `ops/fleet/coin-switch.sh` (canary + `CONTINUE`), snapshot
  per host di `/root/xcb-switch-<stamp>`.
- **Status:** `xcb-status.sh` untuk XCB (pool CatchThatRabbit, hanya bentuk log
  `[stats] HR`); `pool-workers.sh` juga XCB-only karena API-nya di-hardcode ke
  CatchThatRabbit. Untuk BLOZ pakai `coin-switch.sh verify-bloz` (dua sampel
  `walletEx`, `last_share` harus maju).
- **Monitoring:** `watch.sh` mengecek service, HR, reject, reconnect. Cron dan
  channel alert ada di `~/.config/xcb/watch.env` dan tidak ikut repo.
- **Rollback:** `deploy.sh --rollback` (biner) atau `coin-switch.sh rollback`
  (config). Backup: `/root/sysd-rollback-<stamp>`.

---

## 6. Pekerjaan terbuka

1. **Pasang `syscached@a/b` + `sysd-profile`** di fleet (sudah di `main`, nol
   host memakainya). Butuh canary dan keputusan operator.
2. **Triage PR #28** (Dependabot `download-artifact` 4→8), **#23**
   (selfdefense SIGTERM, mungkin redundan), **#32** (thread sweep, lama).
3. **Tinjau dua stash** di checkout utama (snapshot pra-PR #38).
4. **Investigasi job-race `agents-2`** (diparkir 2026-11-22: HR stabil tapi
   `found 0` selama 11 menit, pulih setelah restart).
5. **Monitoring produksi** — pastikan cron `watch.sh` dan channel alert aktif.
6. **TLS `StratumClient`** untuk XCB (masih cleartext) bila XCB dipakai lagi.

---

## 7. Checklist sebelum menyerahkan pekerjaan

- [ ] Branch dari `main`; tidak ada push langsung.
- [ ] `git status` bersih; `AGENTS.md` dan file lokal tidak ikut.
- [ ] `shellcheck -S style` bersih.
- [ ] Build + `--selftest` + `ctest` lolos di `fl`.
- [ ] CI PR hijau.
- [ ] Tidak ada wallet/secret/IP internal baru di diff.
- [ ] `docs/kb/` diperbarui bila perilaku berubah.
- [ ] PR body: ringkasan, verifikasi, risiko, rollback.

---

## 8. Jika ada yang tidak jelas

Jangan menebak konfigurasi produksi. Periksa `~/.config/xcb/fleet.hosts`,
`~/.config/xcb/watch.env`, dan unit yang benar-benar terpasang
(`systemctl cat syscached`). Untuk perubahan yang menyentuh deploy, jalankan
`--dry-run` lebih dulu dan pastikan canary host pertama sehat.
