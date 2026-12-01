# Topologi Build & Fleet

Dokumen ini menjelaskan dua titik masuk ke infrastruktur miner dan host apa saja
di baliknya. Alamat IP, wallet, dan key **tidak** ditulis di sini — repo ini
publik. Alamat host ada di `~/.config/xcb/fleet.hosts` (per gateway) dan
`~/.config/xcb/switch.hosts` (inventory 11 host untuk coin switch); key ada di
`~/.ssh/`.

---

## Aturan utama

1. **Jangan build atau test di mesin lokal.** Semua build, `ctest`, dan
   `shellcheck` dijalankan di `fl`. Mesin lokal hanya untuk membaca file,
   `git`, dan menyunting kode.
2. **Jangan jalankan dua miner di satu host.** Setiap host harus punya tepat
   satu proses `sysd` di bawah unit systemd.
3. **Deploy dijalankan per subtree gateway**, bukan satu run untuk semua host:
   satu run di `fl` (fl + ai-workers) dan satu run di `security-learning`
   (security-learning + agents).
4. **Jangan jalankan skrip fleet dengan `sudo`.** Hop SSH harus memakai key
   user biasa; file root dibaca lewat `sudo -n` di dalam skrip.

---

## `fl` — host build + worker + gateway

| Peran | Keterangan |
|---|---|
| Host build | sumber di `~/xcb-harden` (build inkremental), clone deploy di `~/xcb-deploy` |
| Worker | menjalankan `syscached.service` seperti host lain |
| Gateway | satu-satunya pintu ke `ai-workers-1..4` |

```bash
# dari lokal
ssh fl
# dari fl ke worker
ssh -o BatchMode=yes ubuntu@<alamat-ai-worker> '<perintah>'
```

Build:

```bash
rsync -a --delete --exclude='.git' --exclude='/build' --exclude='/build-*' \
    <repo-lokal>/ ubuntu@<fl>:/home/ubuntu/xcb-harden/
ssh ubuntu@<fl> 'cd ~/xcb-harden && cmake --build build --parallel 4'
ssh ubuntu@<fl> 'cd ~/xcb-harden/build && ctest --output-on-failure'
```

Deploy subtree fl:

```bash
cd ~/xcb-deploy/ops/fleet
./deploy.sh --from <dir-artefak> --only fl --dry-run
./deploy.sh --from <dir-artefak>
```

`deploy.sh` membaca `~/.config/xcb/fleet.hosts` di host tempat ia dijalankan.

---

## `security-learning` — jump host + worker

| Peran | Keterangan |
|---|---|
| Jump host | satu-satunya pintu masuk ke `agents-1..4` |
| Worker | menjalankan `syscached.service` seperti host lain |

```bash
# dari lokal: key ecdsa hanya berlaku untuk jump host
ssh security-learning
# dari jump host: key rsa milik host itu menjangkau worker
ssh -o BatchMode=yes ubuntu@<alamat-agent> '<perintah>'
```

Deploy subtree security-learning:

```bash
cd ~/xcb-deploy/ops/fleet
./deploy.sh --from <dir-artefak> --dry-run
./deploy.sh --from <dir-artefak>
```

---

## `micro` — host di luar kedua gateway

`micro` bukan bagian dari subtree mana pun dan tidak dijangkau lewat gateway.
Host ini Ubuntu 24.04, dikelola manual oleh operator (akun `eouser`), dan ikut
dalam inventory coin switch sebagai host ke-11. Jangan masukkan `micro` ke
`fleet.hosts` gateway.

---

## Peta ringkas

```
lokal
 ├── id_rsa    → fl ──────────────── ai-workers-1..4
 └── id_ecdsa  → security-learning ─ agents-1..4

lokal ─────────→ micro (eouser@, manual)
```

Total 10 host fleet (fl + 4 ai-workers + security-learning + 4 agents) plus
`micro` = 11 host dalam inventory switch.

---

## Status terpasang (2026-12-01)

- Biner: `/usr/local/sbin/sysd` (0750), `libsyscache.so` (0640) di sampingnya.
- Unit: legacy `syscached.service` di semua host. `syscached@a/b` +
  `sysd-profile.sh` sudah di `main` tetapi belum dipasang.
- Config: `/etc/sysd/miner.env` (0600). Fleet saat ini `ALGO=bloz`,
  `POOL=eu.rplant.xyz:7170`.
- Tooling hanya ada di dua gateway: `~/xcb-deploy` (clone) dan
  `~/xcb-status.sh` (status XCB). Worker dan `micro` tidak memegang tooling.

---

## Yang sering salah

| Anggapan | Kenyataan |
|---|---|
| `fl` dan `security-learning` satu mesin dengan dua IP | Dua VM berbeda; machine-id, MAC, dan SSH host key semuanya beda |
| Satu deploy bisa menjangkau semua host | Tiap gateway hanya menjangkau subtree-nya; jalankan dua kali |
| `fl` bisa men-deploy worker agents | Tidak; key fl tidak diotorisasi di sana |
| Worker bisa dihubungi langsung dari lokal | Hanya lewat gateway (nested ssh) |
| `micro` ada di `fleet.hosts` | Tidak; ia hanya ada di inventory switch |
| Miner boleh dijalankan manual untuk uji | Hanya lewat unit systemd, satu proses per host |
