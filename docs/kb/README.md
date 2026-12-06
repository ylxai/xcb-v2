# XCB Knowledge Base

> Status: current · Diperbarui: 2026-12-06 · Basis: `main` `15d6152`

Knowledge base kanonik `xcb-v2`. Isinya arsitektur, operasi fleet, runbook,
keputusan desain, dan istilah yang dipakai repo ini. Semua dokumen di
`docs/kb/` **di-track git** dan di-review lewat PR yang sama dengan perubahan
kodenya.

## Kenapa ada

Repo ini sudah punya `README.md` untuk pengguna, `ops/*/README.md` untuk
operator host, dan `docs/review/` untuk audit. Ketiganya tumbuh sendiri-sendiri
dan sempat basi. `docs/kb/` adalah satu tempat yang:

- menjawab pertanyaan lintas area (kode + operasi + sejarah),
- memberi agen titik masuk yang stabil sebelum membaca kode,
- menyimpan keputusan (ADR) dan runbook yang tidak muat di README.

## Peta dokumen

| Dokumen | Isi |
|---|---|
| [architecture/overview.md](architecture/overview.md) | Satu biner empat backend, peta modul, batas komponen |
| [architecture/backends.md](architecture/backends.md) | Protokol, bentuk job, aturan share per algo |
| [architecture/runtime.md](architecture/runtime.md) | Thread, job, submitter, statistik, page mode |
| [operations/fleet.md](operations/fleet.md) | Inventory, deploy, coin switch, monitoring, verifikasi pool |
| [operations/agent-memory.md](operations/agent-memory.md) | Di mana memori agen disimpan dan aturan memakainya |
| [operations/host-layout.md](operations/host-layout.md) | Path terpasang, unit systemd, hidepid, hugepages, backup |
| [operations/troubleshooting.md](operations/troubleshooting.md) | Gejala → penyebab → cara cek |
| [operations/audit-remediation-plan.md](operations/audit-remediation-plan.md) | Plan remediasi audit 2026-12-03 (T1–T13) |
| [operations/KESIMPULAN.md](operations/KESIMPULAN.md) | Checklist review final (pra-merge) tiap PR |
| [runbooks/deploy.md](runbooks/deploy.md) | Deploy biner ke fleet |
| [runbooks/fresh-vps.md](runbooks/fresh-vps.md) | VPS baru: `bootstrap.sh` satu perintah, atau manual clone → build → staging → `install.sh` → verifikasi |
| [runbooks/coin-switch.md](runbooks/coin-switch.md) | Pindah XCB ↔ BLOZ |
| [runbooks/rollback.md](runbooks/rollback.md) | Rollback biner dan config |
| [runbooks/incident-found-zero.md](runbooks/incident-found-zero.md) | Miner jalan tapi 0 share |
| [adr/](adr/) | Keputusan yang mengikat |
| [reference/config.md](reference/config.md) | Precedence, env, `pool.cfg` |
| [reference/log-counters.md](reference/log-counters.md) | Arti A/R/W/S/found per backend |
| [reference/glossary.md](reference/glossary.md) | Istilah |
| [reference/audit-history.md](reference/audit-history.md) | Jejak audit dan remediasi |
| [tools/](tools/README.md) | Stack knowledge base (repomix, Serena, UA, repoforge) |
| [templates/](templates/) | Template runbook, ADR, insiden |

## Cara pakai untuk agen

Urutan yang disarankan sebelum mengubah kode:

0. Baca `.agents/memory/MEMORY.md` kalau ada — keputusan dan fakta host dari
   sesi sebelumnya ([operations/agent-memory.md](operations/agent-memory.md)).
1. Baca [architecture/overview.md](architecture/overview.md) untuk peta modul.
2. Baca [architecture/backends.md](architecture/backends.md) kalau menyentuh
   protokol, job, atau aturan share.
3. Kalau menyentuh operasi, baca [operations/host-layout.md](operations/host-layout.md)
   dan runbook terkait.
4. Cari simbol dengan clangd (`compile_flags.txt` sudah ada di root) sebelum
   grep manual.
5. Perbarui dokumen ini kalau perilaku berubah.

Aturan singkat:

- Jangan tulis wallet, alamat host, atau isi `~/.config/xcb/` ke repo.
- Jangan jadikan dokumen ini salinan README; tautkan, bukan ulangi.
- Setiap klaim operasional harus menunjuk skrip/kode yang bisa dicek.

## Lapisan stack

| # | Lapisan | Status | Artefak | Di-track? |
|---|---|---|---|---|
| 1 | Markdown + Git (dokumen ini) | aktif | `docs/kb/` | ya |
| 2 | Snapshot konteks (repomix) | aktif | `repomix-output.*`, `.kb/` | tidak |
| 3 | Navigasi simbol (Serena + clangd) | aktif | `.serena/` | config saja |
| 4 | Graph pengetahuan (Understand-Anything) | opsional | `.ua/knowledge-graph.json` | tidak |
| 5 | Generator docs/skills (repoforge) | opsional | `docs/generated/` | tidak |
| 6 | Memori lintas sesi (Cognee) | ditunda | — | tidak |

Alasan pemilihan lapisan ada di [ADR 0001](adr/0001-markdown-git-canonical.md)
dan [ADR 0003](adr/0003-derived-artifacts-gitignored.md). Status Cognee:
[ADR 0004](adr/0004-cognee-deferred.md).

## Konvensi

- Bahasa prosa: Indonesia; identifier, path, perintah, dan nama env tetap
  bahasa aslinya.
- Setiap dokumen dimulai dengan baris `> Status: ... · Diperbarui: ...`.
- `current` = cocok dengan `main`; `draft` = belum diverifikasi; `deprecated`
  = dipertahankan untuk sejarah, jangan diikuti.
- Tanggal memakai UTC dan format `YYYY-MM-DD`.
