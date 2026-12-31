# Layout host terpasang

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `00ae3f0`

## Path

| Path | Mode | Isi |
|---|---|---|
| `/usr/local/sbin/sysd` | 0750 root | binary miner (nama proses = nama file) |
| `/usr/local/sbin/libsyscache.so` | 0640 root | library RandomX V2, RPATH `$ORIGIN` |
| `/usr/local/sbin/VERSION` | 0600 root | commit artefak saat `install.sh`; `deploy.sh` tidak memperbaruinya |
| `/etc/sysd/miner.env` | 0600 root | `ALGO`, `POOL`, `CONN_POOL`, `WALLET`, `WORKER`, `THREADS` |
| `/etc/systemd/system/syscached.service` | 0644 | unit legacy (satu profil) |
| `/etc/systemd/system/syscached.service.d/10-hidepid.conf` | 0644 | `Wants`/`After` hidepid |
| `/etc/systemd/system/sysd-proc-hidepid.service` | 0644 | remount `/proc` dengan `hidepid=2` |
| `/etc/sysctl.d/99-miner-hugepages.conf` | 0644 | `vm.nr_hugepages` sesuai algo (288/1200/128; **0 halaman** bila pool full tidak muat — file ini justru dihapus), `vm.max_map_count=262144` |
| `/usr/local/sbin/sysd-apply` | 0750 root | tool rollback/uninstall (`apply.sh`); opsional bila payload tidak memuatnya |
| `/root/sysd-rollback-<stamp>` | 0700 | backup `install.sh` **dan** `deploy.sh` (manifest `files.list`) |
| `/root/xcb-switch-<stamp>` | 0700 | snapshot `coin-switch.sh` (config + state service) |

Tidak ada wrapper shell dan tidak ada argumen di `ExecStart`. Wallet dibaca
dari `EnvironmentFile`, jadi tidak muncul di `cmdline`.

## Unit legacy (`syscached.service`)

- `EnvironmentFile=/etc/sysd/miner.env`
- `ExecStartPre` menolak `WALLET`/`WORKER` kosong atau placeholder dan
  mensyaratkan `POOL` atau `CONN_POOL` terisi.
- `ExecStart=/usr/local/sbin/sysd`, `Restart=always`, `RestartSec=10`,
  `LimitMEMLOCK=infinity`, `NoNewPrivileges=true`.
- **Jangan memakai `${VAR}` di `ExecStartPre`.** systemd meng-expand bentuk
  itu dan nilainya masuk ke `argv` child, sehingga wallet terbaca di
  `/proc/<pid>/cmdline`. Gunakan `$VAR`; `/bin/sh` yang meng-expand dari
  environment warisan.

## Unit profil A/B (`syscached@a/b`)

Desain yang sudah ada di `main` tetapi belum dipasang di fleet:

| Instance | Env | Coin |
|---|---|---|
| `syscached@a.service` | `/etc/sysd/a.env` | XCB / RandomY |
| `syscached@b.service` | `/etc/sysd/b.env` | BLOZ |

- Template `ops/systemd/syscached@.service` hanya menerima instance `a` atau
  `b` (`ExecStartPre`), membaca `EnvironmentFile=/etc/sysd/%i.env`.
- Drop-in `20-exclusive.conf` menambahkan `Conflicts=` + `After=` ke instance
  lain; hanya satu instance yang boleh enabled.
- `sysd-profile.sh show|switch a|b|xcb|bloz` menghentikan unit aktif,
  memindahkan enablement, menyalakan target, dan memulihkan profil lama kalau
  target gagal atau skrip menerima INT/TERM/HUP.
- Helper ini tidak punya lock. Dua switch bersamaan di host yang sama bisa
  mendesinkronkan enablement; jalankan satu per satu.
- Jangan `systemctl start` instance target secara langsung untuk pindah
  profil: enablement tidak ikut pindah, dan reboot akan menyalakan profil
  lama.

## Hugepages dan hidepid

- Installer menulis `vm.nr_hugepages` **sesuai algo** (randomy 288,
  bloz/conn/zcd/zmr 1200, light 128 — lihat `install.sh --print-hugepages`) dan
  `vm.max_map_count=262144`, lalu menerapkannya **langsung** dengan
  `sysctl -w` (bukan `sysctl --system` yang bisa abort di key milik image;
  kegagalan hanya peringatan, miner lanjut di page 4K). Bila sizing memilih
  **0 halaman** (pool full tidak muat — hugepages mode full bersifat
  all-or-nothing), installer justru membebaskan pool yang tidak berguna
  setelah restart (hanya pool milik installer atau yang sepenuhnya bebas).
  Di host yang punya `syscache-hugepages.service`, drop-in
  `10-hugepages.conf` memastikan unit itu selesai sebelum miner.
- `sysd-proc-hidepid.service` me-remount `/proc` dengan `hidepid=2`.
  Drop-in `Wants=`/`After=` membuat remount selesai sebelum `syscached`
  start. Tanpa ini, user non-root bisa melihat proses dan cmdline miner.
- `hidepid` bukan pengganti self-defense; ia hanya menyembunyikan proses dari
  user lain.

## Alur `install.sh`

1. Validasi opsi, algo, dan arsitektur (`x86_64`, AVX2/AES sebagai
   peringatan); preflight systemd (mati sebelum menulis apa pun kalau init
   bukan systemd).
2. Sumber file: direktori skrip (butuh `xcb`, `libsyscache.so`,
   `SHA256SUMS`, `syscached.service`, `apply.sh`) atau tarball rilis
   `--version` (`apply.sh` opsional di jalur ini).
3. Verifikasi `sha256sum -c` + gate konten (layout baru) sebelum menyentuh
   host.
4. Migrasi `/etc/xcb/miner.env` → `/etc/sysd/miner.env` bila yang baru belum
   ada; baris `XCB_TITLE` dibuang.
5. Backup file lama ke `/root/sysd-rollback-<stamp>` + manifest `files.list`
   (termasuk `miner.env` dan `sysd-apply`).
6. Install binary 0750, library 0640, VERSION 0600, `sysd-apply` 0750, unit
   0644.
7. Tulis env 0600, unit hidepid + drop-in, `daemon-reload`, enable, restart —
   lalu assert (MainPID baru, `is-active`, marker journal; atau lewati marker
   bila `LOG_LEVEL` menekan baris info). File layout lama dihapus setelah
   restart terverifikasi.
8. `--vacuum-journal` opsional menghapus **seluruh** riwayat journald host
   (entri lama bisa memuat wallet mentah). Default tidak dijalankan.

## Matriks OS

| Host | OS | systemd | Catatan |
|---|---|---|---|
| `ai-workers-1..4` | Ubuntu 22.04 | 249 | target utama fleet |
| `security-learning`, `agents-1..4` | Ubuntu 24.04 | 255 | jalankan binary 22.04 |
| `fl` | Ubuntu 24.04 | 255 | build host, bukan sumber artefak deploy |

Artefak deploy selalu dibangun di 22.04 (job CI `build-2204` /
`build-2204-sd`). Binary 24.04 tidak bisa dipakai di worker 22.04.
