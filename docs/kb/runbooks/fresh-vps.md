# Runbook — VPS baru: clone sampai `syscached`

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `4a50a57`

Untuk satu host yang belum pernah dipasangi miner. Mengganti biner di host yang
sudah jalan memakai [deploy.md](deploy.md); pindah coin memakai
[coin-switch.md](coin-switch.md).

## Dua mode yang sering tertukar

| | `./build/xcb …` (manual) | `syscached` (service) |
|---|---|---|
| Hidup | selama terminal terbuka | selama host hidup, `enable` saat boot |
| Config | `pool.cfg` di cwd + flag CLI | `/etc/sysd/miner.env` |
| `pool.cfg` | dibaca, dan pool-nya didial lebih dulu | tidak dibaca (`ALGO`/`POOL`/`WALLET` dari env) |
| Nama worker | `--worker`, `-u wallet.worker`, atau hostname | `WORKER=` di env |
| Cocok untuk | uji cepat, benchmark | produksi |

**`-o` menambah pool, bukan mengganti.** `Config::parse` memuat `pool.cfg` dari
cwd lebih dulu, lalu menambahkan setiap `-o` ke belakang daftar. `pool.cfg` di
root repo (tracked) mendaftarkan `sg`, `hk`, `de`, jadi dari root repo pool
pertama tetap `sg` walaupun `-o de…` diberikan. Jalankan dari direktori tanpa
`pool.cfg`, atau set `POOL`+`WALLET` di environment agar file dilewati.

## Checklist

### 1. Prasyarat host

```sh
uname -m                                              # x86_64
nproc                                                 # jumlah thread
free -m                                               # lihat catatan memori
grep -o -m1 -E 'aes|avx2' /proc/cpuinfo | sort -u     # aes + avx2
systemd-detect-virt                                   # kvm/none = bisa systemd
```

**Memori (randomy).** Full mode butuh ~776 MB usable (dataset 264 MB + cache
256 MB + overhead 256 MB); light mode ~256 MB. `install.sh` selalu meminta
1200 hugepage (= 2,4 GB) untuk semua algo, jadi host di bawah 4 GB sebaiknya
dipasang dengan `--no-hugepages` — miner tetap jalan di page 4K, 20–30% lebih
lambat.

Catat `hostname` — itu nama worker default bila `--worker` tidak diberikan.

### 2. Dependency dan clone

```sh
sudo apt-get update
sudo apt-get install -y build-essential cmake git libssl-dev curl jq
git clone --recurse-submodules https://github.com/ylxai/xcb-v2.git
cd xcb-v2
```

`--recurse-submodules` wajib (RandomY + FTXUI). Kalau terlanjur:
`git submodule update --init --recursive`.

### 3. Build

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DENABLE_SELF_DEFENSE=ON
cmake --build build -j"$(nproc)"
ls -l build/xcb build/libsyscache.so
```

Kedua file harus ada; `libsyscache.so` disalin ke samping binary (RPATH
`$ORIGIN`). Library hilang berarti build belum tuntas.

### 4. Uji binary

```sh
./build/xcb --selftest     # RESULT: PASS
./build/xcb --version      # menyebut randomy, conn, bloz, zcd
```

### 5. Staging — langkah yang paling sering terlewat

`install.sh` mengambil artefak dari **direktori skrip itu sendiri**, bukan dari
`build/` atau cwd. Menjalankannya langsung dari checkout gagal dengan
`xcb tidak ada di <dir>`.

```sh
mkdir -p ~/stage && cd ~/stage
cp ~/xcb-v2/build/xcb ~/xcb-v2/build/libsyscache.so .
cp ~/xcb-v2/ops/systemd/syscached.service .
cp ~/xcb-v2/ops/fleet/install.sh .
sha256sum xcb libsyscache.so > SHA256SUMS
ls -l
```

Isi direktori: `xcb`, `libsyscache.so`, `SHA256SUMS`, `syscached.service`,
`install.sh`.

### 6. Dry-run

```sh
sudo ./install.sh --algo randomy \
  --pool de.catchthatrabbit.com:8008 \
  --wallet <WALLET> --worker <NAMA> --threads 4 --dry-run
