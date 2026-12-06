# ops/fleet — deploy & monitoring fleet xcb CONN

Skrip untuk fleet miner (fl + ai-workers-1..4). Daftar host **tidak** disimpan
di repo (repo publik); simpan di `~/.config/xcb/fleet.hosts`.

## Setup

```bash
mkdir -p ~/.config/xcb
cp ops/fleet/hosts.conf.example ~/.config/xcb/fleet.hosts
$EDITOR ~/.config/xcb/fleet.hosts
```

Format: `nama=alamat`, dengan `local` untuk host tempat skrip dijalankan.
Unit systemd dan environment file contoh ada di
[`../systemd/`](../systemd/README.md). `deploy.sh` hanya mengganti binary +
library; unit `syscached` dikelola terpisah.

## Artefak build (glibc 2.35 / Ubuntu 22.04)

Worker memakai Ubuntu 22.04 (glibc 2.35), `fl` 24.04. Binary yang dibuild di
22.04 jalan di keduanya, jadi itu satu-satunya artefak deploy.

CI job `build-2204` membuild + upload artefak `xcb-2204` (`xcb`,
`libsyscache.so`, `VERSION`, `SHA256SUMS`) pada setiap push ke `main`.
`deploy.sh --from-ci` memverifikasi isi artefak dengan
`sha256sum -c SHA256SUMS` sebelum staging; artefak tanpa manifest (mis. hasil
build lokal) hanya dicatat dan tidak diverifikasi.

## Deploy

```bash
cd ops/fleet
./deploy.sh --from-ci --expect <commit>   # artefak CI run main terakhir
./deploy.sh --from ../../build            # artefak lokal
./deploy.sh --only fl --dry-run           # lihat rencana
```

Alur per host: stop → backup (`/root/sysd-rollback-<stamp>`) → install → cek
`ldd` + `--version` (sudo — binary 0750 root-only) → start → tunggu
`Dataset siap`. Kalau ada yang gagal, rollback otomatis dan deploy berhenti —
host lain tidak disentuh.

Host pertama adalah canary. Setelah canary OK, sisanya jalan berurutan.

## Switch XCB/RandomY ↔ BLOZ

`coin-switch.sh` mengubah konfigurasi `/etc/sysd/miner.env` pada binary yang sudah mendukung kedua backend; ini terpisah dari `deploy.sh`, yang mengubah binary/library. Switcher menghentikan `syscached` hanya pada host yang sedang dipindah, menyimpan snapshot config + state service di `/root/xcb-switch-<stamp>`, mengganti config secara atomik, lalu start dan menunggu login pool serta `Dataset siap`. Host lain tetap mining selama canary diuji—tidak perlu menghentikan seluruh fleet sekaligus.

Siapkan inventory privat, satu worker per baris dalam format `worker|ssh-destination[|via]`, berisi tepat 11 host yang dimaksud (10 fleet + `micro`). `via` diisi alias gateway untuk worker yang hanya bisa dijangkau dari gateway; skrip lalu memakai ssh bersarang (`ssh gateway "ssh worker ..."`) sehingga kunci gateway yang dipakai, bukan kunci mesin operator. Destination pada baris ber-`via` di-resolve **di gateway**, jadi isi alamat/IP worker, bukan alias lokal. Kosongkan `via` untuk host yang dapat dihubungi langsung. Jangan memasukkan `replicas` atau `blx2`.

```sh
sh ops/fleet/coin-switch.sh switch --algo bloz --pool eu.rplant.xyz:7170 \
  --wallet <WALLET_BLOZ> --hosts ~/.config/xcb/switch.hosts --canary fl --dry-run
sh ops/fleet/coin-switch.sh switch --algo bloz --pool eu.rplant.xyz:7170 \
  --wallet <WALLET_BLOZ> --hosts ~/.config/xcb/switch.hosts --canary fl
# Periksa pool BLOZ setelah share canary muncul; lanjutkan dengan mengetik CONTINUE.
sh ops/fleet/coin-switch.sh verify-bloz --wallet <WALLET_BLOZ> \
  --workers ~/.config/xcb/bloz-workers --max-age 1800 --sample-interval 60
sh ops/fleet/coin-switch.sh rollback --hosts ~/.config/xcb/switch.hosts --stamp <STAMP>
```

