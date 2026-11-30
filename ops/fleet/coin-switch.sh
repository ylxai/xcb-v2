#!/bin/sh
# Switch a configured fleet between XCB/RandomY and BLOZ without dual mining.
set -u
SVC=${SVC:-syscached}
CONF=${XCB_MINER_ENV:-/etc/sysd/miner.env}
SWITCH_ROOT=${XCB_SWITCH_ROOT:-/root/xcb-switch}
BIN=${XCB_BIN:-/usr/local/sbin/sysd}
SSH_USER=${SSH_USER:-ubuntu}
SSH_KEY=${SSH_KEY:-$HOME/.ssh/id_rsa}
WAIT_S=${WAIT_S:-120}
HOSTS_FILE=${XCB_SWITCH_HOSTS:-$HOME/.config/xcb/switch.hosts}
MODE=${1:-}

usage() {
    cat <<'EOF'
Pakai:
  sh coin-switch.sh switch --algo randomy|bloz --pool HOST:PORT --wallet ADDRESS \
      --hosts FILE --canary WORKER [--dry-run]
  sh coin-switch.sh rollback --hosts FILE --stamp STAMP [--only WORKER] [--dry-run]
  sh coin-switch.sh verify-bloz --wallet ADDRESS --workers FILE \
      [--max-age SECONDS] [--sample-interval SECONDS]

Inventory satu baris per host: WORKER|SSH_DESTINATION. Atur ~/.ssh/config untuk
ProxyJump ke dua gateway dan akses micro. Jangan jalankan dengan sudo lokal.
EOF
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
valid_atom() { case $1 in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac; }
valid_pool() { case $1 in ''|*[!a-zA-Z0-9.:-]*) return 1 ;; esac; }
valid_wallet() { case $1 in ''|*[!a-zA-Z0-9]*) return 1 ;; esac; }

