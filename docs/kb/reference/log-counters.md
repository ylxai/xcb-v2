# Counter log

> Status: current · Diperbarui: 2026-12-08 · Basis: PR #58 (`feat/android-ui`)

Angka di log adalah sinyal lokal. Kredit pool hanya bisa dibuktikan di sisi
pool. Jangan menyamakan keduanya.

## randomy (XCB)

Baris periodik (`src/Stats.cpp:167`):

```
HR <cur> (avg <avg>) | A <n> R <n> W <n> | diff <target> | <pool> | job <10 hex>
```

| Counter | Arti |
|---|---|
| `A` | share diterima pool (balasan submit sukses) |
| `R` | share ditolak pool (alasan dicetak) |
| `W` | share dibuang lokal: job sudah berganti, koneksi hilang, atau antrian submit penuh |
| `found` | total share ditemukan (muncul di tabel/ringkasan) |

Relasi normal: `found ≈ A + R + W`. Selisih kecil wajar karena submit async
masih di antrian saat baris dicetak.

**Caveat pool:** CatchThatRabbit menjawab `result:true` untuk submit apa pun.
Di pool itu `A` adalah ACK, bukan bukti share dikreditkan. Ledger pool adalah
satu-satunya bukti.

## conn (ConnectCoin)

| Counter | Arti |
|---|---|
| `A` | accepted |
| `R` | rejected pool |
| `S` | dropped lokal: share untuk job yang sudah diganti |
| `found` | `A + R + S` |

`S` dan satu `R` tunggal adalah dua sisi race yang sama. Lonjakan `S` berarti
job id berubah lebih cepat dari submit, bukan bukti miner rusak.

## bloz / zcd / zmr

Baris periodik backend (BLOZ, sejak PR #58):

```
HR <n> H/s | found <n> | OK <n> | ditolak <n>
```

| Counter | Arti |
|---|---|
| `found` | share ditemukan secara lokal |
| `OK` | share diterima pool |
| `ditolak` | share ditolak pool (sejak start) |

`found` bisa lebih besar dari `OK + ditolak` karena share untuk job yang
sudah berganti dibuang **sebelum** submit. Ringkasan akhir
(`hash … | found … | submit … | pool OK … ditolak …`) memakai counter yang
sama. ZCD dan ZMR masih memakai baris lama `HR <n> H/s | found <n>`; segmen
`OK`/`ditolak` periodik baru ada di BLOZ, tetapi ringkasan akhir ZMR juga
mencetak `pool OK … ditolak …`. Balasan `keepalived` berstatus `KEEPALIVED`
tidak dihitung accepted maupun rejected.

## Cara membaca hashrate

- `HR cur` adalah sampel jendela pendek; `avg` lebih stabil.
- Pool menghitung hashrate dari share dalam jendela waktu, jadi angkanya
  terkuantisasi oleh difficulty. Pada diff tinggi, satu share bisa bernilai
  ~1 kH/s atau lebih.
- Jangan membandingkan dua miner pada target/diff berbeda. Koneksi baru di
  rplant memakai target lebih keras selama ~20 menit; hashrate lokal terlihat
  sama, tetapi laju share lebih rendah.
- Penurunan ~20–30% setelah seed berubah biasanya page mode (4K vs
  hugepages), bukan hardware.

## Pola yang perlu dicurigai

| Pola | Arti |
|---|---|
| `found 0` >5 menit pada HR stabil | Bukan variasi normal; lihat [runbook](../runbooks/incident-found-zero.md) |
| `R` naik terus | Target/job/format share salah, atau pool menolak algo |
| `S`/`W` >10% | Job id tidak update atau link lambat |
| `A` naik tetapi pool diam | Pool ACK ≠ kredit; cek target dan ledger pool |
| `NRestarts` naik | Service crash/restart loop; baca journal sebelum restart manual |
