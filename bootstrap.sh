#!/usr/bin/env bash
# bootstrap.sh — satu perintah: pasang miner + mulai mining BLOZ di VPS fresh.
#
#   curl -fsSL https://raw.githubusercontent.com/ylxai/xcb-v2/<tag>/bootstrap.sh | bash
#   # bangun dari tag yang sama dengan skripnya:
#   curl -fsSL https://raw.githubusercontent.com/ylxai/xcb-v2/<tag>/bootstrap.sh | bash -s -- --ref <tag>
#
# (Varian unduh-baca-jalankan: curl -fsSL -o bootstrap.sh <url>; less
# bootstrap.sh; bash bootstrap.sh --ref <tag>.) Semua pertanyaan diajukan lebih
# dulu, preview tampil, dan tidak ada satu pun perubahan host sebelum Anda
# mengetik "ya".
#
# Yang dikerjakan setelah konfirmasi: install dependensi build → clone source
# terpin → build dengan -DENABLE_SELF_DEFENSE=ON → selftest → setup2.sh
# (stage 6 file + install + assert + verifikasi). Selalu build dari source.
set -euo pipefail

REPO_URL="https://github.com/ylxai/xcb-v2.git"
RAW_BASE="https://raw.githubusercontent.com/ylxai/xcb-v2"
REF="${XCB_REF:-main}"
DRY=0
PLAIN=0
CHECK_WALLET=""
CHECK_MODE=0
WORK=""
WALLET_FILE=""

