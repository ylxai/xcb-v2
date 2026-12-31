# Arsitektur — gambaran

> Status: current · Diperbarui: 2026-12-31 · Basis: branch `feat/zmr-backend`

## Satu biner, lima backend

`xcb` adalah satu executable C++17. Backend dipilih saat runtime dengan
`-a/--algo` (default `randomy`), bukan lewat nama biner — pola yang sama
dengan cpuminer.

| Algo | Coin | Entry point | Transport |
|---|---|---|---|
| `randomy` | Core Coin (XCB) | `Miner` (`src/Miner.cpp`) | ETHPROXY, `StratumClient` |
| `conn` | ConnectCoin | `ConnMiner` (`src/ConnMiner.cpp`) | stratum TLS `ConnPool`, atau JSON-RPC `ConnRpc` (solo) |
| `bloz` | Block Zero | `bloz::run` (`src/bloz/BlozRun.cpp`) | stratum XMRig `BlozPool` |
| `zcd` | Zycord | `zcd::run` (`src/zcd/ZcdRun.cpp`) | stratum XMRig `ZcdPool` |
| `zmr` | Zecnero | `zmr::run` (`src/zmr/ZmrRun.cpp`) | stratum XMRig `ZmrPool` |

Alias yang diterima `Config::canonicalAlgo()` (`src/Config.cpp`):
`randomx` → `randomy`; `connectcoin` / `randomx-v2` / `randomxv2` → `conn`;
`blockzero` / `rx/blockzero` / `rx-blockzero` → `bloz`; `zycord` → `zcd`;
`zecnero` / `rx/zecnero2` / `randomx/zecnero2` / `rx/zmr2` /
`randomzecnero` → `zmr`.
Algo tak dikenal = exit non-zero, bukan fallback diam-diam ke backend lain.

Dispatch ada di `src/main.cpp` (conn, lalu bloz/zcd/zmr); sisanya masuk jalur
`randomy`.

## Peta modul

| Modul | Tanggung jawab | Batas |
|---|---|---|
| `src/Config.cpp/.hpp` | Parse env, `pool.cfg`, CLI; normalisasi algo; auto-detect RAM/page | Tidak membuka socket |
| `src/StratumClient.cpp/.hpp` | ETHPROXY: login, getWork, submitWork | Hanya backend randomy |
| `src/Miner.cpp/.hpp` | Thread pool, VM, nonce, share loop randomy | Memakai `Submitter` |
| `src/Submitter.cpp/.hpp` | Antrian submit async, bounded, drop-oldest | Hanya randomy |
| `src/ConnPool.cpp/.hpp` | Stratum CONN + TLS + backoff | Hanya backend conn |
| `src/ConnRpc.cpp/.hpp` | JSON-RPC `connectcoind` (solo) | Hanya backend conn |
| `src/ConnMiner.cpp/.hpp` | Template loop + worker RandomX V2 | Submit langsung ke pool/RPC |
| `src/bloz/` | Backend BLOZ: pool, job, miner, JSON, entry point | Pool dan parser sendiri |
| `src/zcd/` | Backend ZCD: pool, job, commitment, miner, JSON | Pool dan parser sendiri |
| `src/zmr/` | Backend ZMR: pool, job, commitment, miner, JSON | Pool dan parser sendiri |
| `src/Hashing/RandomXV2.*` | Wrapper Context/VM RandomX V2 (salt runtime opsional) | Dipakai conn/bloz/zcd/zmr |
| `src/Stats.cpp/.hpp` | Rolling hashrate, sparkline, ringkasan, JSON | Tidak menyentuh pool |
| `src/Dashboard.cpp/.hpp` | TUI FTXUI (Overview/Threads/Shares) | Hanya tampilan |
| `src/Log.cpp/.hpp` | Logger thread-safe, level, warna, JSON | Tidak menyentuh pool |
| `src/SelfDefense.cpp/.hpp` | Anti-debug + scrub environment | Hanya saat `ENABLE_SELF_DEFENSE=ON` |
| `src/Sha3_512.*` | SHA3-512 satu blok (hot path 40 B) | Hot path randomy |
| `src/TargetNorm.hpp` | Normalisasi target 60 → 64 hex | Dipakai StratumClient |

## Batas komponen

- **Pool client tidak dibagi antar backend.** `StratumClient` (ETHPROXY),
  `ConnPool` (CONN), `BlozPool`, `ZcdPool`, dan `ZmrPool` (XMRig) terpisah.
  Salah backend = semua share ditolak, karena itu pemilihan algo divalidasi
  lebih dulu.
- **Library hash:** RandomY punya library sendiri; CONN/BLOZ/ZCD/ZMR memakai
  `randomx_v2`. Simbol `randomx_v2` di-prefix `rxv2_` supaya tidak bentrok
  dengan RandomY yang mengekspor `randomx_*`. ZMR memakai salt Argon2 runtime
  lewat `randomx_init_cache_with_salt()` di library yang sama.
- **Satu proses = satu algo.** Tidak ada backend yang berjalan bersamaan;
  `-a` memilih satu jalur saja.
- **Tidak ada dev fee atau switch wallet.** Semua hash masuk ke wallet yang
  dikonfigurasi.

## Bentuk build

- CMake ≥ 3.12, C++17, `-march=x86-64-v3` (x86) atau `armv8-a+crypto`
  (aarch64). `PORTABLE=ON` menurunkan baseline x86 ke `x86-64-v2`.
- Non-Debug: `-O3`, LTO, dan `-s` (stripped). Build musl mematikan LTO
  otomatis karena `-flto` + fortify gagal di Alpine.
- Dependensi: submodule `external/RandomY` dan `external/FTXUI`; vendored
  `external/randomx-v2`; OpenSSL.
- `libsyscache.so` adalah target `randomx_v2` dengan nama netral. RPATH
  `$ORIGIN`, jadi library harus berada di direktori yang sama dengan biner.
- `ENABLE_SELF_DEFENSE=ON` menambah anti-debug dan scrub environment. Default
  OFF; artefak CI `xcb-2204-sd` yang memakainya.
- `--version` mencetak `xcb <versi> (randomy, conn, bloz, zcd, zmr; <commit>)`.
  Commit diambil saat configure dari `git rev-parse --short HEAD`; build dari
  tarball tanpa `.git` mencetak `unknown`.

## Yang sengaja tidak ada

- Container atau Kubernetes: deployment lewat systemd + artefak CI.
- Binary terpisah per coin: satu artefak `xcb-2204` melayani kelima backend.
- Wrapper shell di host: unit menunjuk langsung ke `/usr/local/sbin/sysd`.