```

Periksa rencananya: `/usr/local/sbin/sysd`, `libsyscache.so`,
`/etc/sysd/miner.env` (0600), `syscached.service`, `sysd-proc-hidepid.service`,
sysctl hugepages. `--algo randomy` tidak punya pool default — `--pool` wajib.

### 7. Pasang

```sh
sudo ./install.sh --algo randomy \
  --pool de.catchthatrabbit.com:8008 \
  --wallet <WALLET> --worker <NAMA> --threads 4
```

Yang dikerjakan installer:

- `/usr/local/sbin/sysd` (0750) + `libsyscache.so` (0640)
- `/etc/sysd/miner.env` 0600: `ALGO`, `POOL`, `CONN_POOL`, `WALLET`, `WORKER`,
  `THREADS`
- `/etc/sysctl.d/99-miner-hugepages.conf` + `sysctl --system`
- unit `syscached.service` + hidepid, lalu `enable` + `restart`
- backup `/root/sysd-backup-<stamp>` bila ada instalasi lama

`--force` hanya perlu bila `/etc/sysd/miner.env` sudah ada. `--vacuum-journal`
menghapus seluruh riwayat journald host itu — jangan dipakai tanpa alasan.

### 8. Verifikasi

```sh
systemctl is-active syscached
systemctl is-enabled syscached
systemctl show -p MainPID -p NRestarts --value syscached
sudo journalctl -u syscached -n 40 --no-pager
grep ' /proc ' /proc/mounts | grep -q 'hidepid=2' \
  && echo 'hidepid=2 aktif' \
  || echo 'PERINGATAN: hidepid tidak aktif — proses terlihat user lain; mining tetap jalan'
```

Urutan baris yang sehat untuk `--algo randomy`:

```text
[selfdefense] aktif (anti-debug: dumpable=0, core=0)
[sysd] Connected to <pool>
[sysd] Authorized as <wallet>.<nama>
[sysd] flags: JIT=1 FULL_MEM=1 HARD_AES=1 LARGE_PAGES=1
[sysd] Dataset siap dalam 9.9s
[stats] HR … (avg …) | A … R … W … | diff … | <pool> | job …
```

Di randomy, `Dataset siap` **tidak** menyebut page mode — bentuk
`Dataset siap (FAST, hugepages)` milik conn/bloz/zcd. Page mode randomy terlihat
dari `LARGE_PAGES=1` di baris `flags:` dan tidak adanya peringatan
`alloc failed with large pages`. `LARGE_PAGES=0` atau peringatan itu = jatuh ke
page 4K: jalan, tapi 20–30% lebih lambat. Cek `grep HugePages /proc/meminfo`.

Satu proses, satu socket:

```sh
sudo ps -eo comm= | grep -c '^sysd$'                # 1
sudo ss -tnp | grep ':8008'                         # 1 ESTAB ke pool
sudo systemctl show -p MainPID --value syscached    # = PID pemilik socket
```

Pool-side: nama worker muncul setelah share pertama valid. Dari direktori mana
pun:

```sh
sh ~/xcb-v2/ops/fleet/pool-workers.sh -w <WALLET> -r de
sh ~/xcb-v2/ops/fleet/coin-switch.sh verify-bloz \
  --wallet <WALLET> --workers <FILE>