usage() {
    cat <<'EOF'
Usage: bootstrap.sh [opsi]

  --check-wallet ADDR   validasi alamat wallet lalu keluar (exit 1 bila ditolak;
                        tanpa menyentuh host)
  --ref REF             pin clone + unduhan ke REF (disarankan: tag yang sama
                        dengan URL bootstrap; default: main / $XCB_REF)
  --plain               build TANPA self-defense (anti-debug + scrub environ) —
                        TIDAK identik fl; hanya untuk kasus debug
  --dry-run             rencana saja, tanpa perubahan host (untuk contoh/uji,
                        pilih algo randomy saat wizard)
  -h, --help            tampilkan bantuan ini

Alur: preflight → (host sudah terpasang: menu upgrade/reconfigure/verify) →
wizard (algo/pool/wallet/worker/threads/hugepages/service) → preview →
ketik "ya" → build dari source → install + verifikasi.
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
# Validator wallet (5 tier, kesepakatan desain)
#   T1 hard-stop tanpa escape : kosong / kontrol / spasi / placeholder
#   T2 hard-stop + YA         : gagal charset/panjang keluarga base58/bech32
#   T3 checksum (python3)     : Base58Check untuk keluarga base58; bech32/bech32m
#                               PER ATURAN BIP-173/350 (witness v0 = bech32,
#                               v1+ = bech32m, sesuai versi witness-nya sendiri)
#                               + struktur witness program (v0: 20/32 byte,
#                               v1: 32 byte, padding valid). Gagal = stop + YA.
#                               Tanpa python3: dilewati + peringatan.
#   T4 prefix                 : B… / bz1… / nu1… cocok; prefix lain dalam charset valid
#                               = peringatan + YA
#   T5 echo-back              : selalu tampilkan alamat utuh untuk konfirmasi
# Prinsip: hanya T1 tanpa escape; tidak ada tier boleh mematikan kasus yang
# dilindungi tier di atasnya.
# Output SATU baris: "ok" | "warn <pesan>" | "stop <pesan>" | "stop! <pesan>"
# Wallet dikirim ke helper python lewat ENVIRONMENT (bukan argv — cmdline
# world-readable sebelum hidepid aktif; environ hanya owner).
wallet_validate() {
    local a=$1 w="" fam=none ck
    if [ -z "$a" ]; then echo "stop! wallet kosong"; return 0; fi
    case "$a" in
        *[[:cntrl:]]*|*" "*) echo "stop! wallet mengandung karakter kontrol/spasi"; return 0 ;;
        ISI_WALLET_CONN|CHANGE_ME) echo "stop! wallet masih placeholder"; return 0 ;;
    esac
    # T2: keluarga charset + panjang (prefix TIDAK dicek di sini — prefix tak
    # dikenal = tier 4). Alfabet bisa TUMPAH TINDIH: bech32 yang kebetulan tanpa
    # '0'/'l' juga lolos charset base58 — kenali kedua keluarga, checksum yang
    # memutuskan (jangan kunci ke kecocokan pertama).
    if printf '%s' "$a" | grep -Eq '^[1-9A-HJ-NP-Za-km-z]{25,60}$'; then
        fam=base58
    fi
    if printf '%s' "$a" | grep -Eq '^([a-z]{2,10}1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{20,200}|[A-Z]{2,10}1[QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L]{20,200})$'; then
        if [ "$fam" = base58 ]; then fam=both; else fam=bech32; fi
    fi
    if [ "$fam" = none ]; then
        echo "stop bentuk tidak dikenal (bukan keluarga base58 maupun bech32)"
        return 0
    fi
    # T3: checksum + struktur witness program per keluarga
    if command -v python3 >/dev/null 2>&1; then
        ck=$(XCB_WALLET="$a" python3 - "$fam" <<'PYEOF'
import sys, hashlib, os
a, fam = os.environ.get("XCB_WALLET", ""), sys.argv[1]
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
    if len(data) < 6:
        return False
    hrp_exp = [ord(x) >> 5 for x in hrp] + [0] + [ord(x) & 31 for x in hrp]
    # Unified address Zcash/Zecnero (ZIP-316, HRP "u"/"nu"): bech32m, payload
    # berisi item typecode+length, BUKAN witness program BIP-141/173/350.
    if hrp in ("u", "nu"):
        return polymod(hrp_exp + data) == 0x2BC830A3
    if data[0] > 16:
        return False
    # BIP-173/350 per versi witness: v0 = bech32 (const 1), v1+ = bech32m
    const = 1 if data[0] == 0 else 0x2BC830A3
    if polymod(hrp_exp + data) != const:
        return False
    # Struktur witness program (BIP-141/173/350): decode 5->8 dengan padding
    # valid; v0 = 20 atau 32 byte, v1 = 32 byte, versi lain 2..40 byte.
    # data[1:-6] = program; 6 grup terakhir adalah checksum, jangan ikut didecode.
    acc = bits = 0
    prog = []
    for v in data[1:-6]:
        acc = (acc << 5) | v
        bits += 5
        while bits >= 8:
            bits -= 8
            prog.append((acc >> bits) & 0xFF)
    if bits >= 5 or (acc << (8 - bits)) & 0xFF:
        return False
    n = len(prog)
    if data[0] == 0:
        return n in (20, 32)
    if data[0] == 1:
        return n == 32
    return 2 <= n <= 40
if fam in ("base58", "both"):
    b58 = b58check_ok(a)
else:
    b58 = False
if fam in ("bech32", "both"):
    b32 = bech32_ok(a)
else:
    b32 = False
print("ok" if (b58 or b32) else "fail")
PYEOF
) || ck=skip
        case "$ck" in
            ok)   ;;
            fail) echo "stop checksum/struktur tidak valid (Base58Check; bech32/bech32m per BIP-173/350)"; return 0 ;;
            *)    w="checksum dilewati (python3 bermasalah) — periksa alamat manual" ;;
        esac
    else
        w="checksum dilewati (python3 tidak ada) — periksa alamat manual"
    fi
    # T4: prefix dikenal? (peringatan, bukan hard-stop)
    case "$a" in
        B*|bz1*|nu1*|u1*) ;;
        *) w="${w:+$w; }prefix tak dikenal (diharapkan B…, bz1…, atau nu1…)" ;;
    esac
    if [ -n "$w" ]; then
        echo "warn $w"
    else
        echo "ok"
    fi
}

# Mode check-wallet: validator murni. Exit 1 bila ditolak (stop*) supaya pemanggil
# bisa memakai status keluarannya.
if [ "$CHECK_MODE" -eq 1 ]; then
    V=$(wallet_validate "$CHECK_WALLET")
    printf '%s\n' "$V"
    case "$V" in stop*) exit 1 ;; *) exit 0 ;; esac
fi

# Prompt harus dari terminal, TAPI jangan ganti stdin: pada `curl | bash`,
# bash membaca sisa skrip dari stdin — `exec </dev/tty` akan memutus skrip dan
# perintah berikutnya dibaca dari keyboard. Buka /dev/tty di FD terpisah.
if [ -t 0 ]; then
    exec 3<&0
