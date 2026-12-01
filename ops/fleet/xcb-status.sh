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
CONF=${XCB_MINER_ENV:-/etc/sysd/miner.env}
SSH_USER=${SSH_USER:-ubuntu}
SSH_KEY=${SSH_KEY:-$HOME/.ssh/id_rsa}
SSH_TIMEOUT=${SSH_TIMEOUT:-30}
SELF=$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")

usage() {
    cat <<'EOF'
Pakai: sh xcb-status.sh [-w WALLET] [-r REGION] [-i DETIK] [-H] [-h]

  -w WALLET   wallet (default: $WALLET, lalu /etc/sysd/miner.env)
  -r REGION   region API pool: sg (default), de, fi
  -i DETIK    ulangi tiap DETIK detik (0 = sekali, default)
  -H          periksa juga semua host di ~/.config/xcb/fleet.hosts
  -h          bantuan ini

SSH_USER=${SSH_USER:-ubuntu}, SSH_KEY=${SSH_KEY:-~/.ssh/id_rsa},
SSH_TIMEOUT=${SSH_TIMEOUT:-30} (batas waktu tiap host).
Host key harus sudah ada di ~/.ssh/known_hosts.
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
case $SSH_TIMEOUT in
    ''|*[!0-9]*|0)
        echo "SSH_TIMEOUT tidak valid: '$SSH_TIMEOUT' (detik, bilangan bulat > 0)" >&2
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
HOSTS=${XCB_FLEET_HOSTS:-}
if [ -z "$HOSTS" ]; then
    for cand in "$HOME/.config/xcb/fleet.hosts" \
                "${SUDO_USER:+/home/$SUDO_USER/.config/xcb/fleet.hosts}" \
                /home/ubuntu/.config/xcb/fleet.hosts; do
        [ -n "$cand" ] && [ -f "$cand" ] && { HOSTS=$cand; break; }
    done
fi

# ---------------------------------------------------------------- sisi host

# fleet.hosts berisi hostname/IP sederhana, bukan opsi ssh atau perintah shell.
valid_host_label() {
    case $1 in
        ''|[!a-zA-Z0-9]*|*[!a-zA-Z0-9_.-]*) return 1 ;;
    esac
}

parse_host_entry() {
    entry=$(printf '%s\n' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -n "$entry" ] || return 1
    case $entry in
        \#*) return 1 ;;
        *=*) ;;
        *) return 2 ;;
    esac

    HOST_NAME=$(printf '%s\n' "${entry%%=*}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    HOST_ADDR=$(printf '%s\n' "${entry#*=}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    valid_host_label "$HOST_NAME" || return 2
    case $HOST_ADDR in
        ''|-*|*[!a-zA-Z0-9._:-]*) return 2 ;;
    esac
    return 0
}

# journalctl --grep keluar 1 saat belum ada baris yang cocok (mis. host baru
# start dan belum mencetak stats). Itu bukan error izin: pisahkan lewat stderr,
# sama seperti query hitungan error. Hasil dibaca dari $journal_out.
journal_query() {
    journal_out=
    q_err=$(mktemp "${TMPDIR:-/tmp}/xcb-status-q.XXXXXX") || return 1
    journal_out=$(sudo -n journalctl -u syscached --since "$start" --no-pager \
        --output=cat --grep="$1" -n 1 2> "$q_err")
    q_status=$?
    if [ "$q_status" -ne 0 ] &&
        { [ "$q_status" -ne 1 ] || [ -s "$q_err" ]; }; then
        rm -f "$q_err"
        return 1
    fi
    rm -f "$q_err"
    return 0
}

