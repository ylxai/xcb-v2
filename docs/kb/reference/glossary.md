# Glosarium

> Status: current · Diperbarui: 2026-12-01

| Istilah | Arti di repo ini |
|---|---|
| **algo** | Backend PoW yang dipilih `-a`: `randomy`, `conn`, `bloz`, `zcd`, `zmr` |
| **backend** | Jalur kode yang menangani satu algo, termasuk pool/job/share-nya |
| **share** | Kandidat hash yang lolos target pool dan dikirim sebagai bukti kerja |
| **target** | Ambang numerik share; makin kecil makin sulit. Pool mengirim target, miner membandingkan digest |
| **diff** | Kesulitan relatif; untuk pool XMRig-style `2^64 / target` |
| **vardiff** | Pool menyesuaikan target per worker berdasarkan laju share |
| **stale share** | Share untuk job yang sudah digantikan pool; ditolak atau dibuang lokal |
| **job** | Unit kerja dari pool: blob/header, target, id, kadang seed |
| **template** | Job dari `getblocktemplate` untuk mode solo CONN |
| **seed / key epoch** | Benih dataset RandomX; berubah periodik dan memicu re-init engine |
| **dataset** | Memori besar hasil inisialisasi RandomX (264 MB RandomY, ~2 GiB RandomX V2) |
| **cache** | Memori inisialisasi lebih kecil untuk light mode (256 MB RandomY) |
| **light / full** | Mode memori: cache saja vs dataset penuh; full jauh lebih cepat |
| **hugepages** | Page 2 MB; RandomX jauh lebih cepat daripada page 4K |
| **page mode** | Pilihan engine antara hugepages dan 4K; bisa berubah per seed |
| **nonce** | Angka yang diubah saat hashing; offset dan rentangnya berbeda per backend |
| **nonce offset** | Awal rentang nonce agar beberapa host tidak tumpang tindih |
| **ETHPROXY** | Dialek stratum Ethereum (`eth_submitLogin`/`eth_getWork`/`eth_submitWork`) |
| **stratum** | Protokol pool berbasis JSON line |
| **XMRig dialect** | Dialek job/share yang dipakai pool BLOZ/ZCD/ZMR (`rx/blockzero`, `rx/2`, `rx/zecnero2`) |
| **commitment** | `blake2b-256(blob‖digest)`; nilai yang dibandingkan target pada ZCD dan ZMR |
| **salt Argon2** | String salt RandomX (`RandomX\x03` bawaan; `ZecneroRX\x01` untuk ZMR) — mengubah hash, hanya dipakai saat init cache |
| **RPATH `$ORIGIN`** | Biner mencari `libsyscache.so` di direktorinya sendiri |
| **hidepid** | Opsi mount `/proc` yang menyembunyikan proses user lain |
| **self-defense** | Build `ENABLE_SELF_DEFENSE=ON`: anti-debug, scrub env, redaksi wallet |
| **canary** | Host pertama yang menerima perubahan sebelum rollout |
| **rollout** | Penyebaran serial ke host sisanya |
| **snapshot / stamp** | Salinan config/state sebelum perubahan, disimpan per waktu |
| **profil A/B** | Instance `syscached@a` (XCB) dan `syscached@b` (BLOZ) |
| **gateway** | Host yang menjadi jalur SSH ke worker di belakangnya |
| **inventory** | Daftar host privat di `~/.config/xcb/` |
| **fleet** | Sepuluh host miner; `micro` dikelola terpisah |
