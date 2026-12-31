# ADR 0002 — Satu biner, empat backend

> Status: accepted · Tanggal: 2026-11-22 · Dikonfirmasi: 2026-12-01
>
> Catatan 2026-12-31: backend kelima `zmr` (Zecnero) menyusul dengan pola yang
> sama (`src/zmr/ZmrRun.cpp`, `-a zmr`); keputusan "satu biner" tidak berubah.

## Konteks

Backend BLOZ dan ZCD awalnya berupa target terpisah (`bloz-miner`,
`zcd-miner`) dengan `main()` dan parser argv sendiri. Setiap backend baru
menggandakan parsing config, penanganan sinyal, statistik, dan packaging
artefak. Fleet juga harus memilih binary mana yang dipasang per host.

## Keputusan

Semua backend masuk ke satu executable `xcb`. Backend dipilih saat runtime
dengan `-a/--algo`: `randomy` (default), `conn`, `bloz`, `zcd`. Entry point
backend ada di `src/*/…Run.cpp`; `main.cpp` hanya melakukan dispatch.

Algo yang tidak dikenal **gagal keras** (exit non-zero), bukan fallback ke
backend lain. Salah backend berarti semua share ditolak, jadi kegagalan diam
lebih mahal daripada exit.

## Konsekuensi

- Satu artefak CI (`xcb-2204` / `xcb-2204-sd`) melayani keempat coin.
- Ukuran biner bertambah ~190 KB; tidak ada library tambahan karena
  CONN/BLOZ/ZCD memakai `randomx_v2` yang sama.
- Backend tetap terisolasi: pool client dan parser JSON tidak dibagi, jadi
  bug di satu backend tidak menjalar ke backend lain.
- `--version` dan `--help` harus menyebut keempat backend; CI memeriksa ini.
- Host hanya menjalankan satu proses, jadi hanya satu backend aktif pada satu
  waktu.

## Alternatif

- **Binary per coin**: packaging dan deploy lebih rumit, config parsing
  terduplikasi, dan risiko salah binary di host.
- **Plugin/dynamic library**: menambah beban ABI dan deployment tanpa manfaat
  untuk empat backend yang kecil.