# Cetak satu baris tabel untuk host tempat fungsi ini jalan.
probe_host() {
    lbl=$1
    if ! command -v systemctl >/dev/null 2>&1; then
        printf '%-18s %s\n' "$lbl" "tanpa systemd — bukan host miner"
        return 0
    fi
    attempt=0
    while [ "$attempt" -lt 2 ]; do
        attempt=$((attempt + 1))
        state=$(systemctl is-active syscached 2>/dev/null || true)
        pid=$(systemctl show -p MainPID --value syscached 2>/dev/null || echo 0)
        start=$(systemctl show -p ActiveEnterTimestamp --value syscached 2>/dev/null || true)
        case $start in
            ''|n/a)
                printf '%-18s %-8s %-7s %s\n' "$lbl" "${state:-unknown}" "${pid:-0}" "belum ada baris stats"
                return 0 ;;
        esac

        err_file=$(mktemp "${TMPDIR:-/tmp}/xcb-status.XXXXXX") || {
            printf '%-18s %s\n' "$lbl" "gagal membuat berkas sementara"; return 0; }
        journal_error=$(mktemp "${TMPDIR:-/tmp}/xcb-status-error.XXXXXX") || {
            rm -f "$err_file"
            printf '%-18s %s\n' "$lbl" "gagal membuat berkas sementara"; return 0; }
        # The unprivileged script owns these temporary output files.
        # shellcheck disable=SC2024
        sudo -n journalctl -u syscached --since "$start" --no-pager --output=cat --grep='Auth error|reconnecting in|submit pool gagal' > "$err_file" 2> "$journal_error"
        journal_status=$?
        if [ "$journal_status" -ne 0 ] &&
            { [ "$journal_status" -ne 1 ] || [ -s "$journal_error" ]; }; then
            rm -f "$err_file" "$journal_error"
            printf '%-18s %-8s %-7s %s\n' "$lbl" "${state:-unknown}" "${pid:-0}" \
                "tidak bisa baca journal (jalankan dengan sudo)"
            return 0
        fi
        err=0
        [ "$journal_status" -eq 0 ] && err=$(awk 'END { print NR + 0 }' "$err_file")
        rm -f "$err_file"
        rm -f "$journal_error"

        journal_query '\[stats\] HR' || {
            printf '%-18s %-8s %-7s %s\n' "$lbl" "${state:-unknown}" "${pid:-0}" \
                "tidak bisa baca journal (jalankan dengan sudo)"
            return 0
        }
        stats_line=$journal_out
        journal_query 'New job' || {
            printf '%-18s %-8s %-7s %s\n' "$lbl" "${state:-unknown}" "${pid:-0}" \
                "tidak bisa baca journal (jalankan dengan sudo)"
            return 0
        }
        job_line=$journal_out
        start_after=$(systemctl show -p ActiveEnterTimestamp --value syscached 2>/dev/null || true)
        [ "$start" = "$start_after" ] && break
    done

    if [ "$start" != "$start_after" ]; then
        state=$(systemctl is-active syscached 2>/dev/null || true)
        pid=$(systemctl show -p MainPID --value syscached 2>/dev/null || echo 0)
        printf '%-18s %-8s %-7s %s\n' "$lbl" "${state:-unknown}" "${pid:-0}" \
            "service berubah saat pengecekan; coba lagi"
        return 0
    fi
    if [ -z "$stats_line" ]; then
        printf '%-18s %-8s %-7s %s\n' "$lbl" "${state:-unknown}" "${pid:-0}" "belum ada baris stats"
        return 0
    fi

    stats_line=$(printf '%s\n' "$stats_line" | sed 's/^.*\[stats\] //')
    job=$(printf '%s\n' "$job_line" | sed -n 's/^.*New job \([^ ]*\).*/\1/p')
    # Ambil metrik dari label A/R/diff agar tidak bergantung pada posisi prefix
    # timestamp/tag yang berbeda antar format keluaran journalctl.
    printf '%s\n' "$stats_line" | awk -v lbl="$lbl" -v st="${state:-unknown}" \
        -v pid="${pid:-0}" -v job="${job:-none}" -v err="$err" '
        {
            rate = $2 $3
            for (i = 1; i < NF; i++) {
                if ($i == "A") accepted = $(i + 1)
                if ($i == "R") rejected = $(i + 1)
                if ($i == "diff") diff = $(i + 1)
            }
            printf "%-18s %-8s %-7s %-4s %-3s %-9s %-7s %-10s %s\n",
                   lbl, st, pid, accepted, rejected, rate, diff, job, err
        }'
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
        missing=""
        while IFS= read -r line || [ -n "$line" ]; do
            parse_host_entry "$line"
            entry_status=$?
            [ "$entry_status" -eq 1 ] && continue
            if [ "$entry_status" -ne 0 ]; then
                echo "fleet.hosts: entri tidak valid, dilewati" >&2
                HOST_FILE_STATUS=1
                continue
            fi
            if ! printf '%s\n' "$wrk" | jq -e --arg name "$HOST_NAME" \
                '.workers | has($name)' >/dev/null 2>&1; then
                missing="$missing $HOST_NAME"
            fi
        done < "$hosts_file"
        if [ -n "$missing" ]; then
            printf 'Belum tercatat di pool:%s\n' "$missing"
        elif [ "$HOST_FILE_STATUS" -ne 0 ]; then
            printf 'Sebagian entri fleet.hosts tidak dapat diperiksa.\n'
        else
            printf 'Semua host di fleet.hosts sudah tercatat di pool.\n'
        fi
    fi
}

