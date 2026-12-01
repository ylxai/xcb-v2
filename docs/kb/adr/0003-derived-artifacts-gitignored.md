# ADR 0003 — Artefak turunan tidak di-commit

> Status: accepted · Tanggal: 2026-12-01

## Konteks

Stack knowledge base menghasilkan file besar dan berubah setiap run:

- `repomix-output.xml` (snapshot seluruh repo),
- `.ua/knowledge-graph.json` (graph Understand-Anything),
- `.kb/` (index/snapshot lokal),
- `.serena/cache/` (index simbol clangd),
- `docs/generated/` (output repoforge).

Menyimpannya di git membuat diff berisik, konflik merge, dan repo membengkak.
File itu juga tidak bisa direview dengan baik.

## Keputusan

Hanya **konfigurasi** dan **dokumen kanonik** yang di-track:

- di-track: `docs/kb/**`, `repomix.config.json`, `.serena/project.yml`,
  `repoforge.yaml`;
- di-ignore: `.kb/`, `.ua/`, `.serena/cache/`, `repomix-output.*`,
  `docs/generated/`.

## Konsekuensi

- Setiap clone membangun artefaknya sendiri; tidak ada graph yang "hilang"
  karena tidak di-commit.
- PR hanya berisi perubahan yang bisa dibaca manusia.
- Tool yang butuh graph harus dijalankan ulang setelah checkout; dokumentasikan
  perintahnya di `docs/kb/tools/`.
- Kalau suatu saat graph perlu dibagikan, hasilnya diunggah sebagai artefak
  CI, bukan di-commit.

## Alternatif

- **Commit graph**: review tidak mungkin, konflik biner, dan cepat basi.
- **Git LFS**: menambah ketergantungan dan tetap tidak menyelesaikan konflik
  logis.
