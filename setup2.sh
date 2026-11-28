#!/usr/bin/env bash
# setup2.sh — pasang miner permanen di SATU VPS dari hasil build setup.sh.
#
#   ./setup.sh                                  # build + selftest
#   sudo ./setup2.sh --wallet <alamat> [opsi]   # stage -> install -> verifikasi
#
# Yang dilakukan, semuanya di host ini (tanpa SSH ke mesin lain):
#   1. stage artefak 4 file: xcb, libsyscache.so, syscached.service, VERSION,
#      plus SHA256SUMS dan install.sh di direktori sementara
#   2. jalankan ops/fleet/install.sh dari direktori stage:
#      /usr/local/sbin/sysd + libsyscache.so, /etc/sysd/miner.env (0600),
#      sysctl hugepages persisten, unit syscached (enabled = auto-start saat
#      boot), hidepid /proc
#   3. verifikasi journal: service active, satu proses, config 0600, lalu
#      tunggu 'Dataset siap', login pool, dan baris hashrate
#
# Skrip ini TIDAK membangun ulang. Kalau build/ belum ada, jalankan ./setup.sh.
set -euo pipefail
cd "$(dirname "$0")"

RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[0;33m'; CYAN=$'\033[0;36m'; NC=$'\033[0m'
info() { printf '%s[setup2]%s %s\n' "$CYAN" "$NC" "$*"; }
ok()   { printf '  %s[ ok ]%s %s\n' "$GREEN" "$NC" "$*"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$RED" "$NC" "$*"; FAILED=1; }
warn() { printf '  %s[warn]%s %s\n' "$YELLOW" "$NC" "$*"; }
die()  { printf '%s[setup2] ERROR:%s %s\n' "$RED" "$NC" "$*" >&2; exit 1; }

FAILED=0
WALLET=""
WORKER=""
ALGO=""
POOL=""
THREADS=""
FORCE=0
DRY=0
NO_HUGE=0
VACUUM=0
WAIT=180

usage() {
    cat <<'EOF'
Usage: sudo ./setup2.sh --wallet ADDR [opsi]

  --wallet ADDR       alamat reward (wajib untuk instalasi baru)
  --worker NAMA       nama worker (default: hostname)
  --algo ALGO         randomy | conn | bloz | zcd (default: conn)
  --pool HOST:PORT    pool (default per algo; randomy wajib ditulis,
                      mis. --algo randomy --pool sg.catchthatrabbit.com:8008)
  --threads N         jumlah thread (default: nproc)
  --force             timpa /etc/sysd/miner.env yang sudah ada
  --no-hugepages      jangan tulis sysctl hugepages
  --vacuum-journal    hapus riwayat journald (SEMUA log di host)
  --wait DETIK        batas tunggu verifikasi journal (default 180)
  --dry-run           cetak rencana, tidak mengubah apa pun
  -h, --help          tampilkan bantuan ini

Alur dari clone baru: ./setup.sh lalu sudo ./setup2.sh ...
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --wallet)    [ $# -ge 2 ] || die "--wallet butuh nilai"; WALLET="$2"; shift 2 ;;
        --worker)    [ $# -ge 2 ] || die "--worker butuh nilai"; WORKER="$2"; shift 2 ;;
        --algo)      [ $# -ge 2 ] || die "--algo butuh nilai"; ALGO="$2"; shift 2 ;;
        --pool)      [ $# -ge 2 ] || die "--pool butuh nilai"; POOL="$2"; shift 2 ;;
        --threads)   [ $# -ge 2 ] || die "--threads butuh nilai"; THREADS="$2"; shift 2 ;;
        --wait)      [ $# -ge 2 ] || die "--wait butuh nilai"; WAIT="$2"; shift 2 ;;
        --force)     FORCE=1; shift ;;
        --no-hugepages) NO_HUGE=1; shift ;;
        --vacuum-journal) VACUUM=1; shift ;;
        --dry-run)   DRY=1; shift ;;
        -h|--help)   usage; exit 0 ;;
        *)           die "opsi tidak dikenal: $1 (lihat --help)" ;;
    esac
done

case "$WAIT" in
    ''|*[!0-9]*) die "--wait harus bilangan bulat detik" ;;
esac

if [ "$DRY" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    die "jalankan sebagai root: sudo $0 --wallet <alamat> ..."
fi

[ "$(uname -s)" = "Linux" ] || die "skrip ini hanya untuk Linux"
[ "$(uname -m)" = "x86_64" ] || die "binary hanya tersedia untuk x86_64"

# install.sh memasang unit systemd; container (init bukan systemd) akan gagal
# di tengah jalan setelah config sudah ditulis. /run/systemd/system adalah
# penanda sd_booted() dan tetap terbaca walau hidepid=2 menyembunyikan PID 1
# dari user non-root.
[ -d /run/systemd/system ] || die "systemd tidak berjalan sebagai init — setup2.sh hanya untuk VPS systemd, bukan container"

[ -x build/xcb ] || die "build/xcb tidak ada — jalankan ./setup.sh dulu"
[ -f build/libsyscache.so ] || die "build/libsyscache.so tidak ada — jalankan ./setup.sh dulu"
[ -f ops/systemd/syscached.service ] || die "ops/systemd/syscached.service tidak ada (clone tidak lengkap?)"
[ -f ops/fleet/install.sh ] || die "ops/fleet/install.sh tidak ada (clone tidak lengkap?)"

info "algo=${ALGO:-conn (default)} pool=${POOL:-default per algo} worker=${WORKER:-hostname} threads=${THREADS:-nproc}"

# Satu miner per host: kalau ada proses sysd/xcb yang bukan anak unit
# syscached, hentikan dulu. Dua instance membagi hashrate dan membakar CPU.
if [ "$DRY" -eq 0 ]; then
    MPID=$(systemctl show -p MainPID --value syscached 2>/dev/null || true)
    MPID=${MPID:-0}
    NPROC=$(ps -eo comm= | awk '$1 == "sysd" || $1 == "xcb" { n++ } END { print n + 0 }')
    NPROC=${NPROC:-0}
    if [ "$NPROC" -gt 1 ] || { [ "$NPROC" -eq 1 ] && [ "$MPID" -eq 0 ]; }; then
        die "ada ${NPROC} proses miner di luar unit syscached — hentikan dulu (sudo systemctl stop syscached; sudo pkill -9 -x sysd) lalu ulangi"
    fi
fi

# --- 1. Stage artefak -------------------------------------------------------
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/xcb-setup2.XXXXXX")
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT INT TERM

info "stage artefak: $STAGE"
install -m 0755 build/xcb "$STAGE/xcb"
install -m 0644 build/libsyscache.so "$STAGE/libsyscache.so"
install -m 0644 ops/systemd/syscached.service "$STAGE/syscached.service"
install -m 0755 ops/fleet/install.sh "$STAGE/install.sh"
./build/xcb --version > "$STAGE/VERSION"

# Hash diambil dari build/ SEBELUM disalin; salinan di stage diverifikasi
# terhadap hash itu. Ini integritas salinan, bukan provenance rilis.
SHA_XCB=$(sha256sum build/xcb | awk '{print $1}')
SHA_LIB=$(sha256sum build/libsyscache.so | awk '{print $1}')
SHA_VER=$(sha256sum "$STAGE/VERSION" | awk '{print $1}')
{
    printf '%s  xcb\n' "$SHA_XCB"
    printf '%s  libsyscache.so\n' "$SHA_LIB"
    printf '%s  VERSION\n' "$SHA_VER"
} > "$STAGE/SHA256SUMS"
( cd "$STAGE" && sha256sum -c SHA256SUMS >/dev/null ) || die "salinan artefak tidak cocok dengan SHA256SUMS"
info "artefak: $(head -n 1 "$STAGE/VERSION") (sha256 xcb ${SHA_XCB})"

# --- 2. install.sh dari direktori stage ------------------------------------
ARGS=()
if [ -n "$ALGO" ];    then ARGS+=(--algo "$ALGO"); fi
if [ -n "$WALLET" ];  then ARGS+=(--wallet "$WALLET"); fi
if [ -n "$WORKER" ];  then ARGS+=(--worker "$WORKER"); fi
if [ -n "$POOL" ];    then ARGS+=(--pool "$POOL"); fi
if [ -n "$THREADS" ]; then ARGS+=(--threads "$THREADS"); fi
if [ "$FORCE" -eq 1 ];   then ARGS+=(--force); fi
if [ "$NO_HUGE" -eq 1 ]; then ARGS+=(--no-hugepages); fi
if [ "$VACUUM" -eq 1 ];  then ARGS+=(--vacuum-journal); fi
if [ "$DRY" -eq 1 ];     then ARGS+=(--dry-run); fi

START=$(date +%s)
info "menjalankan install.sh..."
"$STAGE/install.sh" "${ARGS[@]}"

if [ "$DRY" -eq 1 ]; then
    info "dry-run selesai — verifikasi journal dilewati"
    exit 0
fi

# --- 3. Verifikasi journal --------------------------------------------------
SVC=syscached
info "verifikasi (tunggu sampai ${WAIT} detik)..."
READY=0
LOGIN=0
HR=0
J=""
while :; do
    J=$(journalctl -u "$SVC" --since "@$START" --no-pager -o cat 2>/dev/null || true)
    if printf '%s\n' "$J" | grep -q 'Dataset siap'; then READY=1; fi
    if printf '%s\n' "$J" | grep -qE 'Authorized as|Pool login OK'; then LOGIN=1; fi
    if printf '%s\n' "$J" | grep -qE 'HR .*H/s'; then HR=1; fi
    if [ "$READY" -eq 1 ] && [ "$LOGIN" -eq 1 ] && [ "$HR" -eq 1 ]; then break; fi
    if [ "$(date +%s)" -ge "$((START + WAIT))" ]; then break; fi
    sleep 5
done

ACTIVE=$(systemctl is-active "$SVC" 2>/dev/null || true)
if [ "$ACTIVE" = "active" ]; then
    ok "service $SVC: active"
else
    bad "service $SVC: ${ACTIVE:-tidak dikenal}"
fi

MPID=$(systemctl show -p MainPID --value "$SVC" 2>/dev/null || true)
MPID=${MPID:-0}
if [ "$MPID" -gt 0 ]; then
    COMM=$(ps -o comm= -p "$MPID" 2>/dev/null | tr -d ' ' || true)
    if [ "$COMM" = "sysd" ]; then
        ok "MainPID $MPID comm=sysd"
    else
        bad "MainPID $MPID comm=${COMM:-?} (harus sysd)"
    fi
else
    bad "MainPID 0 — service tidak menjalankan proses"
fi

NPROC=$(ps -eo comm= | awk '$1 == "sysd" || $1 == "xcb" { n++ } END { print n + 0 }')
NPROC=${NPROC:-0}
if [ "$NPROC" -eq 1 ]; then
    ok "satu proses miner (tidak double)"
else
    bad "proses miner: ${NPROC} (harus 1)"
fi

if [ -f /etc/sysd/miner.env ]; then
    MODE=$(stat -c %a /etc/sysd/miner.env)
    if [ "$MODE" = "600" ]; then
        ok "config /etc/sysd/miner.env mode 600"
    else
        bad "config mode $MODE (harus 600)"
    fi
    if grep -qE '^(WALLET=(ISI_WALLET_CONN)?|WORKER=(CHANGE_ME)?)$' /etc/sysd/miner.env; then
        bad "config masih kosong/placeholder"
    else
        ok "config terisi"
    fi
else
    bad "/etc/sysd/miner.env tidak ada"
fi

EN=$(systemctl is-enabled "$SVC" 2>/dev/null || true)
if [ "$EN" = "enabled" ]; then
    ok "unit enabled (auto-start saat boot)"
else
    bad "unit is-enabled: ${EN:-tidak}"
fi

HT=$(awk '/^HugePages_Total:/ {print $2}' /proc/meminfo)
HT=${HT:-0}
HF=$(awk '/^HugePages_Free:/ {print $2}' /proc/meminfo)
HF=${HF:-0}
if [ "$HT" -ge 1200 ]; then
    ok "hugepages: $HT total / $HF free"
else
    warn "hugepages: $HT total (<1200; dataset akan pakai halaman biasa)"
fi

if [ "$READY" -eq 1 ]; then
    ok "journal: dataset RandomX siap"
else
    bad "journal: 'Dataset siap' tidak muncul dalam ${WAIT}s"
fi
if [ "$LOGIN" -eq 1 ]; then
    ok "journal: login pool diterima"
else
    bad "journal: login pool tidak terlihat"
fi
if [ "$HR" -eq 1 ]; then
    ok "journal: hashrate berjalan"
else
    bad "journal: belum ada baris hashrate"
fi

STATS=$(printf '%s\n' "$J" | grep -E 'HR .*H/s' | tail -n 1 || true)
if [ -n "$STATS" ]; then
    info "  $STATS"
fi

if [ "$FAILED" -ne 0 ]; then
    printf '\n--- journal %s terakhir ---\n' "$SVC"
    printf '%s\n' "$J" | tail -n 20
    printf '\n'
    if printf '%s\n' "$J" | grep -q 'Invalid address'; then
        warn "pool menolak 'Invalid address': build main mengirim wallet.worker"
        warn "sebagai params[0]. Checkout fix/catchthatrabbit-login-params lalu"
        warn "./setup.sh --clean, atau pakai pool lain."
    fi
    info "cek manual: systemctl status $SVC --no-pager; journalctl -u $SVC -n 50"
    exit 1
fi

info "selesai — miner permanen aktif"
printf '  binary   : /usr/local/sbin/sysd\n'
printf '  config   : /etc/sysd/miner.env\n'
printf '  unit     : %s (enabled, restart otomatis)\n' "$SVC"
printf '  status   : systemctl status %s --no-pager\n' "$SVC"
printf '  log      : journalctl -u %s -f\n' "$SVC"
printf '  bukti share di pool: ops/fleet/pool-workers.sh -w <wallet> (dari mesin lain)\n'
