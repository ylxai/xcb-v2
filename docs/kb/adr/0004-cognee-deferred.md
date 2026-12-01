# ADR 0004 — Cognee ditunda

> Status: deferred · Tanggal: 2026-12-01

## Konteks

Cognee bisa menyimpan memori lintas sesi (ingest dokumen/kode, `remember`,
`recall`, MCP server). Untuk proyek ini manfaatnya adalah recall semantik
atas riwayat insiden dan keputusan. Biayanya: runtime Python 3.10–3.14,
service tambahan, model embedding/LLM, dan penyimpanan graph/vector.

Sumber daya operator dipakai untuk fleet mining; menambah service yang harus
dijaga belum sepadan sebelum isi kanoniknya stabil.

## Keputusan

Cognee **tidak** menjadi bagian dari stage 1. Pengetahuan lintas sesi
disimpan di `docs/kb/` dan memori Serena; artefak graph/index dibangun ulang
saat dibutuhkan.

## Konsekuensi

- Tidak ada recall semantik otomatis; agen mengandalkan indeks Markdown.
- Tidak ada service atau API key baru yang harus dikelola.
- Kalau kebutuhan recall muncul (mis. "cari insiden yang mirip"), evaluasi
  ulang dengan data nyata, bukan spekulasi.

## Kapan ditinjau ulang

- `docs/kb/` sudah stabil dan sering dipakai sebagai rujukan.
- Ada pertanyaan yang berulang dan tidak terjawab oleh grep/indeks Markdown.
- Operator siap menjalankan service tambahan.
