# Troubleshooting

> Status: current · Diperbarui: 2026-12-01 · Basis: `main` `00ae3f0`

Urutan diagnosis yang aman: **service → proses → pool login → job → share →
pool-side**. Jangan restart sebelum membaca journal; restart menghapus bukti
dan kadang menyembunyikan masalah.

## Gejala umum

| Gejala | Penyebab yang paling sering | Cara cek |
|---|---|---|
| Service `active` tapi 0 share >5 menit, HR normal | Engine/job awal korup (kelas job-race) | `journalctl -u syscached -n 50`; lihat job id dan seed; restart lalu pantau — [runbook](../runbooks/incident-found-zero.md) |
| HR turun ~20–30% setelah seed berubah | Dataset jatuh ke page 4K | `grep HugePages_Free /proc/meminfo`; cari `jatuh ke 4K page` di journal; restart memulihkan |
| HR ~50% dari harapan | Auto-detect memilih light mode | Cari `auto FULL_MEM=0`; cek RAM/cgroup; paksa `FULL_MEM=1` hanya kalau RAM cukup |
| `cache alloc failed` | `FULL_MEM`/`LARGE_PAGES` dipaksa, RAM/hugepages tidak cukup | Lepas env paksa; biarkan auto-detect |
| `No workers created` | VM gagal dibuat (hugepages/RAM/CPU) | Cek `HugePages_Free`, `nproc`, `Cpus_allowed_list` |
| `Pool login OK` tidak muncul | DNS, TLS, atau format login ditolak pool | `journalctl`; cek `POOL`/`CONN_POOL`; pool tertentu butuh format alamat tertentu |
| `Invalid address` saat login | Binary lama mengirim `wallet.worker` ke pool yang memvalidasi alamat telanjang | Cek `--version`; pool CatchThatRabbit butuh `params[0]` = alamat saja (PR #35) |
| Share `A` banyak tapi pool tidak mencatat | `A` hanya ACK; target 60-hex tidak dinormalisasi; atau salah backend | Cek target di log; pastikan `TargetNorm` aktif; verifikasi di API pool |
| `stale share` sesekali | Normal: share menemukan job yang sudah diganti | Wajar selama <~10%; naik terus = job id tidak update atau link lambat |
| Worker 0 H/s | CPU affinity memilih core di luar cpuset | `lscpu`, `Cpus_allowed_list`; kurangi `THREADS` |
| Dua miner di satu host | HR terbagi; biasanya unit/timer ganda | Hitung proses `sysd`/`xcb`, socket ke pool, `MainPID` |
| `systemctl stop` menggantung | Build lama memakai `PTRACE_TRACEME` | Cek `--version`; hentikan paksa, pasang build baru |
| Build gagal `RandomY not found` / `FTXUI not found` | Submodule belum di-init | `git submodule update --init --recursive` |
| Binary 22.04 tidak mau jalan di 24.04 | Salah arah kompatibilitas | Binary 24.04 tidak untuk worker 22.04; pakai artefak `xcb-2204` |
| `install.sh`: `xcb tidak ada di <dir>` | Skrip dijalankan dari checkout, bukan dari direktori staging | Ia mengambil artefak dari `dirname $0`; staging 6 file (termasuk `apply.sh`) — [runbook](../runbooks/fresh-vps.md) |
| `sysctl: setting key "vm.mmap_min_addr": Operation not permitted` | File sysctl image menulis kunci yang tidak di-namespace (container) | **Sudah ditoleransi installer** (hanya peringatan, lanjut di page 4K) — `sysctl --system` tidak lagi dipakai. Cek efeknya: `systemd-detect-virt`; `sysctl vm.nr_hugepages` — [runbook](../runbooks/fresh-vps.md#kalau-hugepages-ditolak-host) |

## Cek cepat satu host

```sh
systemctl is-active syscached
systemctl show -p MainPID -p NRestarts syscached
ps -eo pid,ppid,comm,args | grep -E '[s]ysd|[x]cb'
ss -tnp | grep -E ':(7170|17194|17197|8008)\b'
journalctl -u syscached -n 80 --no-pager
grep -E 'HugePages_(Total|Free)' /proc/meminfo
```

Yang diharapkan: satu proses dengan PPID 1, satu socket pool, `MainPID` sama
dengan PID proses, dan journal memuat login pool serta `Dataset siap`.

## Cek cepat fleet

`ops/fleet/watch.sh --dry-run` menjalankan pemeriksaan tanpa mengirim alert.
`ops/fleet/pool-workers.sh` membaca sisi pool XCB. Untuk BLOZ, pakai
`coin-switch.sh verify-bloz` (dua sampel `walletEx`, `last_share` harus maju).

## Yang tidak boleh dilakukan

- Jangan menyimpulkan kredit dari counter `A` lokal.
- Jangan membandingkan hashrate dua miner pada target/diff pool yang berbeda.
- Jangan menjalankan miner kedua untuk "mengetes" di host produksi.
- Jangan menyalin wallet atau isi `miner.env` ke tiket/PR.
