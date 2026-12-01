# Serena + clangd

> Status: current · Diperbarui: 2026-12-01

## Fungsi

MCP server yang memberi agen navigasi simbol lewat LSP: definisi, referensi,
diagnostik, dan edit berbasis simbol. Untuk repo C++ ini, Serena memakai
clangd.

## Instalasi

```bash
uv tool install -p 3.13 serena-agent
serena --help
```

clangd diunduh dan dikelola Serena; tidak perlu memasang clangd manual.

## Prasyarat: `compile_commands.json`

clangd butuh database kompilasi untuk menemukan `-std=c++17`, `-I src`, dan
header submodule. `CMakeLists.txt` repo ini **tidak** mengekspor database
secara default, jadi hasilkan di `fl` (bukan mesin operator):

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
ln -sf build/compile_commands.json compile_commands.json
```

`compile_commands.json` sudah di-ignore git. Serena menyalin dan mengubah path
relatif menjadi absolut di `.serena/compile_commands.json`.

Kalau database tidak ada, Serena tetap jalan tetapi referensi lintas file
tidak lengkap — gejala yang mudah salah dibaca sebagai "kode tidak ada".

## Konfigurasi repo

`.serena/project.yml` di-track:

```yaml
project_name: "xcb-v2"
language_servers:
  - cpp
encoding: "utf-8"
ignore_all_files_in_gitignore: true
ls_specific_settings:
  cpp:
    compile_commands_dir: .serena
ignored_paths:
  - "external/**"
  - "labs/**"
  - "build/**"
  - "build-*/**"
  - ".kb/**"
  - ".ua/**"
  - "docs/generated/**"
  - "repomix-output.*"
read_only: false
```

`external/` diabaikan untuk tool, bukan untuk clangd: header tetap ditemukan
lewat `-I` di database.

## Menjalankan

```bash
serena start-mcp-server --project /path/to/xcb-v2
```

Atau daftarkan sebagai MCP server di client (scope user):

```json
{
  "mcpServers": {
    "serena": {
      "command": "serena",
      "args": ["start-mcp-server", "--project", "/path/to/xcb-v2"]
    }
  }
}
```

## Batasan

- File yang dibuat **setelah** server start tidak otomatis terindeks. Buka
  file itu lewat pencarian simbol, atau restart server.
- clangd butuh database yang valid; setelah menambah file sumber baru,
  regenerate `compile_commands.json`.
- `cpp_ccls` adalah alternatif kalau clangd bermasalah; ccls tidak butuh
  transformasi path.
- Index disimpan di `.serena/cache/` dan tidak di-commit.
