# Backend dan aturan share

> Status: current · Diperbarui: 2026-12-31 · Basis: branch `feat/zmr-backend`

Lima backend berbagi satu biner, tetapi protokol, bentuk job, dan aturan
share-nya berbeda. Kesalahan paling mahal di repo ini adalah memakai aturan
share backend lain: share akan ditolak tanpa error yang jelas.

| Algo | PoW | Dataset | Transport default | Aturan share |
|---|---|---|---|---|
| `randomy` | RandomY (fork RandomX v1.2.1) | 264 MB full / 256 MB light | ETHPROXY TCP | 8 byte pertama digest RandomY, big-endian, `<` target |
| `conn` | RandomX V2 (VM 384 instruksi) | ~2 GiB | stratum TLS | digest vs target dari template |
| `bloz` | RandomX v1 (program 256 instruksi) atas header 80 B | ~2 GiB | XMRig `rx/blockzero`, plain | `digest[24..31]` LE `<` target |
| `zcd` | RandomX V2 | ~2 GiB | XMRig `rx/2`, TLS | `blake2b-256(blob‖digest)[24..31]` LE `<` target |
| `zmr` | RandomX V2 + salt `ZecneroRX\x01` atas header 140 B | ~2 GiB | XMRig `rx/zecnero2`, plain | `blake2b-256(blob‖digest)[24..31]` LE `<` target |

## randomy — Core Coin

- Protokol ETHPROXY: `eth_submitLogin`, `eth_getWork`, `eth_submitWork`.
  `StratumClient` yang menangani, lewat TCP polos — client ini tidak memakai
  TLS. `POOL_TLS`/`POOL_PLAIN` tidak berlaku untuk backend randomy.
- Target dari pool bisa 60 hex char (CatchThatRabbit). `TargetNorm` menambal
  ke 64 char — tanpa ini target 65.536× terlalu mudah dan share tidak
  dikreditkan (lihat [audit-history](../reference/audit-history.md)).
- Header 40 byte (32 byte header + 8 byte nonce LE) di-hash SHA3-512 menjadi
  64 byte seed; `randomx_calculate_hash` (RandomY) menghitung digest 32 byte
  dari seed itu. Nilai share = 8 byte pertama digest, dibaca big-endian,
  dibandingkan `< target` (`src/Miner.cpp:593-603`).
- Nonce awal diacak per job (`src/Miner.cpp:74`), supaya dua miner pada job
  yang sama tidak menghitung deret nonce identik.
- Full mode memakai dataset 264 MB; light mode cache 256 MB. Auto-detect
  memilih light kalau RAM/cgroup di bawah ambang (776 MB).
- Counter: `A` accepted, `R` rejected, `W` wasted (dibuang lokal: job sudah
  berganti, koneksi hilang, atau antrian submit penuh). `found` = total share
  ditemukan.
- Catatan pool: CatchThatRabbit menjawab `result:true` untuk submit apa pun.
  Di pool itu `A` adalah ACK, bukan bukti kredit. Verifikasi kredit selalu di
  sisi pool, bukan dari `A` lokal.

## conn — ConnectCoin

- RandomX V2: dataset ~2 GiB, VM 384 instruksi, key epoch dari
  `getblocktemplate`. Dataset butuh ~2 GiB RAM per proses, bukan per thread.
- Dua mode: pool stratum TLS (`--conn-pool`, rplant default port 17194;
  `--conn-pool-plain` mematikan TLS) atau solo lewat `connectcoind`
  (`--conn-rpc`, cookie default `~/.connectcoin/.cookie`).
- `--nonce-offset` / `CONN_NONCE_OFFSET` (32-bit) memisahkan rentang nonce
  antar host yang solo ke node yang sama. Default 0 = semua host mulai dari
  nonce yang sama.
- Key epoch berganti mengikuti height. Observasi lapangan: height ≡ 64
  (mod 12288), sekitar 34 jam. Jangan hardcode; nilainya datang dari job.
- Counter: `A` accepted, `R` rejected pool, `S` dropped lokal (share untuk job
  yang sudah diganti). `found = A + R + S`.
- TLS diverifikasi penuh secara default. Pool self-signed butuh
  `CONN_TLS_INSECURE=1`; miner menulis peringatan eksplisit saat aktif.
