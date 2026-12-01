# repomix

> Status: current · Diperbarui: 2026-12-01

## Fungsi

Mengemas repo menjadi satu file yang ramah LLM (XML/Markdown/plain). Menghormati
`.gitignore`, `.ignore`, dan `.repomixignore`; menjalankan Secretlint untuk
menandai file yang mengandung pola kredensial; bisa mengompres dengan
Tree-sitter.

## Instalasi

```bash
npx repomix@latest          # sekali pakai
npm install -g repomix      # atau global
```

## Konfigurasi repo

`repomix.config.json` di root sudah di-track. Isinya:

- output `repomix-output.xml`, style XML, tanpa kompres default;
- `useGitignore: true` + `useDefaultPatterns: true`;
- ignore tambahan: `external/`, `labs/`, `docs/screenshots/`, artefak KB;
- `pool.cfg` di-ignore eksplisit: file itu di-track dengan wallet kosong,
  tetapi salinan lokal bisa berisi wallet asli dan `.gitignore` tidak
  menutupnya;
- `security.enableSecurityCheck: true`;
- `tokenCount.encoding: o200k_base`.

## Perintah

```bash
npx repomix                                   # seluruh repo
npx repomix --compress                        # ringkas signature (Tree-sitter)
npx repomix --include "src/**,ops/**"         # batasi cakupan
npx repomix --ignore "external/**,labs/**"    # exclude
npx repomix --style markdown                  # output markdown
npx repomix --split-output 1mb                # pecah file besar
npx repomix --remote <url-repo>               # repo publik tanpa clone
npx repomix --mcp                             # jalankan sebagai MCP server
```

Contoh MCP server di config client (scope user, bukan repo):

```json
{
  "mcpServers": {
    "repomix": {
      "command": "npx",
      "args": ["-y", "repomix", "--mcp"]
    }
  }
}
```

## Kapan dipakai

- Konteks luas untuk refactor atau review area yang belum dikenal.
- Membandingkan isi dua branch tanpa checkout.
- Memberi agen satu file yang bisa di-grep, bukan ratusan file.

## Batasan

- Output bisa sangat besar; pakai `--compress`, `--include`, atau
  `--split-output`.
- Secretlint hanya menandai pola yang dikenal; wallet dan host bisa lolos.
  Jangan mengirim output ke layanan pihak ketiga tanpa memeriksa.
- `.gitignore` yang terlalu agresif bisa menyembunyikan file yang justru
  dibutuhkan; cek `repomix --verbose` kalau ragu.
- File output tidak di-track; jangan commit `repomix-output.*`.