```

`pool-workers.sh` untuk XCB (butuh `curl` + `jq`); `-r de` adalah region API
yang dipakai fleet. `verify-bloz` butuh `--workers <FILE>` berisi satu **nama
worker** per baris — bukan inventory SSH; format `WORKER|SSH_DESTINATION[|VIA]`
hanya untuk `switch`/rollback. Counter `A` lokal bukan bukti kredit.

## Kalau `sysctl --system` gagal

Gejala:

```text
sysctl: setting key "vm.mmap_min_addr": Operation not permitted
```

Kunci itu **bukan** dari miner — `install.sh` hanya menulis `vm.nr_hugepages`
dan `vm.max_map_count`. `vm.mmap_min_addr` berasal dari file sysctl milik image;
temukan dengan:

```sh
grep -rl mmap_min_addr /etc/sysctl.conf /etc/sysctl.d /run/sysctl.d \
  /usr/local/lib/sysctl.d /usr/lib/sysctl.d /lib/sysctl.d 2>/dev/null
```

`install.sh` memakai `set -eu` dan baris `sysctl --system` tidak diberi
`|| true`, jadi exit non-zero menghentikan skrip **di titik itu** — sebelum
backup, binary, unit, dan `systemctl start`. Pada instalasi baru `miner.env`
juga belum ditulis; pada migrasi, salinan `/etc/xcb/miner.env` bisa sudah
terbentuk karena langkah itu berjalan lebih dulu.

Tentukan dulu apakah instalasi selesai:

```sh
systemctl is-active syscached
ls -l /usr/local/sbin/sysd /etc/sysd/miner.env
sudo sha256sum /usr/local/sbin/sysd ~/stage/xcb   # harus sama
systemctl show -p ExecMainStartTimestamp --value syscached
sysctl vm.nr_hugepages vm.max_map_count
systemd-detect-virt
```

- **Checksum sama, `sysd` dan `miner.env` ada, service `active`** — installer
  selesai; pesan itu hanya noise dari file image. Pastikan saja
  `vm.nr_hugepages` = 1200.
- **Checksum beda, `sysd` tidak ada, atau service tidak aktif** — skrip
  berhenti di langkah sysctl. Di host yang sedang upgrade, service lama tetap
  `active` dan binary lama tetap ada; checksum di atas yang membedakannya.
  Ulangi dengan `--no-hugepages --force`:

  ```sh
  sudo ./install.sh --algo randomy --pool de.catchthatrabbit.com:8008 \
    --wallet <WALLET> --worker <NAMA> --threads 4 --no-hugepages --force
  ```

  `--force` perlu karena `miner.env` bisa sudah terbentuk sebelum kegagalan:
  migrasi dari `/etc/xcb/miner.env` berjalan **sebelum** blok sysctl, dan
  percobaan sebelumnya mungkin sudah menulisnya. Tanpa `--force`, penjaga
  config keluar lebih dulu dan instalasi tidak pernah selesai.

`--no-hugepages` hanya melewati blok sysctl installer; miner tetap mendeteksi
hugepages sendiri saat runtime. File
`/etc/sysctl.d/99-miner-hugepages.conf` sudah ditulis sebelum `sysctl --system`
berjalan dan direktori `/etc` diproses lebih dulu, jadi hugepages biasanya
sudah terpasang — pastikan lewat `sysctl vm.nr_hugepages`.

EPERM pada `vm.mmap_min_addr` khas container (LXC/OpenVZ/Docker): kunci itu
tidak di-namespace, sehingga root pun tidak bisa menulisnya, dan
`vm.nr_hugepages` biasanya ikut tidak bisa diset. Di host seperti itu miner
tetap jalan di page 4K — lebih lambat, bukan error. Untuk full speed, pakai
VPS KVM.

## Jangan

- Jangan menjalankan `install.sh` dari checkout; ia butuh staging 5 file.
- Jangan memakai `--force` untuk "membersihkan" percobaan acak — pakai hanya
  saat `miner.env` memang sudah ada, termasuk retry setelah sysctl gagal.
- Jangan menyalin wallet atau isi `miner.env` ke PR/issue.
- Jangan menjalankan miner kedua di host yang sudah punya service; HR terbagi.