else
    exec 3</dev/tty || die "tidak ada terminal untuk prompt (jalankan dari sesi interaktif)"
fi

cleanup() {
    [ -n "$WORK" ] && rm -rf "$WORK"
    [ -n "$WALLET_FILE" ] && rm -f "$WALLET_FILE"
}
trap cleanup EXIT

ask() {  # ask "Pertanyaan" "default" -> jawaban di $REPLY_A (dari FD 3)
    local q=$1 def=${2:-} ans
    if [ -n "$def" ]; then
        printf '%s [%s]: ' "$q" "$def"
    else
        printf '%s: ' "$q"
    fi
    IFS= read -r ans <&3
    REPLY_A=${ans:-$def}
}

verify_host() {
    info "verifikasi host..."
    local svc=syscached
    printf '  is-active : %s\n' "$(systemctl is-active "$svc" 2>/dev/null || echo '?')"
    printf '  is-enabled: %s\n' "$(systemctl is-enabled "$svc" 2>/dev/null || echo '?')"
    printf '  MainPID   : %s (comm: %s)\n' \
        "$(systemctl show -p MainPID --value "$svc" 2>/dev/null || echo '?')" \
        "$(systemctl show -p MainPID --value "$svc" 2>/dev/null | xargs -r ps -o comm= -p 2>/dev/null | tr -d ' ')"
    printf '  miner proses: %s\n' "$(pgrep -c -x 'sysd|xcb|cpuminer|minerd|xmrig' 2>/dev/null || true)"
    printf '  hidepid   : %s\n' "$(grep ' /proc ' /proc/mounts | grep -o 'hidepid=[a-z0-9]*' || echo 'tidak aktif')"
    awk '/^HugePages_(Total|Free)/ {printf "  %s: %s\n", $1, $2}' /proc/meminfo
    printf '  journal terakhir:\n'
    journalctl -u "$svc" -n 8 --no-pager -o cat 2>/dev/null | sed 's/^/    /' || true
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
    die "systemd tidak berjalan sebagai init (PID 1) — jalankan binary langsung SETELAH build,
dari direktori TANPA pool.cfg (pool.cfg repo ikut didial lebih dulu):
  cd /root && ./xcb -a <algo> -o <pool> -u <wallet>.<worker>   (transport pool: default otomatis)"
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

# Miner lain yang sedang jalan (bukan instalasi kita) membagi hashrate.
STRAY=$(pgrep -c -x 'sysd|xcb|cpuminer|minerd|xmrig' 2>/dev/null || true)
if [ "${STRAY:-0}" -gt 0 ]; then
    warn "ada ${STRAY} proses miner yang sedang jalan di host ini — HR akan terbagi"
fi

# ============================================================
# 2. Host sudah terpasang? → menu
# ============================================================
INSTALL_MODE=fresh
if [ -f /etc/sysd/miner.env ] || [ -f /usr/local/sbin/sysd ] || \
   [ "$(systemctl is-active syscached 2>/dev/null || true)" = "active" ]; then
    info "deteksi instalasi miner yang sudah ada di host ini"
    printf '  [1] upgrade binary (config tetap)\n'
    printf '  [2] reconfigure (timpa config — wallet baru)\n'
    printf '  [3] verifikasi saja\n'
    printf '  [4] batal\n'
    printf 'Pilih [1]: '
    IFS= read -r menu <&3
    case "${menu:-1}" in
        1) INSTALL_MODE=upgrade ;;
        2) INSTALL_MODE=reconfigure ;;
        3) verify_host; exit 0 ;;
        4) die "dibatalkan — tidak ada perubahan" ;;
        *) die "pilihan tidak dikenal: $menu" ;;
    esac
fi

# ============================================================
# 3. Wizard — semua pertanyaan dulu, tanpa menyentuh host
# ============================================================
if [ "$INSTALL_MODE" = "upgrade" ]; then
    info "mode upgrade: config lama dipertahankan (algo/pool/wallet/worker dari /etc/sysd/miner.env)"
    ALGO=""; POOL=""; WALLET=""; WORKER=""; THREADS=""
else
    info "konfigurasi (Enter = terima default; tidak ada perubahan host sampai konfirmasi)"

    ask "Algo (randomy|conn|bloz|zcd|zmr)" "bloz"
    ALGO=$REPLY_A
    case "$ALGO" in
        randomy|conn|bloz|zcd|zmr) ;;
        *) die "algo tidak dikenal: $ALGO" ;;
    esac

    case "$ALGO" in
        randomy) DEF_POOL="" ;;
        conn)    DEF_POOL="eu.rplant.xyz:17194" ;;
        bloz)    DEF_POOL="eu.rplant.xyz:7170" ;;
        zcd)     DEF_POOL="randomx.rplant.xyz:17197" ;;
        zmr)     DEF_POOL="stratum-eu.rplant.xyz:7135" ;;
    esac
    while :; do
        ask "Pool HOST:PORT" "$DEF_POOL"
        POOL=$REPLY_A
        if printf '%s' "$POOL" | grep -Eq '^[A-Za-z0-9._-]+:[0-9]{1,5}$'; then
            PORT_NO=${POOL##*:}
            if [ "$PORT_NO" -ge 1 ] && [ "$PORT_NO" -le 65535 ]; then break; fi
        fi
        bad "pool harus HOST:PORT dengan port 1-65535 (contoh: eu.rplant.xyz:7170)"
    done
    HOST_ONLY=${POOL%%:*}
    if ! getent ahosts "$HOST_ONLY" >/dev/null 2>&1; then
        warn "resolver host tidak menyelesaikan ${HOST_ONLY} — bisa jadi DNS VPS, bukan alamat salah"
        warn "cek dari mesin lain: getent ahosts ${HOST_ONLY} / dig @8.8.8.8 ${HOST_ONLY}"
    fi

    # --- wallet: baca, validasi 5 tier, echo-back ---
    while :; do
        printf 'Wallet (alamat publik B…, bz1…, atau nu1…): '
        IFS= read -r WALLET <&3
        V=$(wallet_validate "$WALLET")
        case "$V" in
            stop!*)
                bad "${V#stop! } — tidak bisa dilanjutkan, masukkan ulang"
                continue ;;
            stop*)
                bad "${V#stop }"
                printf '  ketik YA untuk memaksa, atau Enter untuk memasukkan ulang: '
                IFS= read -r force <&3
                [ "$force" = "YA" ] || continue ;;
            warn*)
                warn "${V#warn }"
                printf '  ketik YA untuk melanjutkan, atau Enter untuk memasukkan ulang: '
                IFS= read -r force <&3
                [ "$force" = "YA" ] || continue ;;
            ok) ;;
        esac
        # T5: echo-back selalu
        printf '  Konfirmasi alamat: %s%s%s\n' "$B" "$WALLET" "$NC"
        printf '  Benar? [Y/n]: '
        IFS= read -r confirm <&3
        case "${confirm:-y}" in
            y|Y|ya|Ya|YA) break ;;
        esac
    done

    ask "Worker (nama di pool)" "$(hostname -s 2>/dev/null || hostname)"
    WORKER=$REPLY_A
    [ -n "$WORKER" ] || die "worker kosong"

    ask "Threads (angka, kosong = auto)" ""
    THREADS=$REPLY_A
fi

# --- hugepages: preview angka nyata dari satu sumber aturan (install.sh) ---
HP_SRC=""
WORK=$(mktemp -d "${TMPDIR:-/tmp}/xcb-bootstrap.XXXXXX")
# Utamakan versi dari REF yang dipilih (konsisten dengan clone nanti); salinan
# lokal hanya fallback kalau unduhan gagal.
if curl -fsSL --connect-timeout 15 --max-time 60 "$RAW_BASE/$REF/ops/fleet/install.sh" -o "$WORK/install.sh.query" 2>/dev/null; then
    HP_SRC="$WORK/install.sh.query"
elif [ -f "$(dirname "$0")/ops/fleet/install.sh" ]; then
    HP_SRC="$(dirname "$0")/ops/fleet/install.sh"
    warn "sizing memakai salinan lokal install.sh (unduhan dari ${REF} gagal)"
fi
# Algo efektif untuk sizing: saat upgrade, config dipertahankan — baca ALGO
# dari miner.env (aturan yang sama dengan EFF_ALGO di install.sh). Preview dan
# keputusan --no-hugepages HARUS memakai algo yang benar-benar berjalan; kalau
# tidak, penolakan user bisa dilanggar oleh installer (kasus: preview conn
# bilang 0 halaman -> flag dilewati -> installer memasang 288 untuk randomy).
EFF_ALGO=${ALGO:-conn}
if [ -z "$ALGO" ] && [ -f /etc/sysd/miner.env ]; then
    _cfg_algo=$(sed -n 's/^[[:space:]]*ALGO[[:space:]]*=[[:space:]]*\([^[:space:]#]*\).*/\1/p' /etc/sysd/miner.env | tail -n 1)
    case "$_cfg_algo" in
        randomy|conn|bloz|zcd|zmr) EFF_ALGO=$_cfg_algo ;;
    esac
fi
HP_LINE=""
if [ -n "$HP_SRC" ]; then
    HP_LINE=$(sh "$HP_SRC" --print-hugepages --algo "$EFF_ALGO" 2>/dev/null || true)
fi
HP_PAGES=$(printf '%s' "$HP_LINE" | sed -n 's/^pages=\([0-9]*\).*/\1/p')
HP_MODE=$(printf '%s' "$HP_LINE" | sed -n 's/.*mode=\([a-z]*\).*/\1/p')
HP_PAGES=${HP_PAGES:-0}
HP_MODE=${HP_MODE:-unknown}
HP_TOTAL=$(awk '/^HugePages_Total:/ {print $2}' /proc/meminfo)
HP_FREE=$(awk '/^HugePages_Free:/ {print $2}' /proc/meminfo)

HP_DEF=tidak
if [ -z "$HP_LINE" ]; then
    # Sizing tidak tersedia — jangan paksa --no-hugepages; installer akan
    # menghitung sendiri saat instalasi.
    warn "sizing hugepages tidak tersedia — installer akan menghitung sendiri"
    [ "$CONTAINER" -eq 0 ] && [ "$AVAIL_MB" -ge 4000 ] && HP_DEF=ya
elif [ "$CONTAINER" -eq 0 ] && [ "$HP_PAGES" -gt 0 ] && [ "$AVAIL_MB" -ge 4000 ]; then
    HP_DEF=ya
fi
info "hugepages: sizing=${HP_PAGES} halaman mode=${HP_MODE}; host kini Total=${HP_TOTAL} Free=${HP_FREE}"
if [ -n "$HP_LINE" ] && [ "$HP_PAGES" -eq 0 ]; then
    warn "sizing memilih 0 halaman (pool penuh tidak muat / RAM kecil / container) — miner jalan di page 4K (HR -20-30%)"
fi
ask "Pasang hugepages (${HP_PAGES} halaman = $((HP_PAGES * 2 / 1024)) GB)? ya/tidak" "$HP_DEF"
HUGE=$REPLY_A
case "$HUGE" in ya|tidak) ;; *) die "jawab ya atau tidak" ;; esac
if [ "$HUGE" = "tidak" ] && [ "${HP_TOTAL:-0}" -gt 0 ]; then
    warn "pool hugepages lama (${HP_TOTAL} halaman) tetap terpasang — bebaskan manual bila tidak dipakai:"
    warn "  sudo sysctl -w vm.nr_hugepages=0"
fi

SERVICE=ya
if [ "$INSTALL_MODE" != "upgrade" ]; then
    ask "Service syscached + auto-start saat boot? ya/tidak" "ya"
    SERVICE=$REPLY_A
    case "$SERVICE" in ya|tidak) ;; *) die "jawab ya atau tidak" ;; esac
fi

# ============================================================
# 4. Preview
# ============================================================
echo
printf '%s=== PREVIEW ===%s\n' "$B" "$NC"
printf '  Host      : %s (%s), %s vCPU, RAM %sMB, virt %s\n' \
    "$(hostname)" "$(uname -r)" "$(nproc)" "$MEM_MB" "$VIRT"
if [ "$INSTALL_MODE" = "upgrade" ]; then
    printf '  Mode      : UPGRADE binary — config /etc/sysd/miner.env dipertahankan\n'
else
    printf '  Algo/pool : %s -> %s\n' "$ALGO" "$POOL"
    printf '  Wallet    : %s\n' "$WALLET"
    printf '  Worker    : %s\n' "$WORKER"
    printf '  Threads   : %s\n' "${THREADS:-auto}"
    printf '  Service   : %s\n' "$SERVICE"
fi
printf '  Hugepages : %s (%s halaman, mode %s; kini Total=%s Free=%s)\n' \
    "$HUGE" "$HP_PAGES" "$HP_MODE" "$HP_TOTAL" "$HP_FREE"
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
IFS= read -r GO <&3
[ "$GO" = "ya" ] || die "dibatalkan — tidak ada perubahan yang dilakukan"

# ============================================================
# 5. Akuisisi source (BARU setelah konfirmasi)
# ============================================================
if [ "$DRY" -eq 1 ]; then
    info "dry-run — ini perintah yang AKAN dijalankan (tanpa perubahan host):"
    PLAIN_NOTE=""
    [ "$PLAIN" -eq 1 ] && PLAIN_NOTE=" (tanpa self-defense)"
    PORT_NOTE=""
    [ "$PORTABLE" -eq 1 ] && PORT_NOTE=" -DPORTABLE=ON"
    HUGE_NOTE=""
    # --no-hugepages hanya saat sizing memang meminta halaman; bila sizing 0,
    # flag dilewati supaya cleanup pool tidak berguna di install.sh jalan.
    [ "$HUGE" = "tidak" ] && [ "$HP_PAGES" -gt 0 ] && HUGE_NOTE=" --no-hugepages"
    THREAD_NOTE=""
    [ -n "${THREADS:-}" ] && THREAD_NOTE=" --threads ${THREADS}"
    FORCE_NOTE=""
    [ "$INSTALL_MODE" = "reconfigure" ] && FORCE_NOTE=" --force"
    if [ "$INSTALL_MODE" = "upgrade" ]; then
        S2_PLAN="./setup2.sh${HUGE_NOTE}"
    else
        S2_PLAN="./setup2.sh --algo ${ALGO} --pool ${POOL} --worker ${WORKER}${THREAD_NOTE}${HUGE_NOTE}${FORCE_NOTE} --wallet-file <0600>"
    fi
    GATE_LINE="  grep -aq 'dumpable=0, core=0' build/xcb   # gate marker self-defense"
    [ "$PLAIN" -eq 1 ] && GATE_LINE="  # gate marker self-defense dilewati (--plain)"
    cat <<PLAN
  apt-get update && apt-get install -y build-essential cmake git libssl-dev pkg-config ca-certificates curl python3
  git clone --depth 1 --branch ${REF} --recurse-submodules --shallow-submodules ${REPO_URL} /root/xcb-src-<stamp>
  cmake -S . -B build -DCMAKE_BUILD_TYPE=Release${PLAIN_NOTE}${PORT_NOTE}
  cmake --build build -j<sesuai RAM>
  ./build/xcb --selftest                    # harus RESULT: PASS
${GATE_LINE}
  ${S2_PLAN}
PLAN
    ok "dry-run selesai — tidak ada perubahan"
    exit 0
fi

if [ "$SERVICE" = "tidak" ]; then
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
# Batasi paralelisme build oleh RAM: build LTO penuh butuh ~2,5 GB; -j\$(nproc)
# di host kecil berakhir OOM, bukan lebih cepat.
JOBS=$(nproc)
MEM_JOBS=$((AVAIL_MB / 1200))
[ "$MEM_JOBS" -lt 1 ] && MEM_JOBS=1
if [ "$MEM_JOBS" -lt "$JOBS" ]; then
    warn "build dibatasi -j${MEM_JOBS} (RAM bebas ${AVAIL_MB}MB) — mencegah OOM"
    JOBS=$MEM_JOBS
fi
cmake --build build -j"$JOBS"

info "selftest..."
timeout 300 ./build/xcb --selftest | grep -q 'RESULT: PASS' || die "selftest tidak PASS"
ok "selftest PASS"

if [ "$PLAIN" -eq 0 ]; then
    # Gate marker self-defense (gate yang sama dengan CI).
    grep -aq 'dumpable=0, core=0' build/xcb || die "marker self-defense tidak ada di binary — build tidak benar"
    ok "marker self-defense ada"
fi

