## Ringkasan

<!-- Apa yang berubah dan kenapa. Satu paragraf cukup. -->

## Jenis perubahan

- [ ] Fitur baru
- [ ] Perbaikan bug
- [ ] Operasi / deployment
- [ ] Dokumentasi
- [ ] Refactor / housekeeping

## Dokumentasi

- [ ] Perubahan perilaku sudah memperbarui `docs/kb/` (arsitektur, operasi,
      runbook, atau ADR terkait).
- [ ] Tidak ada wallet, alamat host, atau isi `~/.config/xcb/` di diff.

## Verifikasi

<!-- Tempel perintah dan hasil singkat, bukan sekadar "sudah dites". -->

```bash
./build.sh
./build/xcb --selftest
(cd build && ctest --output-on-failure)
git ls-files -z '*.sh' | xargs -0 -r shellcheck -S style
```

## Risiko & rollback

<!-- Apa yang bisa rusak, dan bagaimana mengembalikannya. -->
