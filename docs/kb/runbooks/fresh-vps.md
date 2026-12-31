# Runbook — VPS baru: clone sampai `syscached`

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `4a50a57`

Untuk satu host yang belum pernah dipasangi miner. Mengganti biner di host yang
sudah jalan memakai [deploy.md](deploy.md); pindah coin memakai
[coin-switch.md](coin-switch.md).

## Jalur satu perintah (disarankan)

Di VPS fresh, sebagai root:

```sh
curl -fsSL https://raw.githubusercontent.com/ylxai/xcb-v2/main/bootstrap.sh | bash
# dari tag (disarankan — pin juga sumber build-nya):
curl -fsSL https://raw.githubusercontent.com/ylxai/xcb-v2/<tag>/bootstrap.sh | bash -s -- --ref <tag>
```

Pin ke tag kalau ada untuk rantai pasok yang lebih jelas — perhatikan
`--ref <tag>`: tanpa itu, skrip yang diunduh dari tag tetap membangun dari
`main`. Varian unduh-baca-jalankan: `curl -fsSL -o bootstrap.sh <url>` →
`less bootstrap.sh` → `bash bootstrap.sh --ref <tag>`. Alurnya: preflight host → wizard
(algo default `bloz`, pool `eu.rplant.xyz:7170`, wallet, worker, threads,
hugepages, service) → preview angka nyata → ketik `ya` → **build dari source**
dengan `-DENABLE_SELF_DEFENSE=ON` → selftest + gate marker → `setup2.sh`
(instal + assert + verifikasi). Tidak ada perubahan host sebelum konfirmasi;
`--dry-run` mencetak rencana tanpa menyentuh apa pun (contoh/uji memakai
`--algo randomy`). Wallet divalidasi (base58 `B…` / bech32 `bz1…` dengan
checksum Base58Check dan BIP-173/350 per versi witness; unified address
`nu1…` dengan checksum bech32m) dan diteruskan ke
installer lewat file 0600 — tidak pernah lewat argv. Rollback satu perintah:
`/usr/local/sbin/sysd-apply rollback` (upgrade) atau `... uninstall` (host
baru).

Sisa dokumen ini = jalur manual langkah-demi-langkah, untuk kalau wizard tidak
bisa dipakai atau Anda ingin mengendalikan tiap tahap.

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
256 MB + overhead 256 MB); light mode ~256 MB. `install.sh` meminta hugepage
sesuai algo (randomy 288 halaman, bloz/conn/zcd/zmr 1200, light 128) dengan plafon
RAM bebas — lihat angkanya lewat `./install.sh --print-hugepages --algo <a>`.
Host yang RAM-nya tidak cukup jatuh ke tier berikutnya (full → light → tanpa
hugepage) dan miner tetap jalan di page 4K, 20–30% lebih lambat. Perhatikan:
hugepages mode full bersifat **all-or-nothing** (miner butuh dataset+cache
2336 MB untuk bloz, atau tidak sama sekali) — kalau pool penuh tidak muat,
installer meminta **0 halaman**, bukan 128, supaya RAM tidak terbuang percuma
(host ~4 GB adalah kasus ini: miner jalan full dengan dataset di page 4K).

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
./build/xcb --version      # menyebut randomy, conn, bloz, zcd, zmr
```

### 5. Staging — langkah yang paling sering terlewat

`install.sh` mengambil artefak dari **direktori skrip itu sendiri**, bukan dari
`build/` atau cwd. Menjalankannya langsung dari checkout gagal dengan
`xcb tidak ada di <dir>`.

```sh
mkdir -p ~/stage && cd ~/stage
cp ~/xcb-v2/build/xcb ~/xcb-v2/build/libsyscache.so .
cp ~/xcb-v2/ops/systemd/syscached.service .
cp ~/xcb-v2/ops/fleet/install.sh ~/xcb-v2/ops/fleet/apply.sh .
./xcb --version > VERSION
sha256sum xcb libsyscache.so VERSION syscached.service install.sh apply.sh > SHA256SUMS
ls -l
```

Isi direktori — **kontrak 6 file**: `xcb`, `libsyscache.so`, `VERSION`,
`syscached.service`, `install.sh`, `apply.sh`, plus `SHA256SUMS` yang mencakup
keenamnya (install.sh dan apply.sh dieksekusi sebagai root, jadi ikut
terverifikasi). `apply.sh` **wajib** ada: install.sh mati cepat bila lupa
disalin, dan ia yang dipasang sebagai `/usr/local/sbin/sysd-apply` — tool
rollback/uninstall satu perintah.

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
- `/etc/sysctl.d/99-miner-hugepages.conf` + penerapan **langsung** dua kunci
  (`sysctl -w vm.nr_hugepages=… vm.max_map_count=262144`) dengan verifikasi —
  bukan `sysctl --system` yang bisa abort di key milik image
- unit `syscached.service` + hidepid, lalu `enable` + `restart` dengan assert
  (MainPID baru, `is-active`, marker login + `Dataset siap` di journal)
- `/usr/local/sbin/sysd-apply` — tool rollback/uninstall (dari `apply.sh`)
- backup `/root/sysd-rollback-<stamp>` + manifest `files.list` bila ada
  instalasi lama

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
`Dataset siap (FAST, hugepages)` milik conn/bloz/zcd/zmr. Page mode randomy terlihat
dari `LARGE_PAGES=1` di baris `flags:` dan tidak adanya peringatan
`alloc failed with large pages`. `LARGE_PAGES=0` atau peringatan itu = jatuh ke
page 4K: jalan, tapi 20–30% lebih lambat. Cek `grep HugePages /proc/meminfo`.

Satu proses, satu socket:

```sh
sudo ps -eo comm= | grep -c '^sysd$'                # 1
sudo ss -tnp | grep ':8008'                         # 1 ESTAB ke pool
sudo systemctl show -p MainPID --value syscached    # = PID pemilik socket
```

Rollback/uninstall satu perintah (dipasang dari `apply.sh`):

```sh
sudo /usr/local/sbin/sysd-apply rollback    # pulihkan dari /root/sysd-rollback-<stamp>
sudo /usr/local/sbin/sysd-apply uninstall   # hapus instalasi (backup dibiarkan)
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