Ganti semua parameter wallet/pool dengan nilai yang telah dikonfirmasi; skrip tidak memakai nilai historis otomatis. Untuk RandomY, berikan pool XCB yang dipilih secara eksplisit. Switch melakukan preflight ke seluruh inventory sebelum perubahan, menguji canary dulu, meminta `CONTINUE`, lalu melanjutkan secara serial dan berhenti pada kegagalan pertama. Rollback memakai snapshot konfigurasi sendiri, bukan `deploy.sh --rollback`. Verifikator BLOZ mengambil dua sampel `walletEx` dan mensyaratkan `last_share` naik; counter `accepted`/`rejected` API bukan syarat tunggal kredit pool. Jalankan sebagai user SSH biasa, bukan `sudo sh`. Wallet di output selalu diringkas dan tidak pernah dicetak lengkap. Setiap host mengunci operasinya sendiri (`/root/xcb-switch.lock`), jadi dua switch tidak dapat berjalan bersamaan pada host yang sama.

Batasan: jalankan satu rollout pada satu waktu dari satu mesin operator; rollback memulihkan snapshot yang diminta, jadi pakai stamp dari switch terakhir; setiap destination di inventory harus menunjuk mesin yang berbeda (dua alias ke mesin yang sama tidak terdeteksi); alamat wallet tetap terlihat di argumen proses `ssh`/`awk` di host meskipun output skrip diringkas — alamat mining memang publik, tetapi jangan pakai skrip ini untuk secret.

## Rollback manual:

```bash
./deploy.sh --rollback              # backup terbaru di tiap host
./deploy.sh --rollback 20261105-112843
```

## Rilis tarball dan VPS baru

Tag `v*` memicu job `release`: artefak `xcb-2204` dikemas menjadi
`xcb-<tag>-linux-x86_64.tar.gz` (+ `.sha256`) berisi `xcb`,
`libsyscache.so`, `VERSION`, `SHA256SUMS`, `install.sh`,
`syscached.service`, dan `miner.env.example`.

```bash
git tag v1.0.0
git push origin v1.0.0
```

**Kontrak payload untuk `install.sh` jalur staged.** Menjalankan `install.sh`
langsung dari payload yang diekstrak (tanpa `--version`) kini **wajib** memuat
`apply.sh` — tool rollback/uninstall yang dipasang sebagai
`/usr/local/sbin/sysd-apply` (mati cepat bila lupa disalin). Packaging rilis
saat ini belum memuat `apply.sh` (perubahan CI yang di-parkir), jadi **alur
ekstrak-rilis belum didukung** sampai tag berikutnya ikut memuatnya. Untuk host
baru sekarang, pakai jalur staging dari source
(`docs/kb/runbooks/fresh-vps.md`) yang selalu memuat keenam file: `xcb`,
`libsyscache.so`, `VERSION`, `syscached.service`, `install.sh`, `apply.sh`.
Jalur `--version vX.Y.Z` (installer mengunduh sendiri) tetap jalan tanpa
`apply.sh` — tool rollback tidak dipasang dan log menyebutnya.

Di VPS baru (setelah rilis memuat `apply.sh`):

```bash
curl -fLO https://github.com/ylxai/xcb-v2/releases/download/vX.Y.Z/xcb-vX.Y.Z-linux-x86_64.tar.gz
curl -fLO https://github.com/ylxai/xcb-v2/releases/download/vX.Y.Z/xcb-vX.Y.Z-linux-x86_64.tar.gz.sha256
sha256sum -c xcb-vX.Y.Z-linux-x86_64.tar.gz.sha256
tar xzf xcb-vX.Y.Z-linux-x86_64.tar.gz
sudo ./install.sh --wallet <alamat> --worker <nama>
```

