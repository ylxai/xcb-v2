# Plan remediasi audit 2026-12-03

> Status: current · Diperbarui: 2026-12-03 · Basis: `main` `0fb75c5`

Rencana eksekusi untuk 13 temuan (T1–T13) yang dilaporkan 2026-12-03 dan
diverifikasi terhadap kode: **12 nyata, T7 bukan cacat, T3 inert**. Ini daftar
kerja aktif, bukan sejarah — jejak audit ada di
[reference/audit-history.md](../reference/audit-history.md).

## Aturan yang mengikat semua PR

- **Build dan test hanya di `fl`**, lewat ssh. Tidak ada `cmake --build`,
  `ctest`, `sh -n`, `shellcheck`, `sha256sum -c`, parse YAML/config dengan
  interpreter lokal, atau `--version`/`--selftest` di mesin lokal. "Cuma
  checksum" bukan pengecualian.
- Yang tetap lokal: Read, Grep, `git log/status/diff`, `gh`, `ls`, `cat`.
- Laporkan batasnya sebagai `ssh <host> '…'` atau "di fl", bukan sekadar klaim.
- Satu fase = satu PR; test milik batch ikut di PR batch itu, bukan ditumpuk
  ke belakang.
- Merge hanya atas instruksi eksplisit.
- Build di `fl` berebut empat core dengan miner yang jalan, jadi HR turun
  selama build — normal, bukan regresi.

## Verdict

| # | Temuan | Verdict | Jalur |
|---|---|---|---|
| T1 | `ZcdPool` menahan `m_ioMu` selama `recvLine` 5 s | nyata | laten (ZCD) |
| T2 | `ConnRpc` menerima `https://` tapi bicara plaintext | nyata | laten (CONN) |
| T3 | `-p` flag mati (`PoolConfig::password` tidak pernah dibaca) | nyata, inert | — |
| T4 | env `WALLET` tidak mengisi pool yang dibuat `-o` | nyata | kontrak config |
| T5 | `StratumClient` DNS, send parsial, tanpa timeout | nyata | **live** |
| T6 | `ConnRpc::m_id` non-atomik | nyata (UB), dampak nol | laten (CONN) |
| T7 | baca `difficulty` di luar lock | **bukan cacat** | — |
| T8 | blok solo bisa kehilangan tx dan meninggalkan `done=true` | nyata | laten (CONN solo) |
| T9 | tiga backend pool duplikat | nyata, struktural | ditunda |
| T10 | parser `pool.cfg` terlalu permisif | nyata | kontrak config |
| T11 | string dari pool sampai ke terminal mentah | nyata | **live** |
| T12 | `mine.sh` algo-blind + unit systemd tanpa `User=` | nyata | T12b fleet-live |
| T13 | tanpa `-Wall`/`-Wextra`, tanpa sanitizer, test kurang | nyata | enabler |

"Live" berarti menyentuh kode yang fleet jalankan: randomy lewat `Miner` +
`StratumClient` (`src/main.cpp` mengarahkan conn ke `ConnMiner`, bloz/zcd ke
run masing-masing). Live bukan berarti mendesak — counter `A`/`R`/`S` bersih,
jadi ini risiko yang belum menyala, bukan kerusakan aktif.

Dua koreksi yang mudah salah dibaca:

- **T11 hidup di jalur randomy** lewat dua sink yang tidak disebut audit:
  `src/StratumClient.cpp:424` (`lg::error("sysd", "Auth error: '" + err + "'")`,
  `err` dari `json_error_reason(resp)`) dan `:515`
  (`lg::debug("sysd", "Notification: " + method)`). Sink yang disebut audit,
  `src/Miner.cpp:369`, justru aman — `jobId` = `header.substr(0,16)` dari header
  yang divalidasi 64 hex (`src/StratumClient.cpp:454,493`).
- **T6 bukan bug fungsional.** `call()` tidak pernah membandingkan id respons,
  dan tiap request JSON-RPC memakai koneksi HTTP sendiri (`Connection: close`),
  jadi id duplikat tidak menukar balasan. Yang tersisa hanya UB pada `m_id++`.

## Urutan PR

| PR | Isi | Sifat | Status |
|---|---|---|---|
| 1 | T5 + hapus deklarasi mati `sendFrame` | live path, wajib jalan di `fl` lawan pool nyata | merged `16d6c7a` |
| 2 | T11 sanitasi di `lg::line` | live path, kecil | merged `0fb75c5` |
| 3 | T6 (atomic `m_id`) + T8 (abort/reset blok solo) + T2 (tolak skema non-`http`) | jalur CONN (`ConnRpc`/`ConnMiner`) | **dilewati** |
| 4 | T4 + T10 + T3 | kontrak config; T3 menyentuh login XCB **dan** BLOZ | berikutnya |
| 5 | T1 port `m_outBuf`/`flushOutLocked` dari `BlozPool` | jalur ZCD | **dilewati** |
| 6 | T12a `--print-mem` + `mine.sh` algo-aware | helper dev | |
| 7 | T12b systemd hardening | fleet, kanari `fl` dulu | |
| 8 | T13 warning + ASan/UBSan + ekstraksi parser | enabler | |