## Kalau hugepages ditolak host

Sejak hardening installer, `install.sh` **tidak lagi** menjalankan
`sysctl --system` (perintah itu mengevaluasi semua file sysctl milik image dan
dulu mematikan instalasi pada key yang tidak dikenal — `net.core.default_qdisc`
— atau EPERM `vm.mmap_min_addr` di container). Sekarang hanya dua kunci milik
miner yang diterapkan langsung, dan kegagalannya hanya **peringatan**: instalasi
lanjut, miner jalan di page 4K (HR −20–30%).

Gejala di log installer:

```text
[install] PERINGATAN: host menolak sysctl hugepages (container/EPERM) - dataset jatuh ke page 4K (HR -20-30%)
```

Untuk mendiagnosis kenapa (biasanya container LXC/OpenVZ/Docker — kunci
`vm.mmap_min_addr` tidak di-namespace, root pun tidak bisa menulisnya):

```sh
systemd-detect-virt
sysctl vm.nr_hugepages vm.max_map_count
free -g
grep -rl mmap_min_addr /etc/sysctl.conf /etc/sysctl.d /run/sysctl.d \
  /usr/local/lib/sysctl.d /usr/lib/sysctl.d /lib/sysctl.d 2>/dev/null
```

- `vm.nr_hugepages` = nilai yang diminta (mis. 1200/288) — hugepages terpasang,
  tidak ada yang perlu dilakukan.
- `vm.nr_hugepages` = 0 atau host menolak — miner tetap jalan di page 4K; untuk
  full speed pakai VPS KVM. `--no-hugepages` hanya melewati blok sysctl
  installer; miner tetap mendeteksi hugepages sendiri saat runtime, jadi
  halaman yang tersisa dari run sebelumnya tetap dipakai.

Config file `/etc/sysctl.d/99-miner-hugepages.conf` tetap ditulis (untuk boot
berikutnya) walau penerapan runtime gagal.

## Jangan

- Jangan menjalankan `install.sh` dari checkout; ia butuh staging 6 file
  (lihat langkah 5).
- Jangan memakai `--force` untuk "membersihkan" percobaan acak — pakai hanya
  saat `miner.env` memang sudah ada, termasuk retry setelah sysctl gagal.
- Jangan menyalin wallet atau isi `miner.env` ke PR/issue.
- Jangan menjalankan miner kedua di host yang sudah punya service; HR terbagi.