Rilis `v1.0.0` masih layout lama (`xcb` + `librandomx_v2.so` di
`/usr/local/bin`) dan ditolak gate konten installer — jangan dipakai untuk
host baru.

`install.sh` memasang binary sebagai `/usr/local/sbin/sysd` (0750 root:root,
tanpa wrapper, tanpa argv) dengan `libsyscache.so` (0640) di sampingnya,
menulis `/etc/sysd/miner.env` (0600; bila ada `/etc/xcb/miner.env` lama,
isinya dimigrasi dan baris spoof judulnya dibuang), menyiapkan hugepages,
memasang unit, memasang `sysd-proc-hidepid.service` + drop-in
`10-hidepid.conf`, lalu menjalankan `syscached`. `--dry-run` mencetak rencana
tanpa mengubah apa pun. Sebelum menimpa, `install.sh` membackup binary,
library, unit, dan config lama ke `/root/sysd-rollback-<stamp>` dan mencetak
perintah rollback satu baris.

`apply.sh` memasang unit + config + hidepid bersama binary + library sebagai
satu paket, dan `apply.sh rollback` (dipakai `deploy.sh --rollback`)
memulihkan semuanya sekaligus dari `/root/sysd-rollback-<stamp>` — tidak ada
lagi urutan "unit dulu, baru binary + library" yang harus diingat.

`install.sh` adalah installer penuh: ia memasang binary dan `libsyscache.so`
dari tarball (nama file binary di artefak tetap `xcb`; installer menamainya
`sysd`), jadi pakai tarball rilis yang cocok atau pasang unit secara manual.
Kalau `install.sh` sudah ada di host, `--version v1.0.0` (atau `latest`)
membuatnya mengunduh dan memverifikasi tarball rilis itu sendiri.

## Monitoring

```bash
./watch.sh --dry-run       # lihat hasil tanpa kirim alert
./watch.sh --test-alert    # uji channel alert
```

Cron tiap 5 menit:

```cron
*/5 * * * * $HOME/xcb-build/ops/fleet/watch.sh >> $HOME/xcb-watch.log 2>&1
```

Konfigurasi `~/.config/xcb/watch.env` (lihat `watch.env.example`):

```sh
ALERT_WEBHOOK="https://discord.com/api/webhooks/.../..."
# atau Telegram:
ALERT_TELEGRAM_TOKEN="123:abc"
ALERT_TELEGRAM_CHAT="123456789"
MIN_HR=400
MAX_REJECT_PCT=5
REJECT_MIN_DELTA=20
RECONNECT_LIMIT=3
```

Webhook menerima JSON `{"content": "...", "text": "..."}` — `content` untuk
Discord, `text` untuk Slack.

Yang dicek per host:

- service `syscached` harus `active`;
- ada log `HR` dalam 4 menit terakhir (mendeteksi miner hang);
- HR di bawah `MIN_HR`;
- reject rate di atas `MAX_REJECT_PCT`, dihitung dari **delta counter A/R
  sejak cek sebelumnya** (bukan total seumur proses), minimal
  `REJECT_MIN_DELTA` share dalam jendela;
- reconnect / login gagal lebih dari `RECONNECT_LIMIT` per 15 menit;
- `TLS verifikasi gagal` (langsung alert);
- fallback ke `regular pages` (hugepages tidak terpakai).

Alert di-cooldown 30 menit per host, dan mengirim pesan "pulih" saat host
kembali normal. Cooldown hanya maju bila pesan benar-benar terkirim;
pengiriman yang gagal dicoba lagi pada run berikutnya.

## Troubleshooting

- **`GLIBC_2.38 not found`** — artefak dibuild di 24.04. Pakai `--from-ci`
  (job `build-2204`) atau build di host 22.04.
- **`libsyscache.so: cannot open shared object file`** — library tidak ada
  di samping binary. `apply.sh` mengecek `ldd` dan otomatis rollback.
- **Deploy berhenti di canary** — cek output host tersebut; host lain belum
  disentuh. Perbaiki, lalu ulangi `--only <host>`.
