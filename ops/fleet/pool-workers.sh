#!/bin/sh
# pool-workers.sh — status worker XCB di pool CatchThatRabbit.
#
# POSIX sh (jalan dengan `sh pool-workers.sh`), butuh curl dan jq.
# Wallet diambil dari -w, lalu $WALLET, lalu /etc/sysd/miner.env — env file itu
# hanya dipakai kalau POOL-nya memang CatchThatRabbit.
#
#   sh pool-workers.sh                    # sekali tampil
#   sh pool-workers.sh -i 60              # ulang tiap 60 detik
#   sh pool-workers.sh -w <wallet> -r eu  # wallet dan region lain
#
# Catatan: `hr` pool dihitung dari jumlah share dalam jendela pendek, bukan
# kecepatan instan. Pada diff 2,78M satu share bernilai ~1,5 kH/s, jadi angka
# hr melompat dalam kelipatan itu. `offline` berarti belum ada share dalam
# ~30 menit, bukan miner berhenti — cek service di host untuk memastikan.

set -eu

REGION=${XCB_POOL_REGION:-sg}
UA='Mozilla/5.0'
INTERVAL=0
WALLET=${WALLET:-}

usage() {
    cat <<'EOF'
Pakai: sh pool-workers.sh [-w WALLET] [-r REGION] [-i DETIK]

  -w WALLET   alamat wallet (default: $WALLET atau /etc/sysd/miner.env)
  -r REGION   region API pool: sg (default), de, fi, am, id
  -i DETIK    ulangi tiap DETIK detik (0 = sekali, default)
  -h          tampilkan bantuan ini
EOF
}

while getopts "w:r:i:h" opt; do
    case $opt in
        w) WALLET=$OPTARG ;;
        r) REGION=$OPTARG ;;
        i) INTERVAL=$OPTARG ;;
        h) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
done

# Region masuk ke nama host, jadi tolak apa pun yang bisa memindahkan
# request ke host lain (garis miring, titik, titik dua).
case $REGION in
    ''|*[!a-z0-9-]*)
        echo "region tidak valid: '$REGION' (pakai huruf/angka, mis. sg)" >&2
        exit 2
        ;;
esac
API="https://${REGION}-api.catchthatrabbit.com/v2/api"

# `test -gt` menerima sampah sebagai 0, dan dulu -i salah diam-diam
# berjalan sekali. Tolak di sini.
case $INTERVAL in
    ''|*[!0-9]*)
        echo "interval tidak valid: '$INTERVAL' (detik, bilangan bulat >= 0)" >&2
        exit 2
        ;;
esac

# Wallet dari env file hanya dipakai kalau file itu konfigurasi pool XCB.
# install.sh menulis environment CONN (CONN_ADDRESS/CONN_POOL); mengambil
# WALLET dari sana akan menanyakan akun yang salah ke API CatchThatRabbit.
if [ -z "$WALLET" ] && [ -r /etc/sysd/miner.env ]; then
    env_pool=$(sed -n 's/^POOL=//p' /etc/sysd/miner.env | head -n 1)
    case $env_pool in
        *catchthatrabbit*)
            WALLET=$(sed -n 's/^WALLET=//p' /etc/sysd/miner.env | head -n 1)
            ;;
        '')
            echo "peringatan: /etc/sysd/miner.env tidak menyebut POOL XCB (kemungkinan" >&2
            echo "environment CONN); pakai -w untuk wallet pool CatchThatRabbit" >&2
            ;;
        *)
            echo "peringatan: POOL di /etc/sysd/miner.env adalah '$env_pool', bukan" >&2
            echo "CatchThatRabbit; pakai -w untuk wallet pool XCB" >&2
            ;;
    esac
fi
WALLET=${WALLET%%.*}
if [ -z "$WALLET" ]; then
    echo "wallet kosong: pakai -w, \$WALLET, atau jalankan di host dengan /etc/sysd/miner.env" >&2
    exit 2
fi

command -v curl >/dev/null 2>&1 || { echo "curl tidak ditemukan" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "jq tidak ditemukan" >&2; exit 1; }

fetch() {
    curl -fsS -A "$UA" --max-time 15 "$API/$1/$WALLET"
}

render() {
    acc=$(fetch accounts) || { echo "gagal mengambil data akun dari $API" >&2; return 1; }
    wrk=$(fetch workers) || { echo "gagal mengambil data worker dari $API" >&2; return 1; }
    # Diambil setelah request supaya umur share tidak lebih tua dari data.
    now=$(date +%s)

    printf 'Pool CatchThatRabbit %s — %s\n' "$REGION" "$(date -u '+%Y-%m-%d %H:%M:%SZ')"
    printf 'Wallet %s\n\n' "$WALLET"

    # Output jq ditampung dulu: kegagalan parsing harus terlihat, bukan
    # berakhir sebagai tabel kosong dengan exit 0 (status pipeline = while).
    rows=$(printf '%s\n' "$wrk" | jq -r --argjson now "$now" '
        [.workers | to_entries[] | {
            name: .key,
            status: (if .value.offline then "offline" else "online" end),
            hr: .value.hr,
            hr2: .value.hr2,
            age: ((($now - .value.lastBeat) / 60) | floor)
        }]
        | sort_by([(if .status == "online" then 0 else 1 end), -.hr, .name])
        | .[]
        | [.name, .status, (.hr | tostring), (.hr2 | tostring), (.age | tostring)]
        | @tsv') || { echo "respons worker tidak dikenal: $API" >&2; return 1; }

    printf '%-18s %-8s %8s %8s %12s\n' WORKER STATUS HR HR2 "SHARE AKHIR"
    if [ -n "$rows" ]; then
        printf '%s\n' "$rows" |
        while IFS="$(printf '\t')" read -r name status hr hr2 age; do
            printf '%-18s %-8s %8s %8s %9sm lalu\n' "$name" "$status" "$hr" "$hr2" "$age"
        done
    fi

    printf '\n'
    summary=$(printf '%s\n' "$acc" | jq -r --argjson now "$now" '
        "Online \(.workersOnline)/\(.workersOnline + .workersOffline)"
        + " | current \(.currentHashrate) H/s | hashrate \(.hashrate) H/s"
        + "\nroundShares \(.roundShares) | immature \(.stats.immature)"
        + " | balance \(.stats.balance)"
        + " | share terakhir \((($now - .stats.lastShare) / 60) | floor) menit lalu"') ||
        { echo "respons akun tidak dikenal: $API" >&2; return 1; }
    printf '%s\n' "$summary"
}

if [ "$INTERVAL" -gt 0 ]; then
    while :; do
        printf '\033[H\033[2J'
        # Satu timeout/5xx tidak boleh menghentikan pemantauan: tunggu
        # interval lalu coba lagi. Mode sekali jalan tetap keluar dengan
        # status gagal.
        render || printf '\ngagal mengambil data; coba lagi dalam %s detik.\n' "$INTERVAL" >&2
        printf '\nCtrl-C untuk berhenti. Refresh tiap %s detik.\n' "$INTERVAL"
        sleep "$INTERVAL"
    done
else
    render
fi
