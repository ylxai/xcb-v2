# Cognee (ditunda)

> Status: deferred · Diperbarui: 2026-12-01

Cognee adalah lapisan memori/pengetahuan: ingest dokumen atau kode, lalu
`remember`/`recall` dengan pencarian semantik. Bisa berjalan tanpa API key
memakai model lokal (GLiNER + embedding), dan menyediakan MCP server.

## Kenapa belum dipakai

- Butuh runtime Python 3.10–3.14 dan service tambahan yang harus dijaga.
- Manfaatnya baru terasa setelah isi kanonik (`docs/kb/`) stabil.
- Operator memilih menunda; lihat [ADR 0004](../adr/0004-cognee-deferred.md).

## Kalau nanti diaktifkan

Garis besar yang sudah diverifikasi saat riset:

```bash
uv pip install "cognee[gliner]"
# atau dengan UI/MCP sesuai dokumentasi Cognee
```

- Jalan tanpa LLM key untuk ingest/recall dasar.
- MCP server tersedia untuk client yang mendukung.
- Data graph/vector harus disimpan di luar repo (gitignored).

## Aturan

- Jangan menambahkan dependensi ini ke CI atau build miner.
- Jangan menyimpan wallet/host di memori Cognee.
- Tinjau ulang hanya kalau ada kebutuhan recall yang tidak terjawab indeks
  Markdown.
