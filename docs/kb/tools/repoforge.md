# repoforge

> Status: opsional · Diperbarui: 2026-12-01

## Fungsi

Menganalisis repo sekali, lalu menghasilkan docs, skills untuk beberapa agent
tool, diagram, code graph, security scan, dan export konteks LLM. Analisis
struktural deterministik; prosa opsional lewat LLM.

## Instalasi

```bash
pip install repoforge-ai
# opsional, mempercepat scan
sudo apt install ripgrep
```

## Perintah

```bash
repoforge docs   -w . --lang English     # docs (butuh LLM API key)
repoforge skills -w . --targets all      # SKILL.md/AGENT.md per tool
repoforge export -w . -o context.md      # satu file konteks (tanpa API key)
repoforge scan   -w .                    # security scan deterministik
repoforge score  -w .                    # skor SKILL.md
```

Konfigurasi `repoforge.yaml` di root sudah di-track. Output ditulis ke
`docs/generated/` dan tidak di-commit.

## Batasan penting untuk repo ini

- Graph extractor (`graph --v2`, blast radius) hanya mendukung Python,
  TypeScript, JavaScript, Go, Java, dan Rust. **C++ tidak didukung.** Jangan
  memakai blast radius repoforge untuk `src/`.
- `analyze` dan `slice` juga regex untuk bahasa di atas, bukan C++.
- `scan` dan `export` bersifat language-agnostic dan tetap berguna.
- Docs yang dihasilkan berbahasa Inggris dan tidak di-review; jangan
  menggantikan `docs/kb/`.

## Kapan dipakai

- Membuat draft docs atau skills untuk tool lain.
- Export konteks sekali jalan (alternatif repomix).
- Scan rahasia/pola berbahaya pada output yang dihasilkan.
