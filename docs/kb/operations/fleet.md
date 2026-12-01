# Operasi fleet

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `00ae3f0`

## Topologi

Sepuluh host miner, dua di antaranya merangkap gateway:

| Gateway | Worker di belakangnya | Peran tambahan |
|---|---|---|
| `fl` | `ai-workers-1..4` | build/test host, deploy canary |
| `security-learning` | `agents-1..4` | gateway subtree agents |

`micro` adalah host kesebelas yang dikelola untuk mining, di luar dua subtree
itu. `replicas` dan `blx2` bukan bagian dari inventory fleet; jangan
memasukkannya ke operasi massal.

Alamat host, wallet, dan daftar inventory **tidak disimpan di repo**. Semua
berada di `~/.config/xcb/` (0600) dan di-ignore git:

| File | Dipakai oleh | Format |
|---|---|---|
| `fleet.hosts` | `deploy.sh`, `watch.sh` | `nama=alamat`, `local` untuk host skrip |
| `switch.hosts` | `coin-switch.sh` | `worker\|ssh-destination[\|via]` |
| `bloz-workers` | `coin-switch.sh verify-bloz` | satu nama worker per baris |

`via` diisi alias gateway untuk worker yang hanya bisa dijangkau dari
gateway; skrip memakai ssh bersarang sehingga kunci gateway yang dipakai.
Destination pada baris ber-`via` di-resolve **di gateway**, jadi isi alamat
atau IP, bukan alias lokal.

## Tool operasi

| Tool | Fungsi | Mengubah |
|---|---|---|
| `ops/fleet/install.sh` | Pasang miner di satu VPS baru dari tarball rilis | binary, env, unit, sysctl, hidepid |
| `ops/fleet/deploy.sh` | Deploy binary + library ke banyak host | binary, library, unit, config migrasi |
| `ops/fleet/coin-switch.sh` | Pindah XCB ↔ BLOZ tanpa mengganti binary | `/etc/sysd/miner.env` |
| `ops/fleet/watch.sh` | Cek kesehatan, kirim alert | tidak ada (read-only) |
| `ops/fleet/pool-workers.sh` | Status worker XCB di pool CatchThatRabbit | tidak ada |
| `ops/systemd/sysd-profile.sh` | Pilih profil `syscached@a/b` di satu host | enablement + unit |

`deploy.sh` dan `coin-switch.sh` adalah dua jalur berbeda: deploy mengganti
**biner**, switch mengganti **config**. Jangan mencampurnya dalam satu
langkah.

## Deploy biner

```bash
cd ops/fleet
./deploy.sh --from-ci --expect <commit>   # artefak 22.04 dari CI
./deploy.sh --only fl --dry-run           # rencana, tanpa menyentuh host
./deploy.sh --rollback                    # backup terbaru di tiap host
```

Alur per host: preflight → stop → backup `/root/sysd-rollback-<stamp>` →
install → cek `ldd` + `--version` (sudo, binary 0750) → start → tunggu
`Dataset siap`. Kegagalan memicu rollback otomatis dan menghentikan rollout;
host lain tidak disentuh. Host pertama adalah canary.

Artefak wajib dibangun di **Ubuntu 22.04 / glibc 2.35**. Binary 22.04 jalan
di 24.04, bukan sebaliknya. Detail: [runbooks/deploy.md](../runbooks/deploy.md).

## Switch coin

`coin-switch.sh` hanya menulis `ALGO`/`POOL`/`WALLET` di
`/etc/sysd/miner.env`, lalu restart unit. Binary tidak berubah.

```sh
sh ops/fleet/coin-switch.sh switch --algo bloz \
  --pool eu.rplant.xyz:7170 --wallet <WALLET_BLOZ> \
  --hosts ~/.config/xcb/switch.hosts --canary fl --dry-run
```

Alur: preflight ke seluruh inventory → canary → tunggu `CONTINUE` → rollout
serial, berhenti di kegagalan pertama. Snapshot per host di
`/root/xcb-switch-<stamp>`. Rollback memakai snapshot itu, bukan
`deploy.sh --rollback`. Detail: [runbooks/coin-switch.md](../runbooks/coin-switch.md).

## Monitoring

`watch.sh` membaca journal host, mengecek service aktif, hashrate minimum
(`MIN_HR`, default 400), persentase reject, reconnect, dan mendeteksi unit
`syscached@a/b`. Skrip ini **tidak** menghitung proses: miner kedua yang
membuat HR tetap di atas ambang tidak terdeteksi, jadi cek `ps` dan socket
pool secara manual. Alert lewat webhook dan/atau Telegram.
Konfigurasi di `~/.config/xcb/watch.env`; state cooldown di
`~/.local/state/xcb-watch`.

`pool-workers.sh` khusus pool XCB CatchThatRabbit: mengambil daftar worker
dari API pool dan menandai worker yang `last_share`-nya sudah lama. Angka
`hr` pool adalah share dalam jendela pendek, bukan hashrate instan.

Verifikasi deploy/switch yang benar selalu **share di sisi pool**, bukan
counter lokal. Untuk BLOZ, `coin-switch.sh verify-bloz` mengambil dua sampel
`walletEx` dan mensyaratkan `last_share` tiap worker maju.

## Status per 2026-12-01

Ini snapshot, bukan janji. Cek ulang sebelum bertindak.

- Sebelas host (10 fleet + `micro`) mining **BLOZ** di `eu.rplant.xyz:7170`,
  wallet fleet BLOZ. Binary terpasang melaporkan `364fd69` (build PR #35);
  hanya config yang berubah saat switch, bukan binary.
- Unit yang terpasang di host masih **legacy** `syscached.service` dengan
  `/etc/sysd/miner.env`. Unit `syscached@a/b` + `sysd-profile.sh` sudah ada
  di `main` (`11c3ef9`) tetapi **belum dipasang** di host mana pun.
- Rollback switch terakhir: `/root/xcb-switch-bloz-fleet-20261201` di
  kesebelas host. Untuk `micro`, rollback XCB memakai stamp
  `bloz-canary2-20261201` karena snapshot fase-2-nya sudah BLOZ.
- Repo `main` sudah memuat PR #39–#42; `ops/instabox` dihapus. Deploy clone
  di gateway belum tentu sama dengan `main` — cek `git log` di
  `~/xcb-deploy` sebelum memakai skrip di sana.

## Aturan tetap

- Satu host = satu miner. Hitung proses `sysd`/`xcb`, socket pool, dan
  `MainPID`; jangan hanya melihat service `active`.
- Jangan pernah menaruh wallet atau daftar host di commit, PR body, atau
  dokumen publik.
- Build, test, dan shellcheck dijalankan di `fl`, bukan di mesin operator.
- Merge PR hanya atas instruksi eksplisit.