remote() {
    action=$1
    algo=
    pool=
    wallet=
    stamp=
    wait_s=120
    case $action in
        switch)
            algo=${2:-}
            pool=${3:-}
            wallet=${4:-}
            stamp=${5:-}
            wait_s=${6:-120}
            ;;
        rollback) stamp=${2:-} ;;
    esac
    case $action in
        preflight)
            [ -f "$CONF" ] || die "config tidak ditemukan: $CONF"
            [ "$(systemctl is-active "$SVC" 2>/dev/null || true)" = active ] || die "$SVC bukan active"
            sudo -n test -x "$BIN" || die 'binary sysd tidak ditemukan'
            version=$(sudo -n "$BIN" --version 2>&1 | head -n 1) || die 'gagal membaca versi binary'
            case $version in *randomy*'bloz'*) ;; *) die "binary tidak membuktikan dukungan randomy dan bloz: $version" ;; esac
            sudo -n test -r "$CONF" || die 'config tidak terbaca'
            pid=$(sudo -n systemctl show -p MainPID --value "$SVC" 2>/dev/null || echo 0)
            count=$(sudo -n ps -eo comm= | awk '$1 == "sysd" || $1 == "xcb" { n++ } END { print n+0 }')
            if [ "$pid" -le 0 ] || [ "$count" -ne 1 ]; then die "miner tidak tunggal (MainPID=$pid count=$count)"; fi
            printf 'PREFLIGHT_OK version=%s pid=%s\n' "$version" "$pid"
            ;;
        switch)
            [ -f "$CONF" ] || die "config tidak ditemukan: $CONF"
            [ "$(systemctl is-active "$SVC" 2>/dev/null || true)" = active ] || die "$SVC bukan active sebelum switch"
            sudo -n test ! -e "$SWITCH_ROOT-$stamp" || die "snapshot sudah ada: $stamp"
            version=$(sudo -n "$BIN" --version 2>&1 | head -n 1) || die 'gagal membaca versi binary'
            case $version in *randomy*'bloz'*) ;; *) die "binary tidak membuktikan dukungan randomy dan bloz: $version" ;; esac
            sudo -n install -d -m 0700 "$SWITCH_ROOT-$stamp" || die 'gagal membuat snapshot'
            sudo -n cp -a "$CONF" "$SWITCH_ROOT-$stamp/miner.env" || die 'gagal backup config'
            state=$(systemctl is-active "$SVC" 2>/dev/null || true)
            printf '%s\n' "$state" | sudo -n tee "$SWITCH_ROOT-$stamp/service.state" >/dev/null || die 'gagal simpan state service'
            sudo -n chmod 0600 "$SWITCH_ROOT-$stamp/service.state" || die 'gagal set permission snapshot'
            if ! sudo -n systemctl stop "$SVC"; then die 'stop service gagal; snapshot tersedia untuk rollback'; fi
            pid=$(sudo -n systemctl show -p MainPID --value "$SVC" 2>/dev/null || echo 0)
            count=$(sudo -n ps -eo comm= | awk '$1 == "sysd" || $1 == "xcb" { n++ } END { print n+0 }')
            if [ "$pid" != 0 ] || [ "$count" -ne 0 ]; then
                sudo -n install -m 0600 "$SWITCH_ROOT-$stamp/miner.env" "$CONF"
                sudo -n systemctl start "$SVC" >/dev/null 2>&1 || true
                die "miner masih hidup (MainPID=$pid count=$count), config lama dipulihkan"
            fi
            if ! tmp=$(sudo -n mktemp "${CONF}.XXXXXX"); then
                sudo -n systemctl start "$SVC" >/dev/null 2>&1 || true
                die 'gagal membuat file sementara; config belum berubah, service dinyalakan lagi'
            fi
            # Ditampung dulu, bukan dialirkan langsung ke tee: tanpa pipefail
            # status pipeline adalah status tee, sehingga awk yang gagal akan
            # tetap menghasilkan config kosong yang lolos.
            target=$(sudo -n awk -v algo="$algo" -v pool="$pool" -v wallet="$wallet" '
                BEGIN { a=p=w=0 }
                /^ALGO=/ { if (!a++) print "ALGO=" algo; next }
                /^POOL=/ { if (!p++) print "POOL=" pool; next }
                /^WALLET=/ { if (!w++) print "WALLET=" wallet; next }
                { print }
                END { if (!a) print "ALGO=" algo; if (!p) print "POOL=" pool; if (!w) print "WALLET=" wallet }
            ' "$CONF") || {
                sudo -n rm -f "$tmp"
                sudo -n systemctl start "$SVC" >/dev/null 2>&1 || true
                die 'gagal menyusun config; config belum berubah, service dinyalakan lagi'
            }
            if [ -z "$target" ] || ! printf '%s\n' "$target" | sudo -n tee "$tmp" >/dev/null; then
                sudo -n rm -f "$tmp"
                sudo -n systemctl start "$SVC" >/dev/null 2>&1 || true
                die 'gagal menulis config; config belum berubah, service dinyalakan lagi'
            fi
            # Sebelum mv, config lama masih utuh; kalau pemasangan gagal,
            # hidupkan lagi miner dengan config lama daripada membiarkannya mati.
            if ! sudo -n chown root:root "$tmp" || ! sudo -n chmod 0600 "$tmp" || ! sudo -n mv -f "$tmp" "$CONF"; then
                sudo -n rm -f "$tmp"
                sudo -n systemctl start "$SVC" >/dev/null 2>&1 || true
                die 'gagal memasang config; config belum berubah, service dinyalakan lagi'
            fi
            if ! sudo -n systemctl start "$SVC"; then
                sudo -n install -m 0600 "$SWITCH_ROOT-$stamp/miner.env" "$CONF"
                sudo -n systemctl start "$SVC" >/dev/null 2>&1 || true
                die "start target gagal; config lama dipulihkan (stamp $stamp)"
            fi
            since=$(date +%s)
            deadline=$((since + wait_s))
            ready=0
            while [ "$(date +%s)" -lt "$deadline" ]; do
                logs=$(sudo -n journalctl -u "$SVC" --since "@$since" --no-pager -o cat 2>/dev/null || true)
                if printf '%s\n' "$logs" | grep -Eqi 'login pool OK|Authorized as|Pool login OK' && printf '%s\n' "$logs" | grep -q 'Dataset siap'; then ready=1; break; fi
                sleep 2
            done
            if [ "$ready" -ne 1 ]; then
                sudo -n systemctl stop "$SVC" >/dev/null 2>&1 || true
                sudo -n install -m 0600 "$SWITCH_ROOT-$stamp/miner.env" "$CONF"
                sudo -n systemctl start "$SVC" >/dev/null 2>&1 || true
                die "target belum siap; config lama dipulihkan (stamp $stamp)"
            fi
            pid=$(sudo -n systemctl show -p MainPID --value "$SVC")
            printf 'SWITCH_OK stamp=%s algo=%s version=%s pid=%s\n' "$stamp" "$algo" "$version" "$pid"
            ;;
        rollback)
            bd=$SWITCH_ROOT-$stamp
            sudo -n test -f "$bd/miner.env" || die "snapshot tidak ditemukan: $bd"
            state=$(sudo -n cat "$bd/service.state") || die 'state service tidak terbaca'
            sudo -n systemctl stop "$SVC" >/dev/null 2>&1 || true
            sudo -n install -m 0600 "$bd/miner.env" "$CONF" || die 'restore config gagal'
            if [ "$state" = active ]; then sudo -n systemctl start "$SVC" || die 'restore service gagal'; fi
            printf 'ROLLBACK_OK stamp=%s state=%s\n' "$stamp" "$state"
            ;;
        *) die "aksi remote tidak dikenal: $action" ;;
    esac
}

