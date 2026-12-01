# Memory agen

> Status: current · Diperbarui: 2026-12-01

Memori proyek disimpan **di luar Git** dan ditautkan ke repo sebagai
`.agents/memory` — symlink yang di-ignore `.gitignore`. Isinya keputusan, fakta
host, dan preferensi operator dari sesi-sesi sebelumnya: hal-hal yang tidak
tercatat di repo dan tidak bisa disimpulkan dari kode.

## Cara pakai

1. Baca `.agents/memory/MEMORY.md` lebih dulu. Itu indeks, satu baris per topik.
2. Buka file topik yang relevan sebelum menebak konfigurasi produksi atau
   mengulang pekerjaan yang sudah diputuskan.
3. Kalau symlink tidak ada (clone baru), tanyakan lokasi memori ke operator.
   Jangan menebak path.

## Aturan

- **Jangan pernah commit isi `.agents/memory`.** Folder itu memuat alamat wallet
  dan detail host. Stage path eksplisit; jangan `git add -A`.
- Fakta yang boleh publik dan tahan lama masuk `docs/kb/`, diperbarui di PR yang
  sama dengan perubahan perilakunya.
- Memori bisa basi. Kalau isinya bertentangan dengan kode atau host saat ini,
  percayai yang terlihat, lalu perbarui memori.