- Reconnect memakai backoff 2→30 detik; delay baru di-reset setelah sesi
  bertahan ≥60 detik.

## bloz — Block Zero

- PoW: RandomX **v1** (program 256 instruksi) atas header 80 byte. Nonce ada
  di offset 76..79, little-endian. Tidak ada commitment.
- Aturan share: digest RandomX mentah, dibaca byte 24..31 sebagai `uint64`
  little-endian, dibandingkan ketat `< target`
  (`src/bloz/BlozJob.cpp:54-60`).
- Job: `algo` harus `rx/blockzero`; blob tepat 80 byte; target 8 byte.
  Backend menolak algo lain, bukan menerima lalu gagal submit.
- Batch 16 nonce per pass VM (`BATCH` di `src/bloz/BlozMiner.cpp`), dengan
  satu counter nonce atomik per `Work`.
- Share yang job-nya sudah berganti sebelum submit dibuang lokal, karena pool
  pasti menjawab `stale share`.
- Transport default plain di rplant port 7170; `--tls` untuk pool TLS.

Aturan share dikunci selftest backend (`BlozRun`); parser job diuji
`tests/bloz_job_test.cpp`.

## zcd — Zycord

- Job `rx/2`: blob 43 byte (seed 32 B, 7 B nol, nonce `uint32` LE di offset
  39), target 8 byte.
- Aturan share: `commitment = blake2b-256(blob ‖ digest)`, lalu byte 24..31
  commitment dibaca LE dan dibandingkan `< target`
  (`src/zcd/ZcdCommitment.hpp`). Ini bukan pilihan: XMRig 6.26+ memfilter
  share pada limb yang sama.
- Commitment dihitung untuk setiap nonce; hanya kandidat yang lolos target
  yang disubmit.
- Cek pergantian job tiap 64 hash, bukan tiap hash, untuk menjaga hashrate.
- Pool default `randomx.rplant.xyz:17197`, TLS default; `--plain` mematikan.
- Aturan ini dikunci `tests/zcd_commitment_test.cpp`.

## zmr — Zecnero

- Job `rx/zecnero2`: blob 140 byte (header Zecnero — version 4, prevhash 32,
  merkle 32, hashBlockCommitments 32, time 4, bits 4, nonce 32), target 8
  byte LE. Nonce miner `uint32` LE ada di offset 108..111; byte 112..139
  extra nonce pool. `seed_hash` 64 hex = key RandomX epoch.
- Hash = RandomX **v2** (program 384) dengan salt Argon2 runtime
  `"ZecneroRX\x01"` (10 byte). Salt bawaan library `"RandomX\x03"`
  menghasilkan hash berbeda dan semua share ditolak. Salt hanya dipakai saat
  inisialisasi cache; dataset/VM mengikuti.
- Aturan share sama dengan ZCD: `commitment = blake2b-256(blob ‖ digest)`,
  byte 24..31 commitment dibaca LE dan dibandingkan ketat `< target`.
  Field submit: `result` = commitment, `commitment` = digest mentah.
- Keepalive: bila balasan login mengiklankan ekstensi `keepalive`, miner
  mengirim `keepalived` tiap 60 detik tanpa trafik; balasan berstatus
  `KEEPALIVED` tidak dihitung accepted/rejected.
- Algo lain (`rx/2`, `rx/0`) ditolak parser, bukan diterima lalu gagal submit.
- Pool default `stratum-eu.rplant.xyz:7135`, plain; `--tls` untuk `:17135`.
  Key berganti tiap 2.048 blok (~42,7 jam), memicu rebuild dataset ~2 GiB.
- Aturan ini dikunci `tests/zmr_commitment_test.cpp`, `tests/zmr_job_test.cpp`,
  dan 19 vektor resmi `tests/zmr_vectors_v2.json` (`tests/zmr_vectors_test.cpp`).

## Ringkasan counter di log

| Backend | Baris periodik | Arti |
|---|---|---|
| randomy | 5 detik, `HR … | A n R n W n | diff …` | `A` accepted, `R` rejected, `W` wasted |
| conn | 10 detik, `A n R n S n` | `S` = drop lokal karena job stale |
| bloz/zcd/zmr | 10 detik, `hash n | found n` | tidak ada segmen A/R di baris periodik |

Detail dan cara membaca angka ada di
[reference/log-counters.md](../reference/log-counters.md).
