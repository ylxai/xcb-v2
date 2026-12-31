# Runtime — thread, job, submit, statistik

> Status: current · Diperbarui: 2026-12-31 · Basis: branch `feat/zmr-backend`

## Urutan startup

1. `Config::parse()` membaca env, lalu `pool.cfg` (kalau `WALLET` + `POOL` env
   tidak lengkap), lalu CLI. Precedence: **CLI > env > `pool.cfg`**.
2. Algo dinormalisasi; algo tak dikenal exit non-zero.
3. Auto-detect RAM dan hugepages menentukan `FULL_MEM` / `LARGE_PAGES`
   (bisa dipaksa lewat env).
4. Backend membuat engine/dataset, lalu login ke pool.
5. Loop job berjalan sampai SIGINT/SIGTERM.

`--selftest` berjalan tanpa pool. `--benchmark` hanya berlaku untuk
`randomy`; `-a bloz`/`-a zcd`/`-a zmr` menolaknya, dan `-a conn` mengabaikannya
lalu tetap memulai backend (RPC/pool). Jangan memakai `-a conn --benchmark`
sebagai tes offline.

## Model thread per backend

| Backend | Thread | Nonce | Submit |
|---|---|---|---|
| randomy | N worker, satu VM per worker | counter global, diacak per job | `Submitter` async |
| conn | N worker, engine per seed | `--nonce-offset` + counter | langsung ke `ConnPool`/`ConnRpc` |
| bloz | N worker, batch 16 nonce | counter atomik per `Work` | langsung ke `BlozPool` |
| zcd | N worker | counter atomik per `Work` | langsung ke `ZcdPool` |
| zmr | N worker | counter atomik per `Work` | langsung ke `ZmrPool` |

### randomy

`Miner` membuat thread sebanyak `THREADS` (kosong = jumlah core). Setiap
worker punya VM sendiri; dataset/cache dibagi. Nonce awal diacak per job
supaya dua miner pada job yang sama tidak menghitung deret identik. Share
yang lolos target masuk `Submitter` — antrian bounded 64, kebijakan
drop-oldest — lalu dikirim ke pool secara asynchronous. Dengan begitu hot
path hashing tidak menunggu jaringan.

### conn

`ConnMiner` mengambil template dari `getblocktemplate` (solo) atau job dari
`ConnPool`, membangun engine untuk seed tersebut, lalu menjalankan worker.
Saat seed berganti, engine lama dilepas **sebelum** dataset baru
dialokasikan; kalau tidak, dua dataset 2 GiB bisa menghabiskan hugepages.
Akses `SSL_read`/`SSL_write` dilindungi satu mutex I/O, sementara `poll()`
dilakukan di luar lock supaya submit tidak tertahan pembacaan job.

### bloz

Setiap pass VM menghitung 16 nonce sekaligus (`hashFirst` + `hashNext` +
`hashLast`). Satu counter atomik membagikan nomor nonce ke semua worker.
Sebelum submit, worker memeriksa generasi job; kalau job sudah berganti,
share dibuang lokal karena pool pasti menjawab `stale share`.

### zcd

Satu hash per nonce, commitment `blake2b-256(blob‖digest)` dihitung untuk
setiap nonce. Pemeriksaan pergantian job dilakukan tiap 64 hash agar dua
atomic load per hash tidak memotong hashrate. Kandidat yang lolos target
langsung disubmit; share dari generasi job lama dibuang.

### zmr

Sama dengan ZCD (satu hash per nonce, commitment dihitung tiap nonce, cek
generasi job tiap 64 hash), tetapi blob 140 byte dengan nonce `uint32` LE di
offset 108 dan engine RandomX v2 memakai salt Argon2 `"ZecneroRX\x01"`.
Seed (`seed_hash`) berganti tiap 2.048 blok; engine lama dilepas sebelum
dataset baru dialokasikan, sama seperti CONN. Pool dengan ekstensi
`keepalive` dikirimi `keepalived` tiap 60 detik tanpa trafik.

## Statistik dan log

- `randomy`: baris periodik tiap 5 detik; `conn`/`bloz`/`zcd`/`zmr`: tiap 10 detik.
- Tabel detail `randomy` tiap 60 detik.
- `LOG_FORMAT=json` menghasilkan satu objek JSON per baris untuk monitoring.
- `LOG_LEVEL=debug|info|warn|error` (default `info`).
- `LOG_SHARES=1` mencetak setiap share; default quiet karena pool difficulty
  rendah bisa menghasilkan ribuan share per detik.
- Dashboard FTXUI punya tiga tab: Overview (hashrate + sparkline 48 detik),
  Threads (rate/share per worker), Shares (statistik + event).
- `--ui=auto|ftxui|ansi|log`. `auto` jatuh ke log line kalau bukan TTY, jadi
  aman untuk CI dan systemd.

Arti angka `A/R/W/S/found` ada di
[reference/log-counters.md](../reference/log-counters.md).

## Page mode dan memori

- RandomY: dataset 264 MB (256 MiB + 8 MiB); puncak RSS saat init ~524 MB
  karena dataset dan cache hidup bersamaan, lalu turun ke ~266 MB.
- RandomX V2 (conn/bloz/zcd/zmr): dataset ~2 GiB per proses.
- Hugepages 2 MB dipesan lewat `vm.nr_hugepages=1200` (2,4 GB). RandomX
  memilih hugepages atau page 4K saat seed berubah; page 4K kehilangan
  sekitar 20–30% hashrate. Restart miner memulihkan hugepages.
- Kalau engine jatuh ke 4K, log menulis peringatan
  `dataset RandomX jatuh ke 4K page`. Cek `HugePages_Free` sebelum menyalahkan
  hal lain.
- Miner lain yang masih memegang hugepages bisa membuat host ini gagal
  mendapatkannya. Satu host harus menjalankan tepat satu miner.

## Sinyal dan penghentian

`SIGINT`/`SIGTERM` hanya men-set flag atomik; loop berhenti sendiri dan
proses keluar bersih. `PTRACE_TRACEME` sengaja tidak dipakai: dengan systemd
sebagai parent, setiap sinyal akan berhenti di `TASK_TRACED` dan
`systemctl stop` menggantung sampai `TimeoutStopSec`.

Build `ENABLE_SELF_DEFENSE=ON` menambahkan:

- deteksi `TracerPid != 0` saat startup,
- `PR_SET_DUMPABLE=0` + `RLIMIT_CORE=0`,
- `scrub_environ()` untuk variabel rahasia (`WALLET`, `CONN_*`),
- redaksi wallet di log (6 karakter awal + 4 akhir).

Batasnya: root tetap bisa melihat dan menghentikan proses. Ini menargetkan
pengintaian userland, bukan kernel.
