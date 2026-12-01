# Tool stack knowledge base

> Status: current · Diperbarui: 2026-12-01

Empat tool menghasilkan artefak turunan dari repo; satu tool (Cognee) ditunda.
Dokumen kanonik tetap `docs/kb/` ([ADR 0001](../adr/0001-markdown-git-canonical.md)).
Semua output tool di-ignore git ([ADR 0003](../adr/0003-derived-artifacts-gitignored.md)).

| Tool | Pertanyaan yang dijawab | Output | Butuh |
|---|---|---|---|
| [repomix](repomix.md) | "Berapa isi repo ini untuk konteks LLM?" | `repomix-output.xml` | Node/npx |
| [Serena](serena.md) | "Di mana simbol ini didefinisikan/dipakai?" | index LSP di `.serena/` | uv + `compile_commands.json` |
| [Understand-Anything](understand-anything.md) | "Bagaimana bagian-bagian repo terhubung?" | `.ua/knowledge-graph.json` | plugin Claude Code |
| [repoforge](repoforge.md) | "Buat docs/skills/export dari repo" | `docs/generated/` | Python 3.10+ |
| [Cognee](cognee.md) | "Ingat lintas sesi secara semantik" | graph/vector DB | ditunda |

## Urutan pakai yang disarankan

1. **Sebelum mengubah kode**: Serena untuk definisi/referensi.
2. **Saat butuh konteks luas**: repomix dengan `--compress`, bukan menyalin
   seluruh repo ke chat.
3. **Saat onboarding/arsitektur**: Understand-Anything (opsional).
4. **Saat butuh docs/skills generik**: repoforge, lalu pindahkan bagian yang
   relevan ke `docs/kb/` secara manual.

## Aturan

- Jangan commit output tool. Kalau perlu dibagikan, unggah sebagai artefak.
- Jangan jadikan docs generated sebagai sumber kebenaran; ia bisa salah dan
  tidak di-review.
- Secretlint/repomix bukan jaminan: tetap periksa output sebelum dikirim ke
  layanan eksternal.
- Tool client-level (MCP server, plugin) dipasang di scope user, bukan di repo.
