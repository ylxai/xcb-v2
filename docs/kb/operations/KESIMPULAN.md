# KESIMPULAN — Checklist Review Final (pra-merge)

> Status: current · Diperbarui: 2026-12-06 · Basis: `main` `f1c5f3f`

Checklist yang dipakai sebelum menyatakan sebuah PR siap merge dan sebelum
mengeksekusi instruksi merge. Diringkas dari praktik PR #47–#54.

## 1. CI hijau di head yang AKAN di-merge

- [ ] `gh pr checks <N>` — semua pass, **termasuk** `Build + selftest (Alpine/musl)`
      (gate portabilitas yang tidak dicakup build glibc di `fl`) dan `ShellCheck`
      (melint semua `*.sh` ter-track di severity `style`, **kecuali** `.specify/*`
      yang sengaja dikecualikan CI sebagai vendor — jangan anggap file itu
      sudah terlint).
- [ ] Run yang diukur adalah run milik **head final** — push fix menggantikan run
      head lama; run hijau di head sebelumnya tidak mencakup commit fix.
- [ ] `gh pr view --json mergeStateStatus` = `CLEAN`. `DIRTY` = **konflik merge
      dengan base** (merge commit tidak bisa dibuat) — efek sampingnya run PR
      tidak pernah dimulai, jadi selesaikan konfliknya; jangan menunggu CI.
- [ ] `X` pada run lama **biasanya** dibatalkan `concurrency` (superseded) —
      konfirmasi lewat `gh run view` (anotasi "Canceling since a higher
      priority…") sebelum menyebutnya cancel; `X` pada run terbaru = kegagalan
      nyata.
- [ ] Job 22.04 merah: baca log dulu — apt 404 / connection timeout = masalah
      mirror/egress runner GitHub, bukan kode. Job musl merah = temuan
      portabilitas nyata.

## 2. Sweep SEMUA bot — bukan hanya check row

- [ ] Inline: `gh api --paginate repos/<owner>/<repo>/pulls/<N>/comments` —
      identifikasi head asal dengan `original_commit_id` (`commit_id` selalu =
      head saat ini dan menyesatkan). Tanpa `--paginate`, hanya 30 komentar
      pertama yang terbaca — temuan bisa lolos dari sweep.
- [ ] GraphQL `reviewThreads` — hitung thread **per bot**; `isResolved=false`
      bukan berarti temuan terbuka (Codex/Replicas tidak resolve thread);
      `isOutdated=true` hanya berarti **baris yang dikomentari berubah** —
      bukan bukti cacatnya diperbaiki. Tetap cocokkan kode saat ini dengan
      temuan aslinya sebelum melabeli **fixed**.
- [ ] **Codex**: verdict ada di state JSON `codex-review-state:v1` di komentar
      ringkasan (`commit_sha`, `has_any_findings`) + tabel ringkasan — bukan di
      endpoint `reviews`. `status: failed` / usage-limit = bukan temuan.
- [ ] **Sourcery**: temuan di **inline**, bukan di Reviewer's Guide; `skipping` =
      budget mingguan habis (bukan pass); `✅ Addressed in <sha>` berarti sudah
      ditangani.
- [ ] **Replicas**: verdict di komentar "Review update — <sha>" + inline.
      Aktivitas repo-wide terakhir = pass sebelumnya → bot macet, laporkan
      "no verdict" (jangan menunggu tanpa batas).
- [ ] **Qoder**: merah "github actions only available to Pro" = plan akun, bukan
      temuan. **Gitar**: free plan = notice upgrade saja.

## 3. Waktu sweep

- [ ] Sweep dilakukan **setelah review check selesai** (termasuk `Sourcery
      review`), bukan saat build check baru hijau — temuan inline mendarat
      belakangan. Sweep kosong di awal bukan bukti bersih.
- [ ] Head fix dianggap **belum direview** sampai bot benar-benar meninjaunya —
      sweep ulang setelah setiap push.

## 4. Kalau tidak ada bot review (atau verdict belum ada)

- [ ] Review manual dengan `ocr` delegate mode:
      `ocr delegate preview --from main --to "<branch>"` (scope file, mode, +/−)
      dan `ocr delegate rule <files>` (rules ter-resolve), lalu review
      dikerjakan sendiri — laporkan temuan dengan file:line, severity,
      evidence, fix. **Kutip** substitusi nama branch/path di semua perintah —
      nama dari PR bisa memuat sintaks shell.
- [ ] Backend OCR tidak tersedia = **bukan pass**; laporkan apa adanya.

## 5. Triage setiap temuan

- [ ] Labeli tiap thread: **fixed** (sebut commit) / **not-applicable** (sebut
      alasannya) / **disengaja** (dokumentasikan trade-off-nya).
- [ ] Rekonsiliasi jumlah thread per bot dengan yang dilaporkan; jangan klaim
      "tidak ada issue" sebelum semua thread terhitung.
- [ ] Temuan nyata diperbaiki **di PR yang sama** — jangan ditunda ke PR lanjutan.
- [ ] Disposisi seluruh thread dipost sebagai satu komentar PR.

## 6. Verifikasi fix

- [ ] Build/test/lint **hanya di `fl` via ssh** — laporkan boundary-nya
      (`ssh <host> '…'`); `sh -n`, `shellcheck -S style`, dan smoke test termasuk
      "testing". Jangan di lokal.
- [ ] `shellcheck -S style` di `fl` sebelum push perubahan shell apa pun.

## 7. Merge (hanya atas instruksi eksplisit)

- [ ] Merge dijalankan untuk head final; kalau instruksi bersyarat "setelah CI
      hijau", syarat itu berlaku untuk head yang di-merge.
- [ ] **Pin merge ke SHA yang sudah disweep**: saat mengeksekusi instruksi,
      cek `headRefOid` masih = head yang di-sweep — push baru di antara sweep
      dan merge membuat head tak-terreview ikut ter-merge.
- [ ] Setelah merge: CI post-merge di `main` hijau → sinkronkan `main`
      (`git fetch origin main:main`; kalau `main` sedang ter-checkout di
      worktree mana pun, fetch itu ditolak — pakai `git fetch origin` lalu
      `git update-ref refs/heads/main origin/main`) → hapus worktree
      (`--force` bila ada submodule) → hapus branch lokal +
      `git push origin --delete <branch>`.

## Riwayat penerapan

- **PR #54** (installer hardening, 2026-12-06) — penerapan pertama, 5 head
  review (`7579d7b` → `497c9f1`): 30 temuan ditutup — 7 Codex (termasuk 1 P1),
  21 Sourcery (termasuk 3 High), 2 review manual `ocr`. Codex verdict bersih
  (`has_any_findings: false`) di head final; disposisi seluruh thread dipost
  sebagai komentar PR.
- **PR #55** (dokumen checklist ini, 2026-12-06) — checklist-nya sendiri
  direview bot: 11 thread (3 Codex P2 + 8 Sourcery) → 8 perbaikan presisi
  (art `DIRTY`, `isOutdated` ≠ fixed, `--paginate`, kutip nama branch, pin SHA
  saat merge, pengecualian `.specify/*`, fetch saat `main` ter-checkout,
  `X` ≠ selalu cancelled).