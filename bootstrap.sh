#!/usr/bin/env bash
# bootstrap.sh — satu perintah: pasang miner + mulai mining BLOZ di VPS fresh.
#
#   curl -fsSL https://raw.githubusercontent.com/ylxai/xcb-v2/<tag>/bootstrap.sh | bash
#
# (Disarankan memakai <tag>, bukan main — lihat --help untuk varian
# unduh-baca-jalankan.) Semua pertanyaan diajukan lebih dulu, preview tampil,
# dan tidak ada satu pun perubahan host sebelum Anda mengetik "ya".
#
# Yang dikerjakan setelah konfirmasi: install dependensi build → clone source
# terpin → build dengan -DENABLE_SELF_DEFENSE=ON → selftest → stage 6 file →
# setup2.sh (install + assert + verifikasi). Selalu build dari source — tidak
# ada biner rilis yang dipakai.
set -euo pipefail

REPO_URL="https://github.com/ylxai/xcb-v2.git"
RAW_BASE="https://raw.githubusercontent.com/ylxai/xcb-v2"
REF="${XCB_REF:-main}"
DRY=0
PLAIN=0
CHECK_WALLET=""
CHECK_MODE=0
WORK=""

usage() {
    cat <<'EOF'
Usage: bootstrap.sh [opsi]

  --check-wallet ADDR   validasi alamat wallet lalu keluar (tanpa menyentuh host)
  --ref REF             pin clone + unduhan ke REF (tag/disarankan; default: main
                        atau $XCB_REF). Pin ke tag untuk rantai pasok yang jelas.
  --plain               build TANPA self-defense (anti-debug + scrub environ) —
                        TIDAK identik fl; hanya untuk kasus debug
  --dry-run             rencana saja, tanpa perubahan host (contoh/uji: --algo randomy)
  -h, --help            tampilkan bantuan ini

Alur: preflight → wizard (algo/pool/wallet/worker/threads/hugepages/service)
→ preview → ketik "ya" → build dari source → install + verifikasi.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --check-wallet) [ $# -ge 2 ] || { echo "--check-wallet butuh nilai" >&2; exit 2; }; CHECK_WALLET="$2"; CHECK_MODE=1; shift 2 ;;
        --ref)          [ $# -ge 2 ] || { echo "--ref butuh nilai" >&2; exit 2; }; REF="$2"; shift 2 ;;
        --plain)        PLAIN=1; shift ;;
        --dry-run)      DRY=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *)              echo "opsi tidak dikenal: $1 (lihat --help)" >&2; exit 2 ;;
    esac
done

RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[0;33m'; CYAN=$'\033[0;36m'; B=$'\033[1m'; NC=$'\033[0m'
info() { printf '%s[bootstrap]%s %s\n' "$CYAN" "$NC" "$*"; }
ok()   { printf '  %s[ ok ]%s %s\n' "$GREEN" "$NC" "$*"; }
warn() { printf '  %s[warn]%s %s\n' "$YELLOW" "$NC" "$*"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$RED" "$NC" "$*"; }
die()  { printf '%s[bootstrap] ERROR:%s %s\n' "$RED" "$NC" "$*" >&2; exit 1; }

# ============================================================
# Validator wallet (5 tier, hasil kesepakatan desain)
#   T1 hard-stop tanpa escape : kosong / kontrol / spasi / placeholder
#   T2 hard-stop + YA         : gagal charset/panjang keluarga base58/bech32
#   T3 checksum (python3)     : Base58Check untuk B…; bech32/bech32m PER ATURAN
#                               BIP-173/350 (witness v0 = bech32, v1+ = bech32m,
#                               sesuai versi witness-nya sendiri) untuk bz1… —
#                               bz1q… maupun bz1p… valid lolos. Gagal = stop + YA.
#                               Tanpa python3: dilewati + peringatan.
#   T4 prefix                 : B… / bz1… cocok; prefix lain dalam charset valid
#                               = peringatan + YA
#   T5 echo-back              : selalu tampilkan alamat utuh untuk konfirmasi
# Prinsip: hanya T1 tanpa escape; tidak ada tier boleh mematikan kasus yang
# dilindungi tier di atasnya.
# Output: "ok" | "warn <pesan>" | "stop <pesan>" | "stop! <pesan>" (tanpa escape)
wallet_validate() {
    local a=$1 w="" fam=none ck
    if [ -z "$a" ]; then echo "stop! wallet kosong"; return 0; fi
    case "$a" in
        *[[:cntrl:]]*|*" "*) echo "stop! wallet mengandung karakter kontrol/spasi"; return 0 ;;
        ISI_WALLET_CONN|CHANGE_ME) echo "stop! wallet masih placeholder"; return 0 ;;
    esac
    # T2: keluarga charset + panjang (prefix sengaja TIDAK dicek di sini —
    # prefix tak dikenal = tier 4 (peringatan + YA), jangan sampai tier ini
    # mematikan kasus yang dilindungi tier di atasnya)
    if printf '%s' "$a" | grep -Eq '^[1-9A-HJ-NP-Za-km-z]{25,60}$'; then
        fam=base58
    elif printf '%s' "$a" | grep -Eq '^[a-z]{2,10}1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{20,90}$'; then
        fam=bech32
    fi
    if [ "$fam" = none ]; then
        echo "stop bentuk tidak dikenal (bukan keluarga base58 maupun bech32)"
        return 0
    fi
    # T3: checksum via python3 per KELUARGA (Base58Check / bech32-bech32m per
    # versi witness)
    if command -v python3 >/dev/null 2>&1; then
        ck=$(python3 - "$a" "$fam" <<'PYEOF'
import sys, hashlib
a, fam = sys.argv[1], sys.argv[2]
def b58check_ok(s):
    alph = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    try:
        n = 0
        for c in s:
            n = n * 58 + alph.index(c)
        pad = 0
        for c in s:
            if c == "1":
                pad += 1
            else:
                break
        full = (b"\x00" * pad) + n.to_bytes((n.bit_length() + 7) // 8, "big")
        if len(full) < 5:
            return False
        payload, cksum = full[:-4], full[-4:]
        return hashlib.sha256(hashlib.sha256(payload).digest()).digest()[:4] == cksum
    except ValueError:
        return False
CP = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
def polymod(vals):
    gen = [0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3]
    chk = 1
    for v in vals:
        b = chk >> 25
        chk = ((chk & 0x1FFFFFF) << 5) ^ v
        for i in range(5):
            chk ^= gen[i] if ((b >> i) & 1) else 0
    return chk
def bech32_ok(s):
    if s != s.lower() and s != s.upper():
        return False
    s = s.lower()
    p = s.rfind("1")
    if p < 1 or p + 7 > len(s):
        return False
    hrp, dp = s[:p], s[p + 1:]
    if any(c not in CP for c in dp):
        return False
    data = [CP.index(c) for c in dp]
    if len(data) < 6 or data[0] > 16:
        return False
    # BIP-173/350 per versi witness: v0 = bech32 (const 1), v1+ = bech32m
    const = 1 if data[0] == 0 else 0x2BC830A3
    hrp_exp = [ord(x) >> 5 for x in hrp] + [0] + [ord(x) & 31 for x in hrp]
    return polymod(hrp_exp + data) == const
if fam == "base58":
    print("ok" if b58check_ok(a) else "fail")
else:
    print("ok" if bech32_ok(a) else "fail")
PYEOF
) || ck=skip
        case "$ck" in
            ok)   ;;
            fail) echo "stop checksum tidak valid (Base58Check/bech32 per BIP-173/350)"; return 0 ;;
            *)    w="checksum dilewati (python3 bermasalah) — periksa alamat manual" ;;
        esac
    else
        w="checksum dilewati (python3 tidak ada) — periksa alamat manual"
    fi
    # T4: prefix dikenal? (peringatan, bukan hard-stop)
    case "$a" in
        B*|bz1*) ;;
        *) w="${w:+$w; }prefix tak dikenal (diharapkan B… atau bz1…)" ;;
    esac
    if [ -n "$w" ]; then
        echo "warn $w"
    else
        echo "ok"
    fi
}

# Mode check-wallet: validator murni, keluar tanpa menyentuh host.
if [ "$CHECK_MODE" -eq 1 ]; then
    wallet_validate "$CHECK_WALLET"
    exit 0
fi

# Prompt harus dari terminal: kalau skrip datang dari pipe (curl | bash),
# stdin adalah pipe — pindahkan ke /dev/tty supaya `read` tidak membaca skrip.
if [ ! -t 0 ]; then
    exec </dev/tty || die "tidak ada terminal untuk prompt (jalankan dari sesi interaktif)"
fi

cleanup() {
    [ -n "$WORK" ] && rm -rf "$WORK"
    [ -n "${WALLET_FILE:-}" ] && rm -f "$WALLET_FILE"
}
trap cleanup EXIT

ask() {  # ask "Pertanyaan" "default" -> jawaban di $REPLY_A
    local q=$1 def=${2:-} ans
    if [ -n "$def" ]; then
        printf '%s [%s]: ' "$q" "$def"
    else
        printf '%s: ' "$q"
    fi
    IFS= read -r ans
    REPLY_A=${ans:-$def}
}

# ============================================================
# 1. Preflight — gagal = berhenti sebelum menulis apa pun
# ============================================================
info "preflight host..."
[ "$(id -u)" -eq 0 ] || die "jalankan sebagai root: curl -fsSL .../bootstrap.sh | sudo bash"
[ "$(uname -s)" = "Linux" ] || die "hanya untuk Linux"
[ "$(uname -m)" = "x86_64" ] || die "binary ini untuk x86_64"

PORTABLE=0
if ! grep -qw avx2 /proc/cpuinfo || ! grep -qw aes /proc/cpuinfo; then
    warn "CPU tanpa aes/avx2 — build dengan -DPORTABLE=ON (hashrate lebih rendah)"
    PORTABLE=1
fi

if [ ! -d /run/systemd/system ]; then
    die "systemd tidak berjalan sebagai init (PID 1) — jalankan binary langsung, mis.:
  ./xcb -a bloz -o <pool> -u <wallet>.<worker> -p start=20000 --tls"
fi
ok "systemd aktif"

VIRT=$(systemd-detect-virt 2>/dev/null || echo unknown)
CONTAINER=0
if systemd-detect-virt --container -q 2>/dev/null; then CONTAINER=1; fi
case "$VIRT" in
    lxc*|openvz|docker|podman|rkt|proot|pouch|container-other|wsl|systemd-nspawn) CONTAINER=1 ;;
esac

MEM_MB=$(awk '/^MemTotal:/ {print int($2/1024)}' /proc/meminfo)
AVAIL_MB=$(awk '/^MemAvailable:/ {print int($2/1024)}' /proc/meminfo)
ok "RAM ${MEM_MB}MB (bebas ${AVAIL_MB}MB), virt=${VIRT}"

# ============================================================
# 2. Wizard — semua pertanyaan dulu, tanpa menyentuh host
# ============================================================
info "konfigurasi (Enter = terima default; tidak ada perubahan host sampai konfirmasi)"

ask "Algo (randomy|conn|bloz|zcd)" "bloz"
ALGO=$REPLY_A
case "$ALGO" in
    randomy|conn|bloz|zcd) ;;
    *) die "algo tidak dikenal: $ALGO" ;;
esac

case "$ALGO" in
    randomy) DEF_POOL="" ;;
    conn)    DEF_POOL="eu.rplant.xyz:17194" ;;
    bloz)    DEF_POOL="eu.rplant.xyz:7170" ;;
    zcd)     DEF_POOL="randomx.rplant.xyz:17197" ;;
esac
ask "Pool HOST:PORT" "$DEF_POOL"
POOL=$REPLY_A
[ -n "$POOL" ] || die "pool wajib untuk algo ${ALGO}"
HOST_ONLY=${POOL%%:*}
if ! getent ahosts "$HOST_ONLY" >/dev/null 2>&1; then
    warn "resolver host tidak menyelesaikan ${HOST_ONLY} — bisa jadi DNS VPS, bukan alamat salah"
    warn "cek dari mesin lain: getent ahosts ${HOST_ONLY} / dig @8.8.8.8 ${HOST_ONLY}"
fi

# --- wallet: baca, validasi 5 tier, echo-back ---
while :; do
    printf 'Wallet (alamat publik B… atau bz1…): '
    IFS= read -r WALLET
    V=$(wallet_validate "$WALLET")
    case "$V" in
        stop!*)
            bad "${V#stop! } — tidak bisa dilanjutkan, masukkan ulang" ;;
        stop*)
            bad "${V#stop }"
            printf '  ketik YA untuk memaksa, atau Enter untuk memasukkan ulang: '
            IFS= read -r force
            [ "$force" = "YA" ] || continue ;;
        warn*)
            warn "${V#warn }"
            printf '  ketik YA untuk melanjutkan, atau Enter untuk memasukkan ulang: '
            IFS= read -r force
            [ "$force" = "YA" ] || continue ;;
        ok) ;;
    esac
    # T5: echo-back selalu
    printf '  Konfirmasi alamat: %s%s%s\n' "$B" "$WALLET" "$NC"
    printf '  Benar? [Y/n]: '
    IFS= read -r confirm
    case "${confirm:-y}" in
        y|Y|ya|Ya|YA) break ;;
    esac
done

ask "Worker (nama di pool)" "$(hostname -s 2>/dev/null || hostname)"
WORKER=$REPLY_A
[ -n "$WORKER" ] || die "worker kosong"

ask "Threads (angka, kosong = auto)" ""
THREADS=$REPLY_A

# --- hugepages: preview angka nyata dari satu sumber aturan (install.sh) ---
HP_SRC=""
if [ -f "$(dirname "$0")/ops/fleet/install.sh" ]; then
    HP_SRC="$(dirname "$0")/ops/fleet/install.sh"
else
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/xcb-bootstrap.XXXXXX")
    if curl -fsSL --connect-timeout 15 "$RAW_BASE/$REF/ops/fleet/install.sh" -o "$WORK/install.sh.query" 2>/dev/null; then
        HP_SRC="$WORK/install.sh.query"
    fi
fi
HP_LINE=""
if [ -n "$HP_SRC" ]; then
    HP_LINE=$(sh "$HP_SRC" --print-hugepages --algo "$ALGO" 2>/dev/null || true)
fi
HP_PAGES=$(printf '%s' "$HP_LINE" | sed -n 's/^pages=\([0-9]*\).*/\1/p')
HP_MODE=$(printf '%s' "$HP_LINE" | sed -n 's/.*mode=\([a-z]*\).*/\1/p')
HP_PAGES=${HP_PAGES:-0}
HP_MODE=${HP_MODE:-unknown}
HP_TOTAL=$(awk '/^HugePages_Total:/ {print $2}' /proc/meminfo)
HP_FREE=$(awk '/^HugePages_Free:/ {print $2}' /proc/meminfo)

HP_DEF=tidak
if [ "$CONTAINER" -eq 0 ] && [ "$HP_PAGES" -gt 0 ] && [ "$AVAIL_MB" -ge 4000 ]; then
    HP_DEF=ya
fi
info "hugepages: sizing=${HP_PAGES} halaman mode=${HP_MODE}; host kini Total=${HP_TOTAL} Free=${HP_FREE}"
if [ "$HP_PAGES" -eq 0 ]; then
    warn "sizing memilih 0 halaman (container/RAM kecil) — miner jalan di page 4K (HR -20-30%)"
fi
ask "Pasang hugepages (${HP_PAGES} halaman = $((HP_PAGES * 2 / 1024)) GB)? ya/tidak" "$HP_DEF"
HUGE=$REPLY_A
case "$HUGE" in ya|tidak) ;; *) die "jawab ya atau tidak" ;; esac