if [ "${XCB_SWITCH_REMOTE:-0}" = 1 ]; then
    remote "$@"
    exit
fi

algo=
pool=
wallet=
canary=
stamp=
only=
workers=
dry=0
max_age=1800
sample_interval=60
shift || true
while [ $# -gt 0 ]; do
    case $1 in
        --algo) algo=${2:-}; shift 2 ;;
        --pool) pool=${2:-}; shift 2 ;;
        --wallet) wallet=${2:-}; shift 2 ;;
        --hosts) HOSTS_FILE=${2:-}; shift 2 ;;
        --canary) canary=${2:-}; shift 2 ;;
        --stamp) stamp=${2:-}; shift 2 ;;
        --only) only=${2:-}; shift 2 ;;
        --workers) workers=${2:-}; shift 2 ;;
        --max-age) max_age=${2:-}; shift 2 ;;
        --sample-interval) sample_interval=${2:-}; shift 2 ;;
        --dry-run) dry=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "opsi tidak dikenal: $1" ;;
    esac
done

if [ "$MODE" = verify-bloz ]; then
    valid_wallet "$wallet" || die 'wallet wajib dan hanya boleh alfanumerik'
    if [ -z "$workers" ] || [ ! -r "$workers" ]; then die '--workers FILE wajib'; fi
    command -v curl >/dev/null 2>&1 || die 'curl tidak ditemukan'
    command -v jq >/dev/null 2>&1 || die 'jq tidak ditemukan'
    case $max_age in ''|*[!0-9]*|0) die '--max-age harus integer positif' ;; esac
    case $sample_interval in ''|*[!0-9]*|0) die '--sample-interval harus integer positif' ;; esac
    endpoint="https://pool.rplant.xyz/api/walletEx/blockzero/$wallet"
    first=$(curl -fsS -A 'Mozilla/5.0' --max-time 15 "$endpoint") || die 'gagal mengambil walletEx BLOZ'
    printf '%s\n' "$first" | jq -e '.miners | type == "array"' >/dev/null || die 'respons BLOZ tidak memiliki miners[]'
    sleep "$sample_interval"
    second=$(curl -fsS -A 'Mozilla/5.0' --max-time 15 "$endpoint") || die 'gagal mengambil sampel kedua walletEx BLOZ'
    printf '%s\n' "$second" | jq -e '.miners | type == "array"' >/dev/null || die 'respons BLOZ kedua tidak memiliki miners[]'
    now=$(date +%s)
    failed=0
    while IFS= read -r worker || [ -n "$worker" ]; do
        case $worker in ''|\#*) continue ;; esac
        valid_atom "$worker" || die "nama worker tidak valid: $worker"
        old=$(printf '%s\n' "$first" | jq -r --arg w "$worker" '[.miners[] | select(.name == $w) | (.last_share // 0)] | max // 0') || die 'JSON BLOZ tidak valid'
        latest=$(printf '%s\n' "$second" | jq -r --arg w "$worker" '[.miners[] | select(.name == $w) | (.last_share // 0)] | max // 0') || die 'JSON BLOZ tidak valid'
        case $old:$latest in *[!0-9:]* ) die "last_share tidak valid untuk $worker" ;; esac
        if [ "$latest" -eq 0 ]; then printf '%s MISSING_OR_NO_SHARE\n' "$worker"; failed=1
        elif [ "$latest" -le "$old" ]; then printf '%s NO_NEW_SHARE\n' "$worker"; failed=1
        else
            age=$((now - latest))
            if [ "$age" -lt 0 ]; then printf '%s INVALID_FUTURE_TIMESTAMP\n' "$worker"; failed=1
            elif [ "$age" -le "$max_age" ]; then printf '%s SHARE_ADVANCED age=%ss\n' "$worker" "$age"
            else printf '%s STALE age=%ss\n' "$worker" "$age"; failed=1
            fi
        fi
    done < "$workers"
    exit "$failed"
fi

[ "$MODE" = switch ] || [ "$MODE" = rollback ] || { usage; exit 2; }
[ -r "$HOSTS_FILE" ] || die "inventory tidak dapat dibaca: $HOSTS_FILE"
command -v ssh >/dev/null 2>&1 || die 'ssh tidak ditemukan'
count=0
names=' '
while IFS='|' read -r name dest extra || [ -n "$name$dest$extra" ]; do
    case $name in ''|\#*) continue ;; esac
    valid_atom "$name" || die "nama worker inventory invalid: $name"
    case $dest in ''|-*|*[!a-zA-Z0-9_.:@-]*) die "destination SSH invalid: $dest" ;; esac
    [ -z "$extra" ] || die "field inventory berlebih: $name"
    case $names in *"$name "*) die "worker duplikat: $name" ;; esac
    names="$names$name "
    count=$((count + 1))
done < "$HOSTS_FILE"
[ "$count" -eq 11 ] || die "inventory harus berisi tepat 11 host (ditemukan $count)"
case $names in *'fl '*) ;; *) die 'inventory harus mencakup fl' ;; esac
case $names in *'micro '*) ;; *) die 'inventory harus mencakup micro' ;; esac

if [ "$MODE" = switch ]; then
    case $algo in randomy|bloz) ;; *) die '--algo wajib randomy atau bloz' ;; esac
    valid_pool "$pool" || die '--pool tidak valid'
    valid_wallet "$wallet" || die '--wallet tidak valid'
    valid_atom "$canary" || die '--canary wajib'
    case $names in *"$canary "*) ;; *) die "canary tidak ada di inventory: $canary" ;; esac
    stamp=${stamp:-$(date -u +%Y%m%d-%H%M%S)}
    valid_atom "$stamp" || die 'stamp tidak valid'
    case $WAIT_S in ''|*[!0-9]*|0) die 'WAIT_S harus integer positif' ;; esac
    printf 'Target algo=%s pool=%s wallet=%s canary=%s stamp=%s hosts=%s\n' "$algo" "$pool" "$wallet" "$canary" "$stamp" "$count"
    [ "$dry" -eq 0 ] || { printf 'DRY-RUN: tidak ada koneksi atau perubahan host.\n'; exit 0; }
    while IFS='|' read -r name dest; do
        case $name in ''|\#*) continue ;; esac
        printf 'Preflight %s ... ' "$name"
        output=$(ssh -o BatchMode=yes -o ConnectTimeout=8 -i "$SSH_KEY" "$SSH_USER@$dest" "sudo -n env XCB_SWITCH_REMOTE=1 sh -s -- preflight" < "$0" 2>&1) || { printf '%s\n' "$output"; die "preflight gagal pada $name; tidak ada host diubah"; }
        printf '%s\n' "$output"
    done < "$HOSTS_FILE"
    switch_host() {
        host_name=$1 host_dest=$2
        printf 'Switch %s ...\n' "$host_name"
        ssh -o BatchMode=yes -o ConnectTimeout=8 -i "$SSH_KEY" "$SSH_USER@$host_dest" \
            "sudo -n env XCB_SWITCH_REMOTE=1 sh -s -- switch '$algo' '$pool' '$wallet' '$stamp' '$WAIT_S'" < "$0" || die "switch gagal pada $host_name; rollout dihentikan"
    }
    canary_dest=
    while IFS='|' read -r name dest; do [ "$name" = "$canary" ] && canary_dest=$dest; done < "$HOSTS_FILE"
    switch_host "$canary" "$canary_dest"
    printf 'Verifikasi pool-side canary %s sebelum lanjut. Ketik CONTINUE: ' "$canary"
    IFS= read -r answer || exit 1
    [ "$answer" = CONTINUE ] || die 'rollout dihentikan setelah canary'
    while IFS='|' read -r name dest; do
        case $name in ''|\#*) continue ;; esac
        [ "$name" = "$canary" ] && continue
        switch_host "$name" "$dest"
    done < "$HOSTS_FILE"
else
    valid_atom "$stamp" || die '--stamp wajib'
    [ "$dry" -eq 0 ] || { printf 'DRY-RUN rollback stamp=%s hosts=%s only=%s\n' "$stamp" "$count" "${only:-all}"; exit 0; }
    while IFS='|' read -r name dest; do
        case $name in ''|\#*) continue ;; esac
        [ -z "$only" ] || [ "$name" = "$only" ] || continue
        printf 'Rollback %s ...\n' "$name"
        ssh -o BatchMode=yes -o ConnectTimeout=8 -i "$SSH_KEY" "$SSH_USER@$dest" \
            "sudo -n env XCB_SWITCH_REMOTE=1 sh -s -- rollback '$stamp'" < "$0" || die "rollback gagal pada $name"
    done < "$HOSTS_FILE"
fi
