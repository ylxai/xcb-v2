#!/usr/bin/env bash
# setup2.sh — pasang miner permanen di SATU VPS dari hasil build setup.sh.
#
#   ./setup.sh                                  # build + selftest
#   sudo ./setup2.sh --wallet <alamat> [opsi]   # stage -> install -> verifikasi
#
# Yang dilakukan, semuanya di host ini (tanpa SSH ke mesin lain):
#   1. stage artefak 6 file: xcb, libsyscache.so, syscached.service, VERSION,
#      install.sh, apply.sh, plus SHA256SUMS (manifest full-payload) di
#      direktori sementara
#   2. jalankan ops/fleet/install.sh dari direktori stage:
#      /usr/local/sbin/sysd + libsyscache.so, /etc/sysd/miner.env (0600),
#      sysctl hugepages persisten, unit syscached (enabled = auto-start saat
#      boot), hidepid /proc, tool rollback /usr/local/sbin/sysd-apply
#   3. verifikasi journal: service active, satu proses, config 0600, lalu
#      tunggu 'Dataset siap', login pool, dan baris hashrate
#
# Skrip ini TIDAK membangun ulang. Kalau build/ belum ada, jalankan ./setup.sh.
set -euo pipefail
# Path relatif (mis. --wallet-file) harus diukur dari direktori PEMANGGIL —
# simpan sebelum pindah ke direktori skrip.
CALLER_PWD=$PWD
cd "$(dirname "$0")"

RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[0;33m'; CYAN=$'\033[0;36m'; NC=$'\033[0m'
info() { printf '%s[setup2]%s %s\n' "$CYAN" "$NC" "$*"; }
ok()   { printf '  %s[ ok ]%s %s\n' "$GREEN" "$NC" "$*"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$RED" "$NC" "$*"; FAILED=1; }
warn() { printf '  %s[warn]%s %s\n' "$YELLOW" "$NC" "$*"; }
die()  { printf '%s[setup2] ERROR:%s %s\n' "$RED" "$NC" "$*" >&2; exit 1; }

FAILED=0
WALLET=""
WALLET_FILE=""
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

  --wallet ADDR       alamat reward (wajib untuk instalasi baru); TAMPIL di ps
                      sampai setup2 keluar — lebih aman --wallet-file
  --wallet-file FILE  baca alamat reward dari baris pertama FILE (0600);
                      dipakai wizard supaya wallet tidak tampil di ps
  --worker NAMA       nama worker (default: hostname)
  --algo ALGO         randomy | conn | bloz | zcd | zmr (default: conn)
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
        --wallet-file) [ $# -ge 2 ] || die "--wallet-file butuh nilai"; WALLET_FILE="$2"; shift 2 ;;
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
# 08/018 ditafsirkan bash sebagai oktal di $(( )) dan menggagalkan aritmetika.
WAIT=$((10#$WAIT))

# Nilai ini ditulis install.sh ke /etc/sysd/miner.env lewat heredoc; baris baru
# di dalamnya akan menyisipkan variabel environment ke unit root. Tolak semua
# karakter kontrol sebelum diteruskan.
check_value() {
    case "$2" in
        *[[:cntrl:]]*) die "$1 mengandung karakter kontrol" ;;
    esac
}
if [ -n "$WALLET_FILE" ]; then
    [ -n "$WALLET" ] && die "--wallet dan --wallet-file tidak boleh keduanya"
    case "$WALLET_FILE" in
        /*) ;;
        *) WALLET_FILE="${CALLER_PWD}/${WALLET_FILE}" ;;
    esac
    [ -f "$WALLET_FILE" ] || die "wallet file tidak ada: $WALLET_FILE"
    _wf_mode=$(stat -c %a -- "$WALLET_FILE" 2>/dev/null || echo 777)
    case "$_wf_mode" in
        600|400) ;;
        *) warn "wallet file mode ${_wf_mode} (seharusnya 0600 — bisa dibaca user lain)" ;;
    esac
    WALLET=$(head -n 1 -- "$WALLET_FILE")
    [ -n "$WALLET" ] || die "wallet file kosong: $WALLET_FILE"
elif [ -n "$WALLET" ]; then
    warn "--wallet di argv terlihat di ps untuk semua user sampai setup2 keluar"
    warn "(sebelum hidepid aktif) — sarankan --wallet-file untuk pemakaian berikutnya"
fi
check_value --wallet "$WALLET"
check_value --worker "$WORKER"
check_value --algo "$ALGO"
check_value --pool "$POOL"
check_value --threads "$THREADS"

if [ "$DRY" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    die "jalankan sebagai root: sudo $0 --wallet <alamat> ..."
fi

# Dua instalasi bersamaan bisa sama-sama lolos preflight lalu saling menimpa
# binary/unit di tengah jalan. Satu kunci untuk seluruh host.
if [ "$DRY" -eq 0 ] && command -v flock >/dev/null 2>&1; then
    exec 9>/run/setup2.lock
    flock -n 9 || die "setup2.sh lain sedang berjalan (lock /run/setup2.lock)"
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
[ -f ops/fleet/apply.sh ] || die "ops/fleet/apply.sh tidak ada (clone tidak lengkap?)"

# install.sh hanya menulis /etc/sysd/miner.env bila --wallet diberikan, dan
# lebih dulu memigrasikan /etc/xcb/miner.env lama ke path baru. Tanpa --wallet,
# --algo/--pool/--worker/--threads diam-diam diabaikan pada host yang sudah
# punya config (baru maupun legacy) — lebih baik berhenti daripada menjalankan
# config lama.
if { [ -f /etc/sysd/miner.env ] || [ -f /etc/xcb/miner.env ]; } &&
   [ -z "$WALLET" ] && [ -n "$ALGO$POOL$WORKER$THREADS" ]; then
    die "config miner sudah ada (/etc/sysd/miner.env atau /etc/xcb/miner.env); --algo/--pool/--worker/--threads hanya ditulis ulang dengan --wallet <alamat> --force"
fi

info "algo=${ALGO:-conn (default)} pool=${POOL:-default per algo} worker=${WORKER:-hostname} threads=${THREADS:-nproc}"

# Satu miner per host: prosesnya harus tepat satu dan harus anak unit
# syscached. Proses sysd/xcb lain (orphan, unit lain) membagi hashrate.
MPID_PRE=0
if [ "$DRY" -eq 0 ]; then
    MPID=$(systemctl show -p MainPID --value syscached 2>/dev/null || true)
    MPID=${MPID:-0}
    MPID_PRE=$MPID
    # Pola diperluas: cpuminer/minerd/xmrig lolos deteksi lama (comm selain
    # sysd/xcb) dan tetap membagi hashrate kalau dibiarkan jalan.
    MINER_PIDS=$(ps -eo pid=,comm= | awk '$2 ~ /^(sysd|xcb|cpuminer|minerd|xmrig)$/ { print $1 }')
    NPROC=$(printf '%s\n' "$MINER_PIDS" | awk 'NF { n++ } END { print n + 0 }')
    if [ "$NPROC" -gt 1 ]; then
        die "ada ${NPROC} proses miner (pid: ${MINER_PIDS}) — hentikan dulu (sudo systemctl stop syscached; sudo pkill -9 -x sysd) lalu ulangi"
    fi
    if [ "$NPROC" -eq 1 ] && [ "$MINER_PIDS" != "$MPID" ]; then
        die "proses miner PID ${MINER_PIDS} bukan anak unit syscached (MainPID ${MPID}) — hentikan dulu lalu ulangi"
    fi
fi

# --- 1. Stage artefak -------------------------------------------------------
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/xcb-setup2.XXXXXX")
INSTALL_PID=""
PENDING_SIGNAL=""
cleanup() { rm -rf "$STAGE"; }
# Handler hanya mencatat sinyal. Penghentian installer dilakukan di alur utama
# karena antara fork installer dan pencatatan $! ada jendela di mana handler
# belum punya PID untuk dihentikan.
on_signal() { PENDING_SIGNAL=$1; }

stop_install() {
    sig=$1
    # Abaikan sinyal berikutnya supaya cleanup tidak terpotong di tengah.
    trap '' INT TERM
    # Hanya kirim TERM kalau PID itu masih anak skrip ini: setelah wait
    # me-reap installer, PID bisa dipakai proses lain.
    if [ -n "$INSTALL_PID" ] &&
        [ "$(ps -o ppid= -p "$INSTALL_PID" 2>/dev/null | tr -d ' ')" = "$$" ]; then
        kill -TERM "$INSTALL_PID" 2>/dev/null || true
        wait "$INSTALL_PID" 2>/dev/null || true
    fi
    INSTALL_PID=""
    trap - EXIT
    cleanup
    exit "$sig"
}
trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

info "stage artefak: $STAGE"
install -m 0755 build/xcb "$STAGE/xcb"
install -m 0644 build/libsyscache.so "$STAGE/libsyscache.so"
install -m 0644 ops/systemd/syscached.service "$STAGE/syscached.service"
install -m 0755 ops/fleet/install.sh "$STAGE/install.sh"
install -m 0755 ops/fleet/apply.sh "$STAGE/apply.sh"
./build/xcb --version > "$STAGE/VERSION"

# Hash diambil dari sumber SEBELUM disalin; salinan di stage diverifikasi
# terhadap hash itu. Ini integritas salinan, bukan provenance rilis.
# Manifest FULL-PAYLOAD: semua 6 file staged ikut, termasuk install.sh dan
# apply.sh yang nanti dieksekusi sebagai root.
SHA_XCB=$(sha256sum build/xcb | awk '{print $1}')
SHA_LIB=$(sha256sum build/libsyscache.so | awk '{print $1}')
SHA_VER=$(sha256sum "$STAGE/VERSION" | awk '{print $1}')
SHA_SVC=$(sha256sum ops/systemd/syscached.service | awk '{print $1}')
SHA_INST=$(sha256sum ops/fleet/install.sh | awk '{print $1}')
SHA_APPL=$(sha256sum ops/fleet/apply.sh | awk '{print $1}')
{
    printf '%s  xcb\n' "$SHA_XCB"
    printf '%s  libsyscache.so\n' "$SHA_LIB"
    printf '%s  VERSION\n' "$SHA_VER"
    printf '%s  syscached.service\n' "$SHA_SVC"
    printf '%s  install.sh\n' "$SHA_INST"
    printf '%s  apply.sh\n' "$SHA_APPL"
} > "$STAGE/SHA256SUMS"
( cd "$STAGE" && sha256sum -c SHA256SUMS >/dev/null ) || die "salinan artefak tidak cocok dengan SHA256SUMS"
info "artefak: $(head -n 1 "$STAGE/VERSION") (sha256 xcb ${SHA_XCB})"

# Ekspektasi hugepages diambil dari SATU sumber aturan (install.sh
# --print-hugepages) DAN dihitung SEBELUM instalasi mengalokasikan halaman —
# query yang sama setelah alokasi bisa melihat RAM bebas lebih kecil dan
# menurunkan tier, sehingga verifikasi menuntut angka yang salah. Algo
# efektif: saat upgrade tanpa --wallet, config dipertahankan dan ALGO-nya
# yang berjalan — bukan default conn.
EFF_ALGO=${ALGO:-conn}
if [ -z "$WALLET" ] && [ -f /etc/sysd/miner.env ]; then
    _cfg_algo=$(sed -n 's/^[[:space:]]*ALGO[[:space:]]*=[[:space:]]*\([^[:space:]#]*\).*/\1/p' /etc/sysd/miner.env | tail -n 1)
    case "$_cfg_algo" in
        randomy|conn|bloz|zcd|zmr) EFF_ALGO=$_cfg_algo ;;
    esac
fi
EXP_HP=$(sh "$STAGE/install.sh" --print-hugepages --algo "$EFF_ALGO" 2>/dev/null | sed -n 's/^pages=\([0-9]*\).*/\1/p')
EXP_HP=${EXP_HP:-0}

# --- 2. install.sh dari direktori stage ------------------------------------
ARGS=()
if [ -n "$ALGO" ];    then ARGS+=(--algo "$ALGO"); fi
if [ -n "$WALLET" ]; then
    # Wallet jangan lewat argv install.sh (terlihat di ps untuk semua user
    # sebelum hidepid aktif) — tulis ke file 0600 di stage dan lewatkan
    # lewat --wallet-file. File ikut terhapus bersama STAGE (trap cleanup).
    WALLET_TMP="${STAGE}/wallet.tmp"
    ( umask 077; printf '%s\n' "$WALLET" > "$WALLET_TMP" )
    ARGS+=(--wallet-file "$WALLET_TMP")
fi
if [ -n "$WORKER" ];  then ARGS+=(--worker "$WORKER"); fi
if [ -n "$POOL" ];    then ARGS+=(--pool "$POOL"); fi
if [ -n "$THREADS" ]; then ARGS+=(--threads "$THREADS"); fi
if [ "$FORCE" -eq 1 ];   then ARGS+=(--force); fi
if [ "$NO_HUGE" -eq 1 ]; then ARGS+=(--no-hugepages); fi
if [ "$VACUUM" -eq 1 ];  then ARGS+=(--vacuum-journal); fi
if [ "$DRY" -eq 1 ];     then ARGS+=(--dry-run); fi

START=$(date +%s)
info "menjalankan install.sh..."
# Dijalankan di background lalu di-wait supaya sinyal bisa diteruskan ke
# installer; sebagai foreground command, bash baru menjalankan trap setelah
# installer selesai — persis keadaan yang membuat SIGTERM tertelan.
if [ -n "$PENDING_SIGNAL" ]; then stop_install "$PENDING_SIGNAL"; fi
"$STAGE/install.sh" "${ARGS[@]}" &
INSTALL_PID=$!
if [ -n "$PENDING_SIGNAL" ]; then stop_install "$PENDING_SIGNAL"; fi
INSTALL_RC=0
wait "$INSTALL_PID" || INSTALL_RC=$?
if [ -n "$PENDING_SIGNAL" ]; then stop_install "$PENDING_SIGNAL"; fi
INSTALL_PID=""
if [ "$INSTALL_RC" -ne 0 ]; then exit "$INSTALL_RC"; fi

if [ "$DRY" -eq 1 ]; then
    info "dry-run selesai — verifikasi journal dilewati"
    exit 0
fi

# --- 3. Verifikasi journal --------------------------------------------------
SVC=syscached
MPID=$(systemctl show -p MainPID --value "$SVC" 2>/dev/null || true)
MPID=${MPID:-0}
# PID tidak mungkin dipakai ulang setelah restart: kalau masih sama dengan
# sebelum install, install.sh tidak benar-benar me-restart service dan
# marker journal yang terbaca berasal dari proses lama.
if [ "$MPID_PRE" -gt 0 ] && [ "$MPID" = "$MPID_PRE" ]; then
    bad "MainPID masih $MPID setelah install — service tidak restart"
fi
# Batas tunggu dihitung setelah install selesai, supaya waktu build/instalasi
# tidak memakan jatah verifikasi.
DEADLINE=$(( $(date +%s) + WAIT ))

# --vacuum-journal menghapus riwayat di akhir install.sh; marker startup ikut
# hilang, jadi verifikasi journal dilewati dan dilaporkan sebagai warn.
SKIP_JOURNAL=0
if [ "$VACUUM" -eq 1 ]; then
    SKIP_JOURNAL=1
    warn "--vacuum-journal aktif: marker journal tidak bisa diverifikasi"
fi

info "verifikasi (tunggu sampai ${WAIT} detik)..."
READY=0
LOGIN=0
HR=0
J=""
if [ "$SKIP_JOURNAL" -eq 0 ] && [ "$MPID" -gt 0 ]; then
    while :; do
        # _PID membatasi ke proses hasil restart install.sh; log proses lama
        # yang masih ada di journal tidak boleh dihitung sebagai bukti baru.
        J=$(journalctl -u "$SVC" _PID="$MPID" --since "@$START" --no-pager -o cat 2>/dev/null || true)
        if printf '%s\n' "$J" | grep -q 'Dataset siap'; then READY=1; fi
        # Tiga varian pesan sukses: "Authorized as" (StratumClient),
        # "Pool login OK" (conn), dan "login pool OK" (bloz/zcd).
        if printf '%s\n' "$J" | grep -qiE 'authorized as|pool login ok|login pool ok'; then LOGIN=1; fi
        # "HR 0 H/s" belum berarti hashing berjalan; minta nilai > 0.
        if printf '%s\n' "$J" | awk '{ for (i = 1; i < NF; i++) if ($i == "HR" && $(i + 1) + 0 > 0) { f = 1; exit } } END { exit !f }'; then
            HR=1
        fi
        if [ "$READY" -eq 1 ] && [ "$LOGIN" -eq 1 ] && [ "$HR" -eq 1 ]; then break; fi
        if [ "$(date +%s)" -ge "$DEADLINE" ]; then break; fi
        sleep 5
    done
fi

ACTIVE=$(systemctl is-active "$SVC" 2>/dev/null || true)
if [ "$ACTIVE" = "active" ]; then
    ok "service $SVC: active"
else
    bad "service $SVC: ${ACTIVE:-tidak dikenal}"
fi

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

MINER_PIDS=$(ps -eo pid=,comm= | awk '$2 ~ /^(sysd|xcb|cpuminer|minerd|xmrig)$/ { print $1 }')
NPROC=$(printf '%s\n' "$MINER_PIDS" | awk 'NF { n++ } END { print n + 0 }')
if [ "$NPROC" -eq 1 ] && [ "$MINER_PIDS" = "$MPID" ]; then
    ok "satu proses miner = MainPID unit"
else
    bad "proses miner: ${NPROC} (pid ${MINER_PIDS:-?}), MainPID ${MPID}"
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

# install.sh memakai `|| true` untuk unit hidepid, jadi kegagalannya tidak
# terlihat di sana; laporkan di sini sebagai peringatan (bukan kegagalan miner).
if awk '$2 == "/proc" && /hidepid=/ { f = 1 } END { exit !f }' /proc/mounts; then
    ok "hidepid aktif di /proc"
else
    warn "hidepid tidak aktif di /proc (unit sysd-proc-hidepid gagal?)"
fi

HT=$(awk '/^HugePages_Total:/ {print $2}' /proc/meminfo)
HT=${HT:-0}
HF=$(awk '/^HugePages_Free:/ {print $2}' /proc/meminfo)
HF=${HF:-0}
# EXP_HP dihitung SEBELUM instalasi (lihat atas) — jangan query ulang di sini.
if [ "$NO_HUGE" -eq 1 ] || [ "$EXP_HP" -eq 0 ]; then
    info "hugepages: tidak diharapkan (sizing ${EXP_HP} halaman) - $HT total / $HF free"
elif [ "$HT" -ge "$EXP_HP" ]; then
    ok "hugepages: $HT total / $HF free (perlu $EXP_HP)"
else
    warn "hugepages: $HT total (<$EXP_HP; dataset akan pakai halaman biasa)"
fi

if [ "$SKIP_JOURNAL" -eq 1 ]; then
    warn "journal: marker startup tidak diverifikasi (--vacuum-journal)"
else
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
fi

if [ "$FAILED" -ne 0 ]; then
    if [ "$SKIP_JOURNAL" -eq 0 ]; then
        printf '\n--- journal %s terakhir ---\n' "$SVC"
        printf '%s\n' "$J" | tail -n 20
        printf '\n'
        if printf '%s\n' "$J" | grep -q 'Invalid address'; then
            warn "pool menolak 'Invalid address': build main mengirim wallet.worker"
            warn "sebagai params[0]. Checkout fix/catchthatrabbit-login-params lalu"
            warn "./setup.sh --clean, atau pakai pool lain."
        fi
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
