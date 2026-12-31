# Konfigurasi

> Status: current · Diperbarui: 2026-12-06 · Basis: `main` `0fb75c5`

## Precedence

**CLI flags > environment > `pool.cfg`.**

Pembacaan file:

1. Kalau `WALLET` **dan** `POOL` sudah di-set di environment, `pool.cfg`
   dilewati.
2. Kalau tidak, `Config::loadChain()` mencoba berurutan: `./pool.cfg`
   (prioritas tertinggi), `/etc/syscache/pool.cfg`, `~/xcb/pool.cfg`
   (terendah).
3. File pertama yang berisi key backend (`algo`, `server[N]`, `conn_rpc`,
   `conn_address`) menjadi basis. File sebelumnya yang hanya berisi partial
   menimpa key yang benar-benar mereka set; **file setelah basis tidak
   dibaca**. Kalau tidak ada file berbackend, semua file yang terbuka
   digabung dengan file terakhir sebagai basis dan file lokal menang.
4. Env menimpa nilai file; CLI menimpa keduanya.

Di host fleet, config tidak memakai `pool.cfg`: systemd membaca
`/etc/sysd/miner.env` lewat `EnvironmentFile`.

## Environment

### Inti

| Variable | Default | Arti |
|---|---|---|
| `ALGO` | `randomy` | `randomy` / `conn` / `bloz` / `zcd` / `zmr` (alias diterima) |
| `WALLET` | — | alamat reward; wajib untuk pool |
| `POOL` | — (port 8008) | `host:port` pool; host wajib untuk mode pool |
| `WORKER` | `worker` | nama worker; `auto` = hostname yang dibersihkan |
| `THREADS` | kosong | jumlah thread; kosong = jumlah core (di Android dibatasi kuota cgroup CPU) |
| `FULL_MEM` | auto | `1` full dataset, `0` light |
| `LARGE_PAGES` | auto | `1` hugepages, `0` memori biasa |
| `LOG_SHARES` | false | `1` cetak setiap share |
| `LOG_FORMAT` | text | `json` = satu objek JSON per baris |
| `LOG_LEVEL` | `info` | `debug` / `info` / `warn` / `error` |
| `REPORT_HASHRATE` | — | tidak dipakai; `eth_submitHashrate` tetap dikirim tiap 60 s saat pool terhubung |
| `POLL_MS` | 1000 | interval poll job (200–600000) |
| `BENCHMARK` | 0 | jumlah nonce benchmark tanpa pool |

### Transport dan backend

| Variable | Berlaku | Arti |
|---|---|---|
| `POOL_TLS` | bloz/zcd/zmr | paksa TLS |
| `POOL_PLAIN` | bloz/zcd/zmr | paksa non-TLS |
| `CONN_POOL` | conn | alias pool CONN (ditulis installer bersama `POOL`) |
| `CONN_ADDRESS` | conn | alamat reward CONN (legacy) |
| `CONN_RPC` | conn | URL `connectcoind` untuk solo |
| `CONN_USER` / `CONN_PASS` | conn | kredensial RPC |
| `CONN_COOKIE` | conn | path cookie RPC |
| `CONN_NONCE_OFFSET` | conn | offset nonce 32-bit |
| `CONN_TLS_INSECURE` | conn | matikan verifikasi sertifikat (self-signed) |

`POOL_TLS`/`POOL_PLAIN` **tidak** berlaku untuk `randomy` (client ETHPROXY
selalu plain TCP) maupun `conn` (TLS CONN selalu aktif kecuali
`--conn-pool-plain`).

### Perilaku `WORKER=auto`

Hostname dibersihkan: hanya huruf/angka/`-`/`_`, dipotong di titik pertama
(`mesin.domain.tld` → `mesin`), maksimal 32 karakter, fallback `worker`.
Berlaku juga untuk `-u wallet.auto`.

## CLI

| Flag | Arti |
|---|---|
| `-a`, `--algo ALGO` | pilih backend |
| `-o HOST:PORT` | override pool |
| `-u WALLET[.WORKER]` | override wallet/worker |
| `-p PASS` | password pool (jika dipakai) |
| `-t N` | jumlah thread |
| `--light` | paksa light mode |
| `--no-jit` | matikan JIT |
| `--ui=MODE` | `auto` / `ftxui` / `ansi` / `log` |
| `--benchmark N` | benchmark N nonce, tanpa pool |
| `--selftest` | verifikasi hash + backend, tanpa pool |
| `--version` | versi + daftar backend + commit |
| `--conn-pool HOST:PORT` | pool CONN |
| `--conn-pool-plain` | matikan TLS pool CONN |
| `--conn-rpc URL` | RPC solo CONN |
| `--conn-user` / `--conn-pass` | kredensial RPC |
| `--conn-cookie PATH` | cookie RPC |
| `--address` / `--conn-address` | alamat reward CONN |
| `--nonce-offset N` | offset nonce CONN |
| `--tls` / `--plain` | paksa transport bloz/zcd/zmr |
| `--thp=auto\|off` | collapse dataset ke THP bila hugepages tidak terpakai (default `off`; `auto` di Android) |

`--thp=auto` meminta kernel meng-collapse dataset ke transparent hugepages
setelah inisialisasi, hanya bila hugepages eksplisit tidak terpakai
(alokasi gagal atau `--no-large-pages`). Di host yang berhasil mendapat
hugepages, flag ini tidak berefek. Default mati di Linux dan aktif di
Android/Termux (`__ANDROID__`), karena build Android tanpa root tidak bisa
hugepages eksplisit.

## `pool.cfg`

```ini
wallet=<alamat>
worker=auto
threads=4
light=false

server[1]=<host>
port[1]=<port>
server[2]=<host>
port[2]=<port>

# Opsional per backend
algo=bloz
tls=false
conn_rpc=http://127.0.0.1:48172
conn_nonce_offset=1000000
```

Key yang dikenali: `wallet`, `worker`, `threads`, `light`, `no_jit`, `no_aes`,
`algo`, `tls`, `plain`, `conn_rpc`, `conn_cookie`, `conn_address`,
`conn_nonce_offset`, `server[N]`, `port[N]`. `port[N]` tanpa `server[N]`
bukan backend dan diabaikan.

## Auto-detect

`Config::autoDetect()` memilih `FULL_MEM` dan `LARGE_PAGES` dari RAM
tersedia/cgroup dan hugepages yang bebas. Nilai paksa lewat env/CLI
menonaktifkan auto untuk variabel itu. Kalau auto salah pilih karena batas
cgroup, log menulis `auto FULL_MEM=0` / `auto LARGE_PAGES=0` — baca baris itu
sebelum menyalahkan hardware.

## Keamanan config

- File env host: `0600`, root. Jangan menyalin ke repo atau tiket.
- `ExecStartPre` sengaja memakai `$VAR`, bukan `${VAR}`; bentuk kurawal
  di-expand systemd dan nilainya masuk ke `argv` child.
- `--version` dan log tidak mencetak wallet penuh pada build self-defense
  (6 karakter awal + 4 akhir).
