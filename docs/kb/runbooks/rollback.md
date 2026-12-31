# Runbook — rollback

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `00ae3f0`

Rollback ada tiga lapis. Pilih sesuai yang terakhir diubah.

| Yang diubah | Tool | Sumber |
|---|---|---|
| Biner + library + unit | `deploy.sh --rollback [stamp]` | `/root/sysd-rollback-<stamp>` |
| Config coin | `coin-switch.sh rollback --stamp` | `/root/xcb-switch-<stamp>` |
| Profil A/B | `sysd-profile switch a\|b` | `/etc/sysd/{a,b}.env` |

## Rollback biner

```bash
cd ops/fleet
./deploy.sh --rollback                 # backup terbaru di tiap host
./deploy.sh --rollback 20261105-112843 # stamp tertentu
```

Tanpa stamp, `deploy.sh --rollback` memilih backup **terbaru di tiap host**
secara independen. Setelah rollout parsial, host yang tidak disentuh bisa
dipulihkan ke backup yang lebih lama/berbeda. Untuk rollback parsial, selalu
sebutkan stamp.

Per host: stop → restore binary/library/unit/config/hidepid dari backup →
`daemon-reload` → start → tunggu `Dataset siap`. Verifikasi satu proses,
login pool, dan share.

## Rollback config coin

```sh
sh ops/fleet/coin-switch.sh rollback \
  --hosts ~/.config/xcb/switch.hosts --stamp <STAMP>
```

Skrip menyimpan config + state service sebelum rollback; kalau config historis
gagal start, config pra-rollback dipulihkan lagi. Kalau pemulihan itu juga
gagal, file dibiarkan dan skrip melaporkan kegagalan — jangan menebak.

## Rollback manual (kalau tool tidak tersedia)

```sh
sudo systemctl stop syscached
sudo install -m 0750 /root/sysd-rollback-<stamp>/sysd /usr/local/sbin/sysd
sudo install -m 0640 /root/sysd-rollback-<stamp>/libsyscache.so /usr/local/sbin/libsyscache.so
sudo install -m 0644 /root/sysd-rollback-<stamp>/syscached.service /etc/systemd/system/syscached.service
sudo install -m 0600 /root/sysd-rollback-<stamp>/miner.env /etc/sysd/miner.env
# Kalau backup memuat hidepid unit/drop-in, pulihkan juga:
sudo install -m 0644 /root/sysd-rollback-<stamp>/sysd-proc-hidepid.service /etc/systemd/system/
sudo install -m 0644 /root/sysd-rollback-<stamp>/10-hidepid.conf /etc/systemd/system/syscached.service.d/
sudo systemctl daemon-reload
sudo systemctl start syscached
```

`apply.sh` membackup `/etc/sysd/miner.env` dan `/etc/xcb/miner.env` dengan
basename yang sama (`miner.env`), jadi salah satu bisa menimpa yang lain.
Baca `files.list` di direktori backup untuk melihat target aslinya; jangan
menebak dari nama file. `deploy.sh --rollback` memakai manifest ini.

`deploy.sh` tidak memasang trap sinyal; kalau deploy terhenti di tengah,
rollback manual mungkin perlu dijalankan.

## Verifikasi setelah rollback

- [ ] `systemctl is-active syscached` = `active`
- [ ] satu proses `sysd`, PPID 1, `MainPID` cocok
- [ ] `--version` melaporkan commit yang diharapkan
- [ ] journal: login pool + `Dataset siap` (randomy: `Dataset siap dalam Xs`;
      conn/bloz/zcd/zmr: `Dataset siap (FAST|LIGHT)`)
- [ ] share diterima pool dalam jendela yang wajar
- [ ] `NRestarts` tidak naik

## Jangan

- Jangan rollback ke snapshot yang lebih lama dari switch terakhir tanpa
  memeriksa stamp-nya.
- Jangan menyalin `miner.env` antar host; `WORKER` dan `THREADS` berbeda.
- Jangan menghapus backup sebelum rollout berikutnya terbukti sehat.