**PR 3 dan PR 5 dilewati 2026-12-03** karena fokusnya XCB dan BLOZ. `ConnRpc`
dipakai hanya oleh `ConnMiner` solo dan `ZcdPool` hanya oleh backend ZCD, jadi
keduanya tidak pernah dieksekusi di fleet — memperbaikinya tidak menambah
keandalan fleet, sementara review dan verifikasinya tetap berbiaya. Keputusan
dan desainnya tetap berlaku kalau pekerjaan CONN atau ZCD dilanjutkan nanti.

Urutan efektif setelah PR 2: **PR 4 → PR 6 → PR 7 → PR 8**.

PR 8 diekstrak setelah PR 1–2 karena memindahkan kode dari
`src/StratumClient.cpp`. Kalau PR 3 dikerjakan nanti, ia menyentuh
`src/ConnRpc.cpp` dan harus jalan sebelum ekstraksi parser.

## Keputusan

- **T2 — tolak skema non-`http`.** RPC ConnectCoin itu HTTP polos dan node
  remote diakses lewat SSH tunnel, jadi `https://` tidak pernah berfungsi;
  menolaknya tidak merusak konfigurasi yang bekerja. Implementasi:
  `parseRpcUrl` header-only (meniru `src/HostPort.hpp`), `validate()` dipanggil
  dari `ConnMiner::start`, penjaga di awal `httpPost`, dan pesan error yang
  menyebut solusinya. Dijadwalkan di PR 3 (satu area dengan T6/T8), yang
  **dilewati 2026-12-03** — lihat Urutan PR.
- **T3 — plumb, bukan hapus.** Field password di protokol stratum/ethproxy
  adalah tempat konvensional untuk opsi pool seperti difficulty tetap
  (`-p d=1000`), bukan cuma password. Di kode kita field itu dibuang
  seluruhnya: `PoolConfig::password` ditulis di `src/Config.cpp:521` dan
  di-default di `src/Config.hpp:19`, lalu tidak pernah dibaca, sementara
  keempat login menulis `"x"` hardcode (`src/StratumClient.cpp:400`,
  `src/ConnPool.cpp:247`, `src/BlozPool.cpp:362`, `src/ZcdPool.cpp:302`).
  Perbaikan: simpan `cliPassword`, terapkan setelah loop argumen
  (order-independent seperti `cliWallet`), lalu pakai `p.password` di keempat
  login — satu PR, keempat situs. `--conn-pass`/`CONN_PASS` adalah field lain
  yang hidup (`src/Config.hpp:56` → `ConnRpc.cpp:364`); jangan disentuh.
- **T9 — ditunda.** Tiga pool berbeda di titik yang penting (model lock submit,
  id algo, fungsi commitment), jadi merge berisiko tinggi. Irisan aman hanya
  parser JSON → `src/JsonUtil.hpp`, dikerjakan saat backend berikutnya disentuh.
- **T7 — dibuang.** Satu penulis (`src/Miner.cpp:365`), thread yang sama dengan
  pembacanya (`:371`); bukan race dan bukan cacat.

## Temuan tambahan dari tim

- `StratumClient::sendFrame` dideklarasikan di `src/StratumClient.hpp:63` dan
  tidak pernah didefinisikan — deklarasi mati; build `-Wall` menandainya.
- `sendLine` (`src/StratumClient.cpp:205-211`) mengabaikan nilai balik `send()`
  dan tidak menangani tulisan parsial — bentuk lebih tajam dari T5.
  `submitShare` memeriksa panjang penuh (`:577`), `sendLine` tidak.
- `ConnMiner` membaca `curKey`/`curPrev`/`curHeight` tanpa mutex, tetapi mode
  pool dan mode solo saling eksklusif (`src/ConnMiner.cpp:928` vs `:1011`),
  jadi belum terjangkau — laten.

## Terbuka

- Apakah pool yang dipakai benar-benar membaca `d=` di field password.
  CatchThatRabbit menerima field-nya (miner resminya mengirim
  `params:[wallet,"X"]`), tetapi `d=` belum terbukti — cek langsung ke pool.
- Jumlah warning `-Wall -Wextra` di `src/` belum diukur. Ukur dulu di `fl`;
  dari situ tentukan apakah PR 8 jalan lebih awal sebagai jaring atau paralel.