# ---------------------------------------------------------------- alur

render_all() {
    HOST_FILE_STATUS=0
    if render_pool; then
        pool_status=0
    else
        pool_status=$?
    fi
    printf '\n'
    host_status=$HOST_FILE_STATUS
    if [ "$ALLHOSTS" -eq 1 ]; then
        hosts_file=$HOSTS
        if [ -z "$hosts_file" ]; then
            echo "fleet.hosts tidak ada (dicari di ~/.config/xcb/fleet.hosts)" >&2
            return 1
        fi
        printf '%-18s %-8s %-7s %-4s %-3s %-9s %-7s %-10s %s\n' \
            HOST STATE PID "A" "R" HR DIFF JOB ERR
        while IFS= read -r line || [ -n "$line" ]; do
            parse_host_entry "$line"
            entry_status=$?
            [ "$entry_status" -eq 1 ] && continue
            if [ "$entry_status" -ne 0 ]; then
                printf '%-18s %s\n' "fleet.hosts" "entri fleet.hosts tidak valid"
                host_status=1
                continue
            fi
            if [ "$HOST_ADDR" = "local" ]; then
                probe_host "$HOST_NAME"
            elif [ ! -r "$SELF" ]; then
                printf '%-18s %s\n' "$HOST_NAME" "butuh file script (bukan pipe) untuk -H"
                host_status=1
            elif ! command -v timeout >/dev/null 2>&1; then
                printf '%-18s %s\n' "$HOST_NAME" "timeout command tidak ditemukan"
                host_status=1
            else
                remote_output=$(mktemp "${TMPDIR:-/tmp}/xcb-status-ssh.XXXXXX") || {
                    printf '%-18s %s\n' "$HOST_NAME" "gagal membuat berkas sementara"
                    host_status=1
                    continue
                }
                if timeout "$SSH_TIMEOUT" ssh -q -o BatchMode=yes \
                    -o StrictHostKeyChecking=yes -o ConnectTimeout=8 -i "$SSH_KEY" \
                    "$SSH_USER@$HOST_ADDR" "XCBLBL=$HOST_NAME sh -s" \
                    < "$SELF" > "$remote_output" 2>/dev/null; then
                    cat "$remote_output"
                else
                    ssh_status=$?
                    if [ "$ssh_status" -eq 124 ] || [ "$ssh_status" -eq 137 ]; then
                        printf '%-18s %s\n' "$HOST_NAME" "timeout setelah ${SSH_TIMEOUT}s"
                    else
                        printf '%-18s %s\n' "$HOST_NAME" "tidak terjangkau"
                    fi
                    host_status=1
                fi
                rm -f "$remote_output"
            fi
        done < "$hosts_file"
    else
        printf '%-18s %-8s %-7s %-4s %-3s %-9s %-7s %-10s %s\n' \
            HOST STATE PID "A" "R" HR DIFF JOB ERR
        probe_host "$(hostname)"
        printf '(pakai -H untuk semua host di fleet.hosts)\n'
    fi
    [ "$pool_status" -eq 0 ] || return "$pool_status"
    return "$host_status"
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