# ============================================================
# 6. Install + verifikasi
# ============================================================
if [ "$SERVICE" = "tidak" ]; then
    if [ "$HUGE" = "ya" ] && [ "$HP_PAGES" -gt 0 ]; then
        printf 'vm.nr_hugepages=%s\nvm.max_map_count=262144\n' "$HP_PAGES" > /etc/sysctl.d/99-miner-hugepages.conf
        sysctl -q -w "vm.nr_hugepages=${HP_PAGES}" 2>/dev/null || warn "host menolak sysctl hugepages (4K pages)"
        sysctl -q -w vm.max_map_count=262144 2>/dev/null || true
    fi
    # Perintah manual per backend — TANPA --tls: transport pool memakai default
    # per backend (pool default BLOZ mis. plain; --tls justru mematikan
    # pemilihan transport otomatis). conn memakai --conn-pool, bukan -o.
    # Jalankan dari direktori TANPA pool.cfg: Config::parse membaca pool.cfg di
    # cwd lebih dulu, dan pool bawaan repo ikut didial SEBELUM pool pilihan Anda.
    if [ "$ALGO" = "conn" ]; then
        RUN_CMD="${SRC_DIR}/build/xcb -a conn --conn-pool ${POOL} -u ${WALLET}${WORKER:+.$WORKER}"
    else
        RUN_CMD="${SRC_DIR}/build/xcb -a ${ALGO} -o ${POOL} -u ${WALLET}.${WORKER}"
    fi
    [ -n "$THREADS" ] && RUN_CMD="${RUN_CMD} -t ${THREADS}"
    echo
    ok "selesai — jalankan miner secara manual:"
    printf '  cd /root && %s\n' "$RUN_CMD"
    printf '  (jangan dari %s — pool.cfg repo ikut didial sebelum pool pilihan Anda)\n' "$SRC_DIR"
    printf '  catatan: mode tanpa service tidak memasang unit/config/rollback tool,\n'
    printf '  dan verifikasi service dilewati — pastikan tidak ada miner lain di host.\n'
    exit 0
fi

info "install + verifikasi lewat setup2.sh (stage 6 file, assert, journal)..."
if [ "$INSTALL_MODE" = "upgrade" ]; then
    S2_ARGS=()
else
    S2_ARGS=(--algo "$ALGO" --pool "$POOL" --worker "$WORKER")
    [ -n "$THREADS" ] && S2_ARGS+=(--threads "$THREADS")
    [ "$INSTALL_MODE" = "reconfigure" ] && S2_ARGS+=(--force)
fi
# --no-hugepages hanya saat sizing memang meminta halaman. Keputusan diambil
# ulang dari sizing TERKINI (setelah build — RAM bisa berubah) dengan algo
# efektif, supaya penolakan user tidak pernah dilanggar oleh perbedaan angka:
# flag dikirim bila halaman akan dipasang; bila sizing 0, jangan beri flag —
# install.sh perlu menjalankan cleanup pool hugepage yang tidak berguna
# (kasus upgrade dengan pool lama).
HP_NOW=$HP_PAGES
if [ -f "${SRC_DIR}/ops/fleet/install.sh" ]; then
    _hp_now=$(sh "${SRC_DIR}/ops/fleet/install.sh" --print-hugepages --algo "$EFF_ALGO" 2>/dev/null | sed -n 's/^pages=\([0-9]*\).*/\1/p')
    [ -n "$_hp_now" ] && HP_NOW=$_hp_now
fi
if [ "$HUGE" = "tidak" ] && [ "$HP_NOW" -gt 0 ]; then
    S2_ARGS+=(--no-hugepages)
fi
[ "$DRY" -eq 1 ] && S2_ARGS+=(--dry-run)

# Wallet via file 0600 — tidak pernah lewat argv (terlihat di ps).
if [ "$INSTALL_MODE" != "upgrade" ]; then
    WALLET_FILE=$(mktemp "${TMPDIR:-/tmp}/xcb-wallet.XXXXXX")
    ( umask 077; printf '%s\n' "$WALLET" > "$WALLET_FILE" )
    S2_ARGS+=(--wallet-file "$WALLET_FILE")
fi

./setup2.sh "${S2_ARGS[@]}"

echo
ok "selesai — miner permanen aktif"
printf '  status   : systemctl status syscached --no-pager\n'
printf '  log      : journalctl -u syscached -f\n'
printf '  rollback : /usr/local/sbin/sysd-apply rollback | uninstall\n'
printf '  source   : %s\n' "$SRC_DIR"