# ADR 0001 — Markdown + Git sebagai sumber kebenaran

> Status: accepted · Tanggal: 2026-12-01

## Konteks

Pengetahuan proyek tersebar di `README.md`, `ops/*/README.md`,
`docs/HANDOFF.md`, `docs/FLEET-TOPOLOGY.md`, `docs/review/`, dan riwayat PR.
Beberapa dokumen sudah basi (HANDOFF masih 2026-11-06, FLEET-TOPOLOGY masih
6 worker). Agen dan manusia menghabiskan waktu yang sama untuk memilah mana
yang masih berlaku.

Enam sumber dipertimbangkan: Understand-Anything, repoforge, repomix,
Markdown + Git, Serena + clangd, dan Cognee. Masing-masing menyelesaikan
masalah berbeda: graph, generator docs, snapshot konteks, navigasi simbol,
dan memori.

## Keputusan

Dokumen kanonik disimpan sebagai Markdown di `docs/kb/`, di-track git, dan
di-review lewat PR yang sama dengan perubahan kode. Tool lain menghasilkan
artefak turunan, bukan sumber kebenaran.

## Konsekuensi

- Review dokumen memakai alur PR yang sudah ada; tidak ada tool baru yang
  harus dipercaya.
- Dokumen bisa basi kalau PR tidak memperbaruinya. Mitigasi: setiap dokumen
  punya baris `Status`/`Diperbarui`, dan PR template meminta cek KB.
- Agen membaca `docs/kb/README.md` sebagai indeks, lalu dokumen spesifik.
- Graph dan index bisa hilang tanpa kehilangan pengetahuan; semuanya bisa
  dibangun ulang dari repo.

## Alternatif

- **Wiki eksternal**: keluar dari review PR dan mudah menyimpang dari kode.
- **Hanya generated docs**: cepat, tetapi tidak menyimpan keputusan, alasan,
  dan runbook yang butuh penulisan manusia.
- **Cognee lebih dulu**: menambah service dan ketergantungan sebelum isi
  kanoniknya ada.
