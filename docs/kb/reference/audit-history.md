# Jejak audit dan remediasi

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `00ae3f0`

Dokumen ini mencatat audit yang pernah dilakukan, hasilnya, dan apa yang
sudah/ belum ditindaklanjuti. Ini sejarah, bukan daftar tugas aktif.

## Audit 2026-11-06

- Cakupan: `src/`, `ops/`, `mine.sh`, `setup.sh`, `build.sh`, `CMakeLists.txt`.
- Hasil: 4 High, 6 Medium, 5 Low.
- Verifikasi independen (`docs/review/04-verifikasi.md`): 14 dari 15 temuan
  valid; **L2 tidak valid** (bukan out-of-bounds read). H1/H2 hanya aktif
  pada build `ENABLE_SELF_DEFENSE=ON`; H4 valid tetapi severity berlebihan.
- Beberapa kutipan kode di dokumen 01–03 tidak cocok dengan repo dan tidak
  boleh dipakai sebagai dasar patch.

Dokumen lengkap: [`docs/review/`](../../review/README.md).

## Remediasi

| Tanggal | Perubahan | Commit / PR |
|---|---|---|
| 2026-11-07 | Page-mode fix (dataset tidak jatuh ke 4K setelah seed) | `870433f`, PR #17 |
| 2026-11-08 | Batch perbaikan audit (H1/H2, submitter, parser, dll.) | `18f8fb5`, PR #20 |
| 2026-11-10 | Target 60 hex dinormalisasi ke 64 (share XCB tidak dikreditkan) | `521cd90`, PR #26 |
| 2026-11-22 | Job-race BLOZ/ZCD + self-defense masuk `main` | `48cd47b`, PR #34 |
| 2026-12-01 | Tool switch coin (stop-signal, snapshot, verifier) | `0b2001f` PR #39, `043c1bd` PR #40 |
| 2026-12-01 | Unit profil `syscached@a/b` + `sysd-profile` | `11c3ef9`, PR #41 |
| 2026-12-01 | Hapus `ops/instabox` yang basi | `00ae3f0`, PR #42 |

## Terbuka

- **PR #35** (`fix/catchthatrabbit-login-params`, head `fd9fe94`) masih
  `OPEN`. Perbaikan mengirim alamat mentah di `params[0]` untuk
  `eth_submitLogin`; tanpa itu CatchThatRabbit menolak login dengan
  `Invalid address`. Binary fleet saat ini berasal dari artefak PR tersebut
  dan melaporkan merge-ref `364fd69`, tetapi `main` belum memuat perbaikannya.
- **Investigasi job-race `agents-2`** (2026-11-22): HR stabil, job masuk,
  `found 0` selama 11 menit; restart memulihkan. Diparkir sebagai pekerjaan
  terpisah; lihat [runbook](../runbooks/incident-found-zero.md).
- **Dokumen yang masih perlu dikoreksi** (belum diubah di PR KB ini):
  - `README.md` bagian BLOZ menyebut aturan share `blake2b`; yang benar
    digest mentah (`src/bloz/BlozJob.cpp:60`).
  - `docs/HANDOFF.md` masih status 2026-11-06, 6 host, `main` `870433f`.
  - `docs/FLEET-TOPOLOGY.md` masih 6 worker dan menyebut `ai-workers` tidak
    ada.
  - `ops/fleet/README.md` masih berjudul "fleet xcb CONN" dan menyebut
    worker semua 22.04.

## Pelajaran yang sudah dikunci di kode

- Target pool harus dinormalisasi sebelum dibandingkan.
- Aturan share tiap backend berbeda dan dikunci unit test.
- Share untuk job lama dibuang lokal, bukan dikirim.
- Stop/switch harus punya snapshot dan pemulihan, bukan hanya `Conflicts=`.
- Verifikasi deploy memakai share pool-side, bukan counter lokal.
