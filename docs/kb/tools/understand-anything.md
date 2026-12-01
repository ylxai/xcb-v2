# Understand-Anything

> Status: opsional · Diperbarui: 2026-12-01

## Fungsi

Plugin Claude Code yang membangun graph pengetahuan interaktif: file, fungsi,
class, dependensi, guided tour, dan diff impact. Output disimpan di
`.ua/knowledge-graph.json` (atau `.understand-anything/` kalau sudah ada).

## Instalasi (Claude Code)

```text
/plugin marketplace add Egonex-AI/Understand-Anything
/plugin install understand-anything
/understand
```

Run pertama menganalisis seluruh repo dan memakai token dalam jumlah besar;
run berikutnya inkremental. Gunakan `--language` untuk bahasa output.

## Dukungan C++

Parser C++ ada di repo sumber:

- `packages/core/src/languages/configs/cpp.ts`
- `plugins/extractors/cpp-extractor.ts`
- `skills/understand/languages/cpp.md`

Jadi graph bisa mencakup `src/` dan `ops/`, bukan hanya bahasa yang umum.

## Kapan dipakai

- Onboarding ke area yang belum dikenal.
- Melihat blast radius sebelum refactor besar.
- Menghasilkan guided tour arsitektur untuk manusia.

Bukan pengganti Serena: graph menjawab "bagaimana bagian ini terhubung",
Serena menjawab "di mana simbol ini didefinisikan dan siapa yang memakainya".

## Batasan

- Plugin ini berformat Claude Code. CodeBuddy belum tentu memuatnya; jangan
  jadikan langkah wajib di alur kerja repo.
- Analisis memakai LLM; hasil bisa salah dan tidak di-review.
- Graph tidak di-commit. Setiap clone harus membangunnya ulang.
- Jangan mengirim graph atau output analisis ke layanan lain tanpa memeriksa
  isinya.