ask "Service syscached + auto-start saat boot? ya/tidak" "ya"
SERVICE=$REPLY_A
case "$SERVICE" in ya|tidak) ;; *) die "jawab ya atau tidak" ;; esac

# ============================================================
# 3. Preview
# ============================================================
echo
printf '%s=== PREVIEW ===%s\n' "$B" "$NC"
printf '  Host      : %s (%s), %s vCPU, RAM %sMB, virt %s\n' \
    "$(hostname)" "$(uname -r)" "$(nproc)" "$MEM_MB" "$VIRT"
printf '  Algo/pool : %s -> %s\n' "$ALGO" "$POOL"
printf '  Wallet    : %s\n' "$WALLET"
printf '  Worker    : %s\n' "$WORKER"
printf '  Threads   : %s\n' "${THREADS:-auto}"
printf '  Hugepages : %s (%s halaman, mode %s; kini Total=%s Free=%s)\n' \
    "$HUGE" "$HP_PAGES" "$HP_MODE" "$HP_TOTAL" "$HP_FREE"
printf '  Service   : %s\n' "$SERVICE"
if [ "$PLAIN" -eq 1 ]; then
    printf '  Build     : source TANPA self-defense (--plain) — TIDAK identik fl\n'
else
    PORT_NOTE=""
    [ "$PORTABLE" -eq 1 ] && PORT_NOTE=" + PORTABLE"
    printf '  Build     : source + ENABLE_SELF_DEFENSE=ON (±10-25 menit)%s\n' "$PORT_NOTE"
fi
printf '  Sumber    : %s @ %s\n' "$REPO_URL" "$REF"
printf '  File      : /usr/local/sbin/sysd + libsyscache.so (+ sysd-apply),\n'
printf '              /etc/sysd/miner.env (0600), unit syscached + hidepid\n'
printf '  Backup    : /root/sysd-rollback-<stamp> (manifest files.list)\n'
printf '  Rollback  : /usr/local/sbin/sysd-apply rollback | uninstall\n'
if [ "$DRY" -eq 1 ]; then
    printf '  Mode      : DRY-RUN (tidak ada perubahan host)\n'
fi
echo

printf 'Ketik %sya%s untuk melanjutkan (Enter = batal): ' "$B" "$NC"
IFS= read -r GO
[ "$GO" = "ya" ] || die "dibatalkan — tidak ada perubahan yang dilakukan"

# ============================================================
# 4. Akuisisi source (BARU setelah konfirmasi)
# ============================================================
if [ "$DRY" -eq 1 ]; then
    info "dry-run — ini perintah yang AKAN dijalankan (tanpa perubahan host):"
    PLAIN_NOTE=""
    [ "$PLAIN" -eq 1 ] && PLAIN_NOTE=" (tanpa self-defense)"
    PORT_NOTE=""
    [ "$PORTABLE" -eq 1 ] && PORT_NOTE=" -DPORTABLE=ON"
    HUGE_NOTE=""
    [ "$HUGE" = "tidak" ] && HUGE_NOTE=" --no-hugepages"
    THREAD_NOTE=""
    [ -n "$THREADS" ] && THREAD_NOTE=" --threads ${THREADS}"
    cat <<PLAN
  apt-get update && apt-get install -y build-essential cmake git libssl-dev pkg-config ca-certificates curl python3
  git clone --depth 1 --branch ${REF} --recurse-submodules --shallow-submodules ${REPO_URL} /root/xcb-src-<stamp>
  cmake -S . -B build -DCMAKE_BUILD_TYPE=Release${PLAIN_NOTE}${PORT_NOTE}
  cmake --build build -j\$(nproc)
  ./build/xcb --selftest                    # harus RESULT: PASS
  grep -aq 'dumpable=0, core=0' build/xcb   # gate marker self-defense
  ./setup2.sh --algo ${ALGO} --pool ${POOL} --worker ${WORKER}${THREAD_NOTE}${HUGE_NOTE} --wallet-file <0600>
PLAN
    ok "dry-run selesai — tidak ada perubahan"
    exit 0
fi

if [ "$SERVICE" = "ya" ]; then
    : # install penuh lewat setup2.sh
else
    info "mode tanpa service: hanya build + hugepages; miner dijalankan manual"
fi

info "install dependensi build..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y --no-install-recommends \
    build-essential cmake git libssl-dev pkg-config ca-certificates curl python3

SRC_DIR="/root/xcb-src-$(date -u +%Y%m%d-%H%M%S)"
info "clone source (ref ${REF})..."
git clone --depth 1 --branch "$REF" --recurse-submodules --shallow-submodules \
    "$REPO_URL" "$SRC_DIR"
cd "$SRC_DIR"

CMAKE_ARGS=(-DCMAKE_BUILD_TYPE=Release)
if [ "$PLAIN" -eq 0 ]; then
    CMAKE_ARGS+=(-DENABLE_SELF_DEFENSE=ON)
fi
if [ "$PORTABLE" -eq 1 ]; then
    CMAKE_ARGS+=(-DPORTABLE=ON)
fi
info "build (cmake ${CMAKE_ARGS[*]})..."
cmake -S . -B build "${CMAKE_ARGS[@]}"
cmake --build build -j"$(nproc)"

info "selftest..."
timeout 300 ./build/xcb --selftest | grep -q 'RESULT: PASS' || die "selftest tidak PASS"
ok "selftest PASS"

if [ "$PLAIN" -eq 0 ]; then
    # Gate marker self-defense (gate yang sama dengan CI) — build yang
    # mengklaim sd harus memuatnya.
    grep -aq 'dumpable=0, core=0' build/xcb || die "marker self-defense tidak ada di binary — build tidak benar"
    ok "marker self-defense ada"
fi

# ============================================================
# 5. Install + verifikasi
# ============================================================
if [ "$SERVICE" = "tidak" ]; then
    # Hugepages tetap disetel (fitur fl, selalu aktif) tapi tanpa unit.
    if [ "$HUGE" = "ya" ] && [ "$HP_PAGES" -gt 0 ]; then
        printf 'vm.nr_hugepages=%s\nvm.max_map_count=262144\n' "$HP_PAGES" > /etc/sysctl.d/99-miner-hugepages.conf
        sysctl -q -w "vm.nr_hugepages=${HP_PAGES}" 2>/dev/null || warn "host menolak sysctl hugepages (4K pages)"
        sysctl -q -w vm.max_map_count=262144 2>/dev/null || true
    fi
    echo
    ok "selesai — jalankan miner secara manual:"
    printf '  %s/build/xcb -a %s -o %s -u %s.%s%s --tls\n' \
        "$SRC_DIR" "$ALGO" "$POOL" "$WALLET" "$WORKER" "${THREADS:+ -t $THREADS}"
    exit 0
fi

info "install + verifikasi lewat setup2.sh (stage 6 file, assert, journal)..."
S2_ARGS=(--algo "$ALGO" --pool "$POOL" --worker "$WORKER")
[ -n "$THREADS" ] && S2_ARGS+=(--threads "$THREADS")
[ "$HUGE" = "tidak" ] && S2_ARGS+=(--no-hugepages)
[ "$DRY" -eq 1 ] && S2_ARGS+=(--dry-run)

# Wallet via file 0600 — tidak pernah lewat argv (terlihat di ps).
WALLET_FILE=$(mktemp "${TMPDIR:-/tmp}/xcb-wallet.XXXXXX")
( umask 077; printf '%s\n' "$WALLET" > "$WALLET_FILE" )
S2_ARGS+=(--wallet-file "$WALLET_FILE")

./setup2.sh "${S2_ARGS[@]}"

echo
ok "selesai — miner permanen aktif"
printf '  status   : systemctl status syscached --no-pager\n'
printf '  log      : journalctl -u syscached -f\n'
printf '  rollback : /usr/local/sbin/sysd-apply rollback | uninstall\n'
printf '  source   : %s\n' "$SRC_DIR"