#!/bin/sh
# xcb-status.sh — status fleet XCB dalam satu perintah.
#
#   sh xcb-status.sh              # pool + host tempat script jalan
#   sh xcb-status.sh -H           # pool + semua host di ~/.config/xcb/fleet.hosts
#   sh xcb-status.sh -i 60        # ulang tiap 60 detik
#   sh xcb-status.sh -w WALLET    # dari mesin yang bukan miner
#
# JANGAN dijalankan dengan sudo: skrip memakai `sudo -n` sendiri untuk membaca
# miner.env dan journal, sedangkan hop SSH harus jalan sebagai user biasa —
# root tidak punya key ke worker, jadi `sudo sh xcb-status.sh -H` akan
# melaporkan semua worker "tidak terjangkau".
#
# Sisi pool: curl + jq + internet, jalan dari mana saja.
# Sisi host: butuh sudo -n (miner.env 0600) dan, untuk -H,
# ~/.config/xcb/fleet.hosts (fl: fl + ai-workers-1..4,
# security-learning: security-learning + agents-1..4).
#
# Angka HR di tabel pool BUKAN kecepatan: pool menghitungnya dari jumlah share
# dalam jendela pendek, jadi nilainya melompat dalam kelipatan (diff/1800).
# Pakai kolom HR di tabel host untuk kecepatan sebenarnya.

set -u

REGION=${XCB_POOL_REGION:-sg}
UA='Mozilla/5.0'
INTERVAL=0
WALLET=${WALLET:-}
ALLHOSTS=0
CONF=/etc/sysd/miner.env
SELF=$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")

usage() {
    cat <<'EOF'
Pakai: sh xcb-status.sh [-w WALLET] [-r REGION] [-i DETIK] [-H] [-h]

  -w WALLET   wallet (default: $WALLET, lalu /etc/sysd/miner.env)
  -r REGION   region API pool: sg (default), de, fi
  -i DETIK    ulangi tiap DETIK detik (0 = sekali, default)
  -H          periksa juga semua host di ~/.config/xcb/fleet.hosts
  -h          bantuan ini

Jalankan sebagai user biasa, bukan `sudo sh`: hop SSH harus memakai key user.
EOF
}

while getopts "w:r:i:Hh" opt; do
    case $opt in
        w) WALLET=$OPTARG ;;
        r) REGION=$OPTARG ;;
        i) INTERVAL=$OPTARG ;;
        H) ALLHOSTS=1 ;;
        h) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
done

case $REGION in
    ''|*[!a-z0-9-]*)
        echo "region tidak valid: '$REGION' (pakai huruf/angka, mis. sg)" >&2
        exit 2 ;;
esac
case $INTERVAL in
    ''|*[!0-9]*)
        echo "interval tidak valid: '$INTERVAL' (detik, bilangan bulat >= 0)" >&2
        exit 2 ;;
esac

API="https://${REGION}-api.catchthatrabbit.com/v2/api"

# Wallet: -w, lalu $WALLET, lalu miner.env — env hanya dipakai kalau POOL-nya
# memang CatchThatRabbit, supaya tidak menanyakan akun yang salah ke pool.
if [ -z "$WALLET" ] && [ -f "$CONF" ]; then
    if [ -r "$CONF" ]; then
        env_pool=$(sed -n 's/^POOL=//p' "$CONF" | head -n 1)
        env_wallet=$(sed -n 's/^WALLET=//p' "$CONF" | head -n 1)
    else
        # File 0600 milik root: baca lewat sudo -n, jangan minta seluruh
        # script dijalankan sebagai root (hop SSH harus tetap user biasa).
        env_pool=$(sudo -n sed -n 's/^POOL=//p' "$CONF" 2>/dev/null | head -n 1)
        env_wallet=$(sudo -n sed -n 's/^WALLET=//p' "$CONF" 2>/dev/null | head -n 1)
    fi
    case $env_pool in
        *catchthatrabbit*) WALLET=$env_wallet ;;
    esac
fi
WALLET=${WALLET%%.*}

# fleet.hosts milik user yang memanggil, bukan root: `sudo sh` membuat $HOME
# jadi /root, dan file-nya ada di ~/.config/xcb milik ubuntu.
HOSTS=""
for cand in "$HOME/.config/xcb/fleet.hosts" \
            "${SUDO_USER:+/home/$SUDO_USER/.config/xcb/fleet.hosts}" \
            /home/ubuntu/.config/xcb/fleet.hosts; do
    [ -n "$cand" ] && [ -f "$cand" ] && { HOSTS=$cand; break; }
done

# ---------------------------------------------------------------- sisi host

# Cetak satu baris tabel untuk host tempat fungsi ini jalan.
probe_host() {
    lbl=$1
    if ! command -v systemctl >/dev/null 2>&1; then
        printf '%-18s %s\n' "$lbl" "tanpa systemd — bukan host miner"
        return 0
    fi
    state=$(systemctl is-active syscached 2>/dev/null || true)
    pid=$(systemctl show -p MainPID --value syscached 2>/dev/null || echo 0)
    start=$(systemctl show -p ActiveEnterTimestamp --value syscached 2>/dev/null || true)
    j=$(sudo -n journalctl -u syscached --since "$start" --no-pager 2>/dev/null) || {
        printf '%-18s %s\n' "$lbl" "tidak bisa baca journal (jalankan dengan sudo)"; return 0; }
    err=$(printf '%s\n' "$j" | grep -c "Auth error")
    err=$((err + $(printf '%s\n' "$j" | grep -c "reconnecting in")))
    err=$((err + $(printf '%s\n' "$j" | grep -c "submit pool gagal")))
    last=$(printf '%s\n' "$j" | grep "\[stats\] HR" | tail -1 | sed 's/.*\[stats\] //')
    job=$(printf '%s\n' "$j" | grep "New job" | tail -1 | awk '{print $3}')
    if [ -z "$last" ]; then
        printf '%-18s %-8s %-7s %s\n' "$lbl" "$state" "$pid" "belum ada baris stats"
        return 0
    fi
    # HR 1.89 kH/s (avg ..) | A 2 R 0 W 0 | diff 4.04M | pool | job x
    printf '%s\n' "$last" | awk -v lbl="$lbl" -v st="$state" -v pid="$pid" -v job="${job:-none}" -v err="$err" '
        { printf "%-18s %-8s %-7s %-4s %-3s %-9s %-7s %-10s %s\n",
                 lbl, st, pid, $9, $11, $2 $3, $16, job, err }'
}

# ---------------------------------------------------------------- sisi pool

fetch() { curl -fsS -A "$UA" --max-time 15 "$API/$1/$WALLET"; }

