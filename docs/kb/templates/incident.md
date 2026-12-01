# Template — catatan insiden

> Status: draft · Tanggal: YYYY-MM-DD · Host: <nama> · Commit: <sha>

# Insiden — <ringkasan satu baris>

## Dampak

<berapa host, berapa lama, share/coin yang hilang, apakah masih berjalan>

## Garis waktu (UTC)

| Waktu | Kejadian |
|---|---|
| HH:MM | <gejala pertama / alert> |
| HH:MM | <tindakan> |
| HH:MM | <pemulihan> |

## Bukti

- `journalctl -u syscached` (potongan relevan, wallet diredaksi)
- `systemctl show -p MainPID -p NRestarts`
- pool-side: worker, `last_share`, target
- `--version`, seed, job id

## Akar masalah

<yang terbukti, bukan dugaan>

## Tindakan

<perbaikan sementara dan permanen; PR/commit>

## Pencegahan

<cek baru, test, atau perubahan runbook>