render_pool() {
    if [ -z "$WALLET" ]; then
        echo "wallet kosong: pakai -w, \$WALLET, atau jalankan di host miner" >&2
        return 1
    fi
    command -v curl >/dev/null 2>&1 || { echo "curl tidak ditemukan" >&2; return 1; }
    command -v jq >/dev/null 2>&1 || { echo "jq tidak ditemukan" >&2; return 1; }

    acc=$(fetch accounts) || { echo "gagal mengambil akun dari $API" >&2; return 1; }
    wrk=$(fetch workers) || { echo "gagal mengambil worker dari $API" >&2; return 1; }
    now=$(date +%s)

    printf 'Pool CatchThatRabbit %s — %s\n' "$REGION" "$(date -u '+%Y-%m-%d %H:%M:%SZ')"
    printf 'Wallet %s\n\n' "$WALLET"

    rows=$(printf '%s\n' "$wrk" | jq -r --argjson now "$now" '
        [.workers | to_entries[] | {
            name: .key,
            status: (if .value.offline then "offline" else "online" end),
            hr: .value.hr,
            age: ((($now - .value.lastBeat) / 60) | floor)
        }]
        | sort_by([(if .status == "online" then 0 else 1 end), -.hr, .name])
        | .[]
        | [.name, .status, (.hr | tostring), (.age | tostring)]
        | @tsv') || { echo "respons worker tidak dikenal: $API" >&2; return 1; }

    printf '%-18s %-8s %8s %12s\n' WORKER STATUS HR "SHARE AKHIR"
    if [ -n "$rows" ]; then
        printf '%s\n' "$rows" | while IFS="$(printf '\t')" read -r name status hr age; do
            printf '%-18s %-8s %8s %9sm lalu\n' "$name" "$status" "$hr" "$age"
        done
    fi
    printf '\n'

    printf '%s\n' "$acc" | jq -r --argjson now "$now" '
        "Online \(.workersOnline)/\(.workersOnline + .workersOffline)"
        + " | share terakhir \((($now - .stats.lastShare) / 60) | floor) menit lalu"
        + "\nbalance \(.stats.balance) | immature \(.stats.immature)"
        + " | roundShares \(.roundShares)"' 2>/dev/null || true
    printf '(HR pool = jumlah share x diff/1800, bukan kecepatan host)\n'

    # Nama host yang belum tercatat di pool: record worker baru dibuat setelah
    # share valid pertama, jadi ini daftar "belum dapat share", bukan mati.
    hosts_file=$HOSTS
    if [ -n "$hosts_file" ]; then
        names=$(printf '%s\n' "$wrk" | jq -r '.workers | keys[]' 2>/dev/null)
        missing=""
        while IFS='=' read -r h _; do
            [ -n "${h:-}" ] || continue
            case $h in \#*) continue ;; esac
            printf '%s\n' "$names" | grep -qx "$h" || missing="$missing $h"
        done < "$hosts_file"
        if [ -n "$missing" ]; then
            printf 'Belum tercatat di pool:%s\n' "$missing"
        else
            printf 'Semua host di fleet.hosts sudah tercatat di pool.\n'
        fi
    fi
}

# ---------------------------------------------------------------- alur

render_all() {
    render_pool
    printf '\n'
    if [ "$ALLHOSTS" -eq 1 ]; then
        hosts_file=$HOSTS
        if [ -z "$hosts_file" ]; then
            echo "fleet.hosts tidak ada (dicari di ~/.config/xcb/fleet.hosts)" >&2
            return 1
        fi
        printf '%-18s %-8s %-7s %-4s %-3s %-9s %-7s %-10s %s\n' \
            HOST STATE PID "A" "R" HR DIFF JOB ERR
        while IFS='=' read -r name addr; do
            [ -n "${name:-}" ] || continue
            case $name in \#*) continue ;; esac
            if [ "$addr" = "local" ]; then
                probe_host "$name"
            elif [ -r "$SELF" ]; then
                # Script dikirim sebagai stdin, jadi JANGAN pakai ssh -n.
                ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=8 \
                    ubuntu@"$addr" "XCBLBL='$name' sh -s" < "$SELF" 2>/dev/null |
                    grep -v "post-quantum\|store now\|openssh.com/pq" ||
                    printf '%-18s %s\n' "$name" "tidak terjangkau"
            else
                printf '%-18s %s\n' "$name" "butuh file script (bukan pipe) untuk -H"
            fi
        done < "$hosts_file"
    else
        printf '%-18s %-8s %-7s %-4s %-3s %-9s %-7s %-10s %s\n' \
            HOST STATE PID "A" "R" HR DIFF JOB ERR
        probe_host "$(hostname)"
        printf '(pakai -H untuk semua host di fleet.hosts)\n'
    fi
}

# Dipanggil oleh -H di host tujuan: periksa host itu saja lalu keluar.
if [ -n "${XCBLBL:-}" ]; then
    probe_host "$XCBLBL"
    exit 0
fi

if [ "$INTERVAL" -gt 0 ]; then
    while :; do
        printf '\033[H\033[2J'
        render_all || printf '\ngagal; coba lagi dalam %s detik.\n' "$INTERVAL" >&2
        printf '\nCtrl-C untuk berhenti. Refresh tiap %s detik.\n' "$INTERVAL"
        sleep "$INTERVAL"
    done
else
    render_all
fi
