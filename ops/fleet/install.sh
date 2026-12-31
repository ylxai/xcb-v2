#!/bin/sh
# install.sh — pasang miner di VPS baru dari tarball rilis (algo via --algo).
#
# Dua cara pakai:
#   1. Dari tarball yang sudah diekstrak:
#        sudo ./install.sh --wallet <alamat> --worker <nama>
#   2. Unduh langsung dari GitHub Release:
#        sudo ./install.sh --version v1.0.0 --wallet <alamat> --worker <nama>
#
# Skrip ini hanya menyentuh host lokal: binary + library, /etc/sysd/miner.env,
# sysctl hugepages, unit syscached, dan hidepid /proc. Tidak menghubungi host
# lain.
#
# Binary dipasang sebagai /usr/local/sbin/sysd: nama proses di ps, cmdline,
# /proc/<pid>/exe, dan field _EXE di journal semuanya mengikuti nama file, jadi
# tidak ada spoof yang perlu dideteksi. Wallet tetap tidak muncul di cmdline
# karena config dibaca dari EnvironmentFile.
set -eu

REPO="ylxai/xcb-v2"
BIN_DIR="/usr/local/sbin"
BIN="${BIN_DIR}/sysd"
LIB="${BIN_DIR}/libsyscache.so"
CONF_DIR="/etc/sysd"
CONF="${CONF_DIR}/miner.env"
OLD_CONF="/etc/xcb/miner.env"
UNIT="/etc/systemd/system/syscached.service"
SVC="syscached"
HIDE_UNIT="/etc/systemd/system/sysd-proc-hidepid.service"
OLD_HIDE_UNIT="/etc/systemd/system/xcb-proc-hidepid.service"
HIDE_DROPIN="/etc/systemd/system/${SVC}.service.d/10-hidepid.conf"
HUGE_UNIT="/etc/systemd/system/syscache-hugepages.service"
SYSCTL_CONF="/etc/sysctl.d/99-miner-hugepages.conf"
# Backup memakai skema yang SAMA dengan apply.sh (/root/sysd-rollback-<stamp>
# + manifest files.list) supaya `sysd-apply rollback` menemukan backup dari
# installer ini juga.
BACKUP_ROOT="/root/sysd-rollback"
POOL=""

TAG=""
WALLET=""
WALLET_FILE=""
WORKER=""
THREADS=""
ALGO="conn"
FORCE=0
DRY=0
NO_HUGE=0
VACUUM=0
PRINT_HUGE=0
HAVE_APPLY=0

usage() {
    cat <<'EOF'
Usage: install.sh [opsi]

Sumber file:
  (tanpa --version)     pakai xcb + libsyscache.so di direktori skrip ini
  --version vX.Y.Z      unduh tarball rilis dari GitHub (atau "latest")

Konfigurasi miner:
  --wallet ADDR         alamat reward; wajib bila /etc/sysd/miner.env belum ada
  --wallet-file FILE    baca alamat reward dari baris pertama FILE (0600) —
                        dipakai wizard supaya wallet tidak tampil di ps
  --worker NAMA         nama worker (default: hostname)
  --algo ALGO           backend: randomy | conn | bloz | zcd | zmr (default: conn)
  --pool HOST:PORT      pool backend (default per algo: conn 17194,
                        bloz 7170, zcd 17197, zmr 7135 di rplant; randomy wajib
                        ditulis karena pool XCB tidak menentu)
  --threads N           jumlah thread (default: nproc)

Lainnya:
  --no-hugepages        jangan tulis sysctl hugepages
  --print-hugepages     cetak hasil sizing hugepages untuk --algo lalu keluar
                        (format: pages=<N> mode=<full|light|none>
                        memavailable=<MB>; tanpa root, tanpa menulis apa pun)
  --force               timpa /etc/sysd/miner.env yang sudah ada
  --dry-run             cetak rencana tanpa mengubah apa pun
  --vacuum-journal      kosongkan riwayat journald (hapus SEMUA log di host;
                        entri lama memuat wallet sebelum build redaksi)
  -h, --help            tampilkan bantuan ini
EOF
}

log() { printf '%s\n' "[install] $*"; }
die() { printf '%s\n' "[install] ERROR: $*" >&2; exit 1; }
run() {
    if [ "$DRY" -eq 1 ]; then
        printf '[dry-run] %s\n' "$*"
    else
        "$@"
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)   [ $# -ge 2 ] || die "--version butuh nilai"; TAG="$2"; shift 2 ;;
        --wallet)    [ $# -ge 2 ] || die "--wallet butuh nilai"; WALLET="$2"; shift 2 ;;
        --wallet-file) [ $# -ge 2 ] || die "--wallet-file butuh nilai"; WALLET_FILE="$2"; shift 2 ;;
        --worker)    [ $# -ge 2 ] || die "--worker butuh nilai"; WORKER="$2"; shift 2 ;;
        --pool)      [ $# -ge 2 ] || die "--pool butuh nilai"; POOL="$2"; shift 2 ;;
        --algo)      [ $# -ge 2 ] || die "--algo butuh nilai"; ALGO="$2"; shift 2 ;;
        --threads)   [ $# -ge 2 ] || die "--threads butuh nilai"; THREADS="$2"; shift 2 ;;
        --no-hugepages) NO_HUGE=1; shift ;;
        --print-hugepages) PRINT_HUGE=1; shift ;;
        --force)     FORCE=1; shift ;;
        --dry-run)   DRY=1; shift ;;
        --vacuum-journal) VACUUM=1; shift ;;
        -h|--help)   usage; exit 0 ;;
        *)           die "opsi tidak dikenal: $1 (lihat --help)" ;;
    esac
done

# Wallet dari file 0600 (jalur wizard): tidak terlihat di ps. --wallet dan
# --wallet-file tidak boleh keduanya diberikan.
if [ -n "$WALLET_FILE" ]; then
    [ -n "$WALLET" ] && die "--wallet dan --wallet-file tidak boleh keduanya"
    [ -f "$WALLET_FILE" ] || die "wallet file tidak ada: $WALLET_FILE"
    WALLET=$(head -n 1 -- "$WALLET_FILE")
    [ -n "$WALLET" ] || die "wallet file kosong: $WALLET_FILE"
    _wf_mode=$(stat -c %a -- "$WALLET_FILE" 2>/dev/null || echo 777)
    case "$_wf_mode" in
        600|400) ;;
        *) log "PERINGATAN: $WALLET_FILE mode ${_wf_mode} (seharusnya 0600)" ;;
    esac
fi

case "$ALGO" in
    randomy|conn|bloz|zcd|zmr) ;;
    *) die "--algo tidak dikenal: $ALGO (pilihan: randomy, conn, bloz, zcd, zmr)" ;;
esac

# Sizing hugepages per algo — SATU sumber aturan untuk installer, setup2.sh,
# dan preview wizard (dipanggil lewat --print-hugepages). Jangan duplikasi
# angka ini di skrip lain supaya preview dan installer tidak bisa berbeda.
# Angka pool: randomy full 288 halaman (dataset 264 + cache 256 MB = 520 MB ->
# 260 halaman, spec 288), bloz/conn/zcd/zmr full 1200 (dataset 2080 + cache
# 256 MB), light 128 (cache 256 MB), none 0. Tier: full -> light -> none.
# Syarat tier full: miner HARUS benar-benar memilih mode full setelah pool
# dibentuk — usable setelah reservasi >= dataset+cache+256MB (ambang
# Config::autoDetect). Container -> none.
hugepages_for() {
    _hp_algo=$1
    _hp_avail=$(awk '/^MemAvailable:/ {print int($2/1024)}' /proc/meminfo)
    [ -n "$_hp_avail" ] || _hp_avail=$(awk '/^MemFree:/ {print int($2/1024)}' /proc/meminfo)
    HP_AVAIL_MB=${_hp_avail:-0}
    # _hp_need = ambang mode full milik miner ITU SENDIRI (Config::autoDetect:
    # dataset + cache + overhead 256MB). Sizing harus menghormatinya, kalau
    # tidak host 3,4-5 GB diberi pool 1200 halaman lalu miner tetap memilih
    # LIGHT — 2,4 GB terbuang untuk mode yang sama lambatnya.
    case "$_hp_algo" in
        randomy) _hp_full=288;  _hp_need=776 ;;   # dataset 264 + cache 256 + 256
        *)       _hp_full=1200; _hp_need=2592 ;; # dataset 2080 + cache 256 + 256
    esac
    _hp_light=128
    HP_MODE=none
    HP_PAGES=0
    # HP_MANAGED: apakah installer BOLEH mengelola pool hugepage host ini.
    # Container = 0 (pool milik host kernel; hasil "0 halaman" di sana berarti
    # "jangan sentuh", BUKAN "bebaskan pool").
    HP_MANAGED=1
    # Container: vm.nr_hugepages milik host kernel, biasanya EPERM. Cek exit
    # code --container lebih lengkap daripada daftar nama (lxc-libvirt, rkt,
    # proot, pouch, ... bisa lolos daftar).
    if systemd-detect-virt --container -q 2>/dev/null; then
        HP_MANAGED=0
        return 0
    fi
    _hp_virt=$(systemd-detect-virt 2>/dev/null || true)
    case "$_hp_virt" in
        lxc*|openvz|docker|podman|rkt|proot|pouch|container-other|wsl|systemd-nspawn)
            HP_MANAGED=0
            return 0 ;;
    esac
    _hp_total=$(awk '/^HugePages_Total:/ {print $2}' /proc/meminfo)
    _hp_total=${_hp_total:-0}
    # Hook uji: override nilai host supaya semua cabang bisa diuji deterministik
    # (dipakai tes di fl; tidak mengubah perilaku tanpa env ini).
    [ -n "${XCB_SIZING_AVAIL_MB:-}" ] && HP_AVAIL_MB=$XCB_SIZING_AVAIL_MB
    [ -n "${XCB_SIZING_TOTAL_PAGES:-}" ] && _hp_total=$XCB_SIZING_TOTAL_PAGES
    # usable SETELAH pool dibentuk = MemAvailable + halaman yang dilepas/ditahan
    # pool saat ini. Halaman yang sudah dipesan tidak terhitung di
    # MemAvailable, jadi rumus ini sekaligus menghitung ulang kasus reinstall
    # (pool lama tidak menurunkan tier) dan kasus pool kebesaran (mengecil ke
    # 128 justru membebaskan RAM untuk miner).
    _hp_usable_full=$((HP_AVAIL_MB + 2 * (_hp_total - _hp_full)))
    _hp_usable_none=$((HP_AVAIL_MB + 2 * _hp_total))
    _hp_usable_light=$((HP_AVAIL_MB + 2 * (_hp_total - _hp_light)))
    if [ "$_hp_usable_full" -ge "$_hp_need" ]; then
        # Miner mode full + dataset di hugepages (terbaik).
        HP_MODE=full
        HP_PAGES=$_hp_full
    elif [ "$_hp_usable_none" -ge "$_hp_need" ]; then
        # Miner akan mode FULL tapi pool hugepage penuh tidak muat. Hugepages
        # mode full bersifat ALL-OR-NOTHING (miner butuh dataset+cache —
        # 2336MB untuk bloz/conn/zcd/zmr — atau tidak sama sekali), jadi 128
        # halaman tidak menghasilkan apa-apa dan hanya membuang RAM. Minta 0:
        # dataset jatuh ke page 4K dengan seluruh RAM tersedia. (Kasus host
        # ~4 GB: live-test 2026-12-06 memasang 128 halaman yang tidak dipakai.)
        HP_MODE=none
        HP_PAGES=0
    elif [ "$_hp_usable_light" -ge 512 ]; then
        # Miner mode LIGHT: 128 halaman = cache 256MB di hugepages.
        HP_MODE=light
        HP_PAGES=$_hp_light
    fi
    return 0
}

# Bebaskan pool hugepage yang TIDAK berguna (sizing memilih 0 halaman).
# Dipanggil SETELAH miner lama di-stop dan SEBELUM miner baru di-start —
# urutan ini penting: autoDetect membaca RAM saat startup, jadi pool harus
# sudah dilepas sebelum miner baru memilih mode. Hanya menyentuh pool milik
# kami (conf ada) atau yang sepenuhnya bebas; pool yang dipakai workload lain
# dibiarkan dengan peringatan.
release_useless_hugepages() {
    # Conf milik installer SELALU dihapus pada jalur 0 halaman — termasuk saat
    # runtime pool sudah kosong (admin mungkin sudah membebaskannya manual);
    # kalau tidak, conf menghidupkan lagi pool itu saat boot berikutnya.
    _ru_owned=0
    if [ -f "$SYSCTL_CONF" ]; then
        _ru_owned=1
        rm -f "$SYSCTL_CONF"
        log "hugepages: konfigurasi ${SYSCTL_CONF} dihapus (sizing memilih 0 halaman)"
    fi
    _ru_total=$(awk '/^HugePages_Total:/ {print $2}' /proc/meminfo)
    _ru_free=$(awk '/^HugePages_Free:/ {print $2}' /proc/meminfo)
    _ru_total=${_ru_total:-0}
    _ru_free=${_ru_free:-0}
    [ "$_ru_total" -gt 0 ] || return 0
    if [ "$_ru_owned" -eq 0 ] && [ "$_ru_free" -ne "$_ru_total" ]; then
        log "PERINGATAN: pool hugepages ${_ru_total} halaman dipakai pihak lain (free ${_ru_free}) - tidak disentuh; RAM itu tidak kembali ke miner"
        return 0
    fi
    if sysctl -q -w vm.nr_hugepages=0 2>/dev/null; then
        log "hugepages: pool ${_ru_total} halaman dibebaskan (vm.nr_hugepages=0 - melepas SELURUH pool hugepages host, state global)"
    else
        log "PERINGATAN: runtime pool hugepages tidak bisa direset (cek: sysctl vm.nr_hugepages)"
    fi
}

# Query murni: keluar SEBELUM cek root dan cek artefak — dipanggil wizard untuk
# preview tanpa menyentuh host.
if [ "$PRINT_HUGE" -eq 1 ]; then
    hugepages_for "$ALGO"
    printf 'pages=%s mode=%s memavailable=%s\n' "$HP_PAGES" "$HP_MODE" "$HP_AVAIL_MB"
    exit 0
fi

if [ "$DRY" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    die "jalankan sebagai root: sudo $0 ..."
fi

# Satu instalasi per host: dua run yang tumpang tindih bisa berbagi direktori
# backup yang sama (resolusi detik) dan saling menyilang manifest files.list,
# sehingga rollback tidak lagi memulihkan satu keadaan yang utuh.
if [ "$DRY" -eq 0 ] && command -v flock >/dev/null 2>&1; then
    exec 9>/run/xcb-install.lock
    flock -n 9 || die "instalasi lain sedang berjalan (lock /run/xcb-install.lock)"
fi

# Preflight systemd: install.sh memasang unit; host non-systemd (container/init
# lain) akan mati di daemon-reload SETELAH file ditulis. Berhenti di sini,
# sebelum ada pun yang disentuh. /run/systemd/system adalah penanda sd_booted()
# dan tetap terbaca walau hidepid=2 menyembunyikan PID 1.
if [ ! -d /run/systemd/system ]; then
    if [ "$DRY" -eq 1 ]; then
        log "PERINGATAN: systemd tidak berjalan sebagai init — instalasi nyata akan gagal di sini"
    else
        die "systemd tidak berjalan sebagai init (PID 1) — jalankan binary langsung, mis.:
  ./xcb -a ${ALGO} -o <pool> -u <wallet>.<worker> --tls"
    fi
fi

# Default pool per backend kalau --pool tidak diberikan. randomy tidak punya
# default: pool XCB yang dipakai fleet berpindah-pindah (CatchThatRabbit,
# rabbitminer, luckypool), jadi menebak satu alamat hanya akan membuat miner
# login ke pool yang salah.
if [ -z "$POOL" ]; then
    case "$ALGO" in
        conn) POOL="eu.rplant.xyz:17194" ;;
        bloz) POOL="eu.rplant.xyz:7170" ;;
        zcd)  POOL="randomx.rplant.xyz:17197" ;;
        zmr)  POOL="stratum-eu.rplant.xyz:7135" ;;
        randomy) die "--algo randomy butuh --pool HOST:PORT (tidak ada default)" ;;
    esac
fi

[ "$(uname -s)" = "Linux" ] || die "skrip ini hanya untuk Linux"
[ "$(uname -m)" = "x86_64" ] || die "binary hanya tersedia untuk x86_64"

grep -qw avx2 /proc/cpuinfo || log "PERINGATAN: CPU tidak melaporkan avx2; hashrate akan rendah"
grep -qw aes /proc/cpuinfo || log "PERINGATAN: CPU tidak melaporkan aes; hashrate akan rendah"

MEM_MB=$(awk '/^MemTotal:/ {print int($2/1024)}' /proc/meminfo)
[ "$MEM_MB" -ge 3500 ] || log "PERINGATAN: RAM ${MEM_MB}MB; mode full butuh 2592MB + overhead"

if [ -z "$THREADS" ]; then
    THREADS=$(nproc 2>/dev/null || echo 1)
fi
case "$THREADS" in
    ''|*[!0-9]*) die "--threads harus angka" ;;
esac

WORK=""
cleanup() {
    if [ -n "$WORK" ]; then
        rm -rf "$WORK"
    fi
}
# Trap bawaan hanya menjalankan cleanup lalu MELANJUTKAN instalasi, sehingga
# SIGINT/SIGTERM tidak menghentikan langkah yang menulis ke host. Handler ini
# membersihkan lalu keluar; sinyal berikutnya diabaikan selama cleanup.
on_signal() {
    trap '' INT TERM
    trap - EXIT
    cleanup
    exit "$1"
}
trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

if [ -n "$TAG" ]; then
    command -v curl >/dev/null 2>&1 || die "curl tidak ditemukan"
    if [ "$TAG" = "latest" ]; then
        TAG=$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" \
            | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
        [ -n "$TAG" ] || die "tidak bisa membaca tag rilis terbaru"
        log "rilis terbaru: ${TAG}"
    fi
    FILE="xcb-${TAG}-linux-x86_64.tar.gz"
    URL="https://github.com/${REPO}/releases/download/${TAG}"
    WORK=$(mktemp -d)
    log "mengunduh ${FILE}"
    curl -fsSL -o "${WORK}/${FILE}" "${URL}/${FILE}"
    curl -fsSL -o "${WORK}/${FILE}.sha256" "${URL}/${FILE}.sha256"
    ( cd "$WORK" && sha256sum -c "${FILE}.sha256" ) || die "checksum tarball tidak cocok"
    tar -xzf "${WORK}/${FILE}" -C "$WORK"
    SRC="$WORK"
    # Gate konten untuk jalur unduh: tolak payload layout lama SEBELUM binary
    # dipasang (v1.0.0 memuat librandomx_v2.so dan pernah terpasang sebagai sysd
    # sebelum gagal di langkah berikutnya). Gate berbasis ISI, bukan nomor versi
    # — CMakeLists.txt hardcode PROJECT_VERSION 1.0.0, jadi nomor tag tidak
    # mencerminkan isi binary.
    [ -f "${SRC}/xcb" ] || die "payload tidak memuat xcb"
    [ -f "${SRC}/libsyscache.so" ] || die "payload tidak memuat libsyscache.so (tarball layout lama?)"
    [ ! -f "${SRC}/librandomx_v2.so" ] || die "payload memuat librandomx_v2.so — tarball layout lama tidak didukung; build dari source"
    [ -f "${SRC}/SHA256SUMS" ] || die "payload tidak memuat SHA256SUMS"
    ( cd "$SRC" && sha256sum -c SHA256SUMS ) || die "checksum isi tarball tidak cocok"
    # VERSION vs tag = PERINGATAN saja: tanpa assert CI yang menjaga
    # PROJECT_VERSION, gate fatal akan menolak build yang sebenarnya bagus.
    if [ -f "${SRC}/VERSION" ]; then
        VNUM=$(sed -n 's/^xcb \([^ ]*\).*/\1/p' "${SRC}/VERSION" | head -n 1)
        WANT="${TAG#v}"
        if [ -z "$VNUM" ]; then
            log "PERINGATAN: format VERSION tidak dikenal: $(head -n 1 "${SRC}/VERSION")"
        elif [ "$VNUM" != "$WANT" ]; then
            log "PERINGATAN: VERSION ($VNUM) tidak cocok dengan tag ($WANT)"
        fi
    else
        log "PERINGATAN: payload tanpa VERSION"
    fi
    # apply.sh OPSIONAL di jalur ini: tarball rilis 5-file tidak memuatnya.
    if [ -f "${SRC}/apply.sh" ]; then
        HAVE_APPLY=1
    elif [ -f "${BIN_DIR}/sysd-apply" ]; then
        # Jangan klaim "tidak dipasang" kalau host masih punya tool lama —
        # laporkan apa adanya: ada, tapi tidak diperbarui payload ini.
        log "PERINGATAN: apply.sh tidak ada di payload - tool rollback lama di"
        log "PERINGATAN: ${BIN_DIR}/sysd-apply tetap terpasang (tidak diperbarui)"
    else
        log "PERINGATAN: apply.sh tidak ada di payload - tool rollback (sysd-apply)"
        log "PERINGATAN: tidak dipasang; pemulihan hanya manual dari ${BACKUP_ROOT}-<stamp>"
    fi
else
    SRC=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
    [ -f "${SRC}/xcb" ] || die "xcb tidak ada di ${SRC}; pakai --version vX.Y.Z"
    [ -f "${SRC}/libsyscache.so" ] || die "libsyscache.so tidak ada di ${SRC}"
    [ -f "${SRC}/SHA256SUMS" ] || die "SHA256SUMS tidak ada di ${SRC}"
    # apply.sh WAJIB di jalur staged (TAG kosong): mati cepat bila lupa disalin
    # — janji "satu perintah rollback/uninstall" melekat pada setiap instalasi
    # terdokumentasi. Aturan penempatannya: jangan pindahkan ke check shared
    # :183 — mematikan `--version` pada tarball 5-file.
    [ -f "${SRC}/apply.sh" ] || die "apply.sh tidak ada di ${SRC}; salin ops/fleet/apply.sh ke staging (lihat docs/kb/runbooks/fresh-vps.md)"
    [ ! -f "${SRC}/librandomx_v2.so" ] || die "payload memuat librandomx_v2.so — layout lama tidak didukung"
    ( cd "$SRC" && sha256sum -c SHA256SUMS ) || die "checksum file tidak cocok"
    HAVE_APPLY=1
fi

[ -f "${SRC}/syscached.service" ] || die "syscached.service tidak ada di ${SRC}; pakai tarball rilis"

# Layout lama menyimpan config di /etc/xcb/miner.env. Kalau yang baru belum
# ada, salin dulu supaya upgrade tidak perlu --wallet lagi; file lama
# dipindahkan ke backup setelah direktori backup dibuat.
if [ ! -f "$CONF" ] && [ -f "$OLD_CONF" ]; then
    run install -d -m 0755 "$CONF_DIR"
    run cp -a "$OLD_CONF" "$CONF"
    run chmod 0600 "$CONF"
    # XCB_TITLE tidak dipakai lagi: nama proses berasal dari nama file binary
    # (sysd), dan build baru menghapus dukungan title spoof.
    run sed -i '/^XCB_TITLE=/d' "$CONF"
    log "migrasi konfigurasi: ${OLD_CONF} -> ${CONF}"
fi

if [ -n "$WALLET" ]; then
    case "$WALLET" in
        ISI_WALLET_CONN|CHANGE_ME) die "wallet masih placeholder" ;;
    esac
    if [ -f "$CONF" ] && [ "$FORCE" -eq 0 ]; then
        die "${CONF} sudah ada; pakai --force untuk menimpa"
    fi
elif [ ! -f "$CONF" ]; then
    die "instalasi baru butuh --wallet (atau sediakan ${CONF})"
fi

if [ -z "$WORKER" ]; then
    WORKER=$(hostname -s 2>/dev/null || hostname)
fi

# Nilai di bawah ditulis ke /etc/sysd/miner.env lewat heredoc; baris baru di
# dalamnya menyisipkan baris environment tambahan ke unit root. Tolak kontrol
# (pola yang sama dengan setup2.sh) sebelum menulis.
check_value() {
    case "$2" in
        *[[:cntrl:]]*) die "$1 mengandung karakter kontrol" ;;
    esac
}
check_value wallet "$WALLET"
check_value worker "$WORKER"
check_value pool "$POOL"

# Algo efektif untuk sizing hugepages: saat upgrade tanpa --wallet, config
# DIPERTAHANKAN dan yang berjalan adalah ALGO dari miner.env — bukan default
# CLI (conn). Sizing dengan algo yang salah bisa mengecilkan pool di bawah
# kebutuhan dataset algo yang benar (mis. randomy 288 vs conn 1200).
EFF_ALGO=$ALGO
if [ -z "$WALLET" ] && [ -f "$CONF" ]; then
    _cfg_algo=$(sed -n 's/^[[:space:]]*ALGO[[:space:]]*=[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$CONF" | tail -n 1)
    case "$_cfg_algo" in
        randomy|conn|bloz|zcd|zmr)
            EFF_ALGO=$_cfg_algo
            [ "$EFF_ALGO" = "$ALGO" ] || log "algo dari ${CONF}: ${EFF_ALGO} (dipakai untuk sizing hugepages)" ;;
    esac
fi

if [ "$NO_HUGE" -eq 0 ]; then
    hugepages_for "$EFF_ALGO"
    if [ "$HP_PAGES" -eq 0 ]; then
        log "hugepages: dilewati (${HP_MODE}, RAM bebas ${HP_AVAIL_MB}MB) - dataset jatuh ke page 4K (HR -20-30%)"
        # Pool yang ada tidak berguna di kasus ini (hugepages mode full
        # all-or-nothing; mode light tidak dipilih). Pembebasannya dilakukan
        # SEBELUM miner baru di-start (stop dulu, lihat release_useless_hugepages)
        # supaya autoDetect melihat RAM yang sudah kembali. Tidak berlaku di
        # container (HP_MANAGED=0 — pool milik host kernel).
        if [ "$DRY" -eq 1 ] && [ "${HP_MANAGED:-1}" -eq 1 ]; then
            [ -f "$SYSCTL_CONF" ] && printf '[dry-run] hapus %s (sizing memilih 0 halaman)\n' "$SYSCTL_CONF"
            printf '[dry-run] stop miner lama lalu bebaskan pool hugepages (vm.nr_hugepages=0) SEBELUM start miner baru\n'
        fi
    elif [ "$DRY" -eq 1 ]; then
        printf '[dry-run] tulis %s (vm.nr_hugepages=%s, vm.max_map_count=262144) lalu terapkan langsung\n' "$SYSCTL_CONF" "$HP_PAGES"
    else
        printf 'vm.nr_hugepages=%s\nvm.max_map_count=262144\n' "$HP_PAGES" > "$SYSCTL_CONF"
        # Terapkan DUA kunci ini langsung. JANGAN kembali ke `sysctl --system`:
        # perintah itu mengevaluasi SEMUA file sysctl milik image dan abort di
        # bawah set -eu pada key yang tidak dikenal (net.core.default_qdisc)
        # atau EPERM (vm.mmap_min_addr di container) - mematikan instalasi
        # sebelum backup/binary/unit sempat jalan.
        if sysctl -q -w "vm.nr_hugepages=${HP_PAGES}" 2>/dev/null &&
           sysctl -q -w vm.max_map_count=262144 2>/dev/null; then
            GOT=$(awk '/^HugePages_Total:/ {print $2}' /proc/meminfo)
            if [ "$GOT" = "$HP_PAGES" ]; then
                log "hugepages: ${GOT} halaman (${HP_MODE})"
            else
                log "PERINGATAN: hugepages terpasang ${GOT}/${HP_PAGES} - dataset jatuh ke page 4K (HR -20-30%)"
            fi
        else
            log "PERINGATAN: host menolak sysctl hugepages (container/EPERM) - dataset jatuh ke page 4K (HR -20-30%)"
        fi
    fi
fi

STAMP=$(date -u +%Y%m%d-%H%M%S)
BACKUP="${BACKUP_ROOT}-${STAMP}"

# backup_file SRC — salin ke $BACKUP dan catat di files.list dengan format yang
# SAMA dengan apply.sh (backupfilename<TAB>tujuan<TAB>mode), supaya
# `sysd-apply rollback` menemukan dan memulihkan backup dari installer ini juga.
backup_file() {
    _bf_src=$1
    _bf_name=$(basename "$_bf_src")
    if [ "$DRY" -eq 1 ]; then
        printf '[dry-run] backup %s -> %s/%s + files.list\n' "$_bf_src" "$BACKUP" "$_bf_name"
        return 0
    fi
    _bf_mode=$(stat -c %a -- "$_bf_src") || die "stat $_bf_src gagal"
    run cp -a -- "$_bf_src" "${BACKUP}/${_bf_name}"
    printf '%s\t%s\t%s\n' "$_bf_name" "$_bf_src" "$_bf_mode" >> "${BACKUP}/files.list"
}

NEED_BACKUP=0
for f in "$BIN" "$LIB" "$UNIT" "$CONF" "$OLD_CONF" "$OLD_HIDE_UNIT" \
         "${BIN_DIR}/sysd-apply" /usr/local/bin/xcb /usr/local/bin/librandomx_v2.so; do
    if [ -f "$f" ]; then NEED_BACKUP=1; fi
done
if [ "$NEED_BACKUP" -eq 1 ]; then
    # Backup di /root: file di /usr/local/bin masih bisa dibaca user lain dan
    # akan mengungkap binary lama.
    run install -d -m 0700 "$BACKUP"
    for f in "$BIN" "$LIB" "$UNIT" "$CONF" "$OLD_HIDE_UNIT" "${BIN_DIR}/sysd-apply"; do
        if [ -f "$f" ]; then
            backup_file "$f"
        fi
    done
    for f in "$OLD_CONF" /usr/local/bin/xcb /usr/local/bin/librandomx_v2.so; do
        if [ -f "$f" ]; then
            # Nama file backup diberi akhiran .old; tujuan di manifest tetap
            # path asli, jadi rollback mengembalikannya ke tempatnya.
            _bf_base=$(basename "$f")
            if [ "$DRY" -eq 1 ]; then
                printf '[dry-run] backup %s -> %s/%s.old + files.list\n' "$f" "$BACKUP" "$_bf_base"
            else
                _bf_mode=$(stat -c %a -- "$f") || die "stat $f gagal"
                run cp -a "$f" "${BACKUP}/${_bf_base}.old"
                printf '%s\t%s\t%s\n' "${_bf_base}.old" "$f" "$_bf_mode" >> "${BACKUP}/files.list"
            fi
        fi
    done
    # Backup dari installer lama (xcb.bak-*) juga world-readable. Sengaja tidak
    # masuk files.list: file sampah, rollback tidak boleh mengembalikannya.
    for f in /usr/local/bin/xcb.bak-* /usr/local/bin/librandomx_v2.so.bak-*; do
        if [ -e "$f" ]; then
            run mv "$f" "${BACKUP}/"
        fi
    done
    log "backup: ${BACKUP} (manifest files.list; rollback: sysd-apply rollback)"
fi

run install -d -m 0755 "$BIN_DIR"
# 0750: hanya root yang bisa membaca binary. Nama file menentukan comm, exe,
# dan _EXE di journal — tidak ada title spoof yang bisa menimbulkan anomali.
run install -m 0750 "${SRC}/xcb" "$BIN"
run install -m 0640 "${SRC}/libsyscache.so" "$LIB"
if [ -f "${SRC}/VERSION" ]; then
    run install -m 0600 "${SRC}/VERSION" "${BIN_DIR}/VERSION"
fi
# Tool rollback/uninstall (apply.sh) dipasang ke path stabil: direktori payload
# bisa dibersihkan (trap) setelah instalasi selesai, jadi tool rollback tidak
# boleh hanya hidup di sana. Hanya dipasang bila ada di payload — jalur
# --version dengan tarball 5-file tetap jalan (lihat peringatan di atas).
if [ "$HAVE_APPLY" -eq 1 ]; then
    run install -m 0750 "${SRC}/apply.sh" "${BIN_DIR}/sysd-apply"
fi

# Tidak ada wrapper: Config membaca ALGO/WORKER/THREADS/POOL/WALLET/CONN_POOL
# langsung dari EnvironmentFile, dan memecah suffix ".worker" dari WALLET
# sendiri. ExecStart di unit menunjuk langsung ke /usr/local/sbin/sysd.

if [ -n "$WALLET" ]; then
    run install -d -m 0755 "$CONF_DIR"
    if [ "$DRY" -eq 1 ]; then
        printf '[dry-run] tulis %s (0600)\n' "$CONF"
    else
        (
            umask 077
            cat > "$CONF" <<EOF
ALGO=${ALGO}
# POOL dipakai backend randomy/bloz/zcd/zmr (Config butuh POOL + WALLET untuk
# membentuk pool); CONN_POOL tetap ditulis untuk algo conn dan unit lama.
POOL=${POOL}
CONN_POOL=${POOL}
WALLET=${WALLET}
WORKER=${WORKER}
THREADS=${THREADS}
EOF
        )
        chmod 0600 "$CONF"
        log "konfigurasi: ${CONF} (algo ${ALGO}, pool ${POOL}, worker ${WORKER}, ${THREADS} thread)"
    fi
fi

run install -m 0644 "${SRC}/syscached.service" "$UNIT"

# hidepid=2: non-root tidak melihat proses user lain di /proc, termasuk miner.
# Drop-in memastikan remount /proc selesai sebelum syscached start.
run install -d -m 0755 "$(dirname "$HIDE_DROPIN")"
if [ "$DRY" -eq 1 ]; then
    printf '[dry-run] tulis %s (0644)\n' "$HIDE_UNIT"
    printf '[dry-run] tulis %s (0644)\n' "$HIDE_DROPIN"
else
    cat > "$HIDE_UNIT" <<'EOF'
[Unit]
Description=Hide other users' processes in /proc
DefaultDependencies=no
After=local-fs.target
Before=syscached.service

[Service]
Type=oneshot
ExecStart=/bin/mount -o remount,hidepid=2 /proc
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 "$HIDE_UNIT"
    cat > "$HIDE_DROPIN" <<'EOF'
[Unit]
Wants=sysd-proc-hidepid.service
After=sysd-proc-hidepid.service
EOF
    chmod 0644 "$HIDE_DROPIN"
    log "hidepid: ${HIDE_UNIT} + ${HIDE_DROPIN}"
fi

if [ "$DRY" -eq 0 ]; then
    systemctl daemon-reload

    # Unit hidepid lama masih ada: matikan lalu hapus, supaya tidak ada dua
    # unit remount /proc dengan nama berbeda.
    if [ -f "$OLD_HIDE_UNIT" ]; then
        systemctl disable --now xcb-proc-hidepid.service 2>/dev/null || true
        rm -f "$OLD_HIDE_UNIT"
        log "unit hidepid lama dihapus: ${OLD_HIDE_UNIT}"
    fi

    # Deskripsi unit hugepages lama menyebut algoritma ("RandomX ..."); ganti
    # ke nama netral. Unit ini dibuat di luar installer, perbaiki kalau ada.
    if [ -f "$HUGE_UNIT" ] && grep -q RandomX "$HUGE_UNIT"; then
        [ -d "$BACKUP" ] || install -d -m 0700 "$BACKUP"
        cp -a "$HUGE_UNIT" "${BACKUP}/$(basename "$HUGE_UNIT")"
        sed -i 's/^Description=.*/Description=Allocate hugepages for sysd/' "$HUGE_UNIT"
        systemctl daemon-reload
        log "hugepages: Description diganti di ${HUGE_UNIT} (backup: ${BACKUP})"
    fi

    systemctl enable sysd-proc-hidepid.service >/dev/null 2>&1 || true
    systemctl start sysd-proc-hidepid.service || true
    systemctl enable "$SVC" >/dev/null 2>&1 || true

    OLD_PID=$(systemctl show -p MainPID --value "$SVC" 2>/dev/null || echo 0)
    case "$OLD_PID" in ''|*[!0-9]*) OLD_PID=0 ;; esac

    # Hint rollback DICETAK SEBELUM restart: kalau restart gagal, set -e
    # berhenti tepat di bawah dan pesan ini yang menuntun pemulihan.
    if [ "$HAVE_APPLY" -eq 1 ]; then
        log "rollback: ${BIN_DIR}/sysd-apply rollback (atau ${BIN_DIR}/sysd-apply uninstall)"
    elif [ -d "$BACKUP" ]; then
        log "rollback manual dari ${BACKUP}: kembalikan sysd, libsyscache.so, syscached.service lalu systemctl daemon-reload && systemctl restart ${SVC}"
    fi

    START_TS=$(date +%s)
    # Hint rollback untuk pesan gagal: instalasi TANPA backup (host baru) tidak
    # punya keadaan lama untuk dipulihkan — uninstall adalah rollback yang jujur.
    if [ -d "$BACKUP" ]; then
        ROLLBACK_HINT="${BIN_DIR}/sysd-apply rollback (backup ${BACKUP})"
    else
        ROLLBACK_HINT="${BIN_DIR}/sysd-apply uninstall (instalasi baru - tidak ada backup untuk dipulihkan)"
    fi
    # Saat sizing memilih 0 halaman, pool lama harus dilepas SEBELUM miner baru
    # di-start: Config::autoDetect membaca MemAvailable saat startup — kalau
    # pool masih menahan RAM, miner memilih LIGHT dan TETAP light setelah pool
    # dilepas (autoDetect tidak dijalankan ulang). Stop dulu supaya halaman
    # miner lama ikut lepas, baru bebaskan pool, lalu restart (= start) dengan
    # RAM penuh. Hanya saat hugepages dikelola (--no-hugepages = jangan sentuh;
    # HP_MANAGED=0 di container = pool milik host, jangan disentuh).
    if [ "$NO_HUGE" -eq 0 ] && [ "${HP_PAGES:-0}" -eq 0 ] && [ "${HP_MANAGED:-1}" -eq 1 ]; then
        systemctl stop "$SVC" 2>/dev/null || true
        release_useless_hugepages
    fi
    systemctl restart "$SVC" || die "restart ${SVC} gagal - cek journalctl -u ${SVC} -n 30; rollback: ${ROLLBACK_HINT}"

    # Assert restart: MainPID BARU + is-active + jendela journal bersih (marker
    # login + Dataset siap dari proses baru, tanpa baris crash-loop). NRestarts
    # hanya informasional — semantik counter di sekitar restart manual berbeda
    # antara systemd 249/255, jangan jadikan kriteria.
    sleep 2
    ACTIVE=$(systemctl is-active "$SVC" 2>/dev/null || true)
    NEW_PID=$(systemctl show -p MainPID --value "$SVC" 2>/dev/null || echo 0)
    case "$NEW_PID" in ''|*[!0-9]*) NEW_PID=0 ;; esac
    log "NRestarts: $(systemctl show -p NRestarts --value "$SVC" 2>/dev/null || echo '?') (informasional)"
    ASSERT_FAIL=""
    [ "$ACTIVE" = "active" ] || ASSERT_FAIL="${ASSERT_FAIL}; service ${ACTIVE:-?}"
    if [ "$NEW_PID" -eq 0 ]; then
        ASSERT_FAIL="${ASSERT_FAIL}; MainPID 0"
    elif [ "$OLD_PID" -gt 0 ] && [ "$NEW_PID" = "$OLD_PID" ]; then
        ASSERT_FAIL="${ASSERT_FAIL}; MainPID tidak berubah (${NEW_PID}) — service tidak benar-benar restart"
    fi

    # Marker readiness (login + 'Dataset siap') dicetak lewat lg::info — tidak
    # akan muncul sama sekali kalau config yang DIPERTAHANKAN menekan level
    # info (LOG_LEVEL=warn/error di miner.env). Cek efektifnya dulu: upgrade
    # yang sehat jangan sampai menunggu 120 detik lalu dilaporkan gagal karena
    # marker yang memang tidak akan pernah tercetak.
    SKIP_MARKERS=0
    _lv=$(sed -n 's/^[[:space:]]*LOG_LEVEL[[:space:]]*=[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$CONF" 2>/dev/null | tail -n 1)
    case "$_lv" in
        warn|error)
            SKIP_MARKERS=1
            log "PERINGATAN: LOG_LEVEL=${_lv} di ${CONF} menekan baris info -"
            log "PERINGATAN: marker login/Dataset siap tidak diverifikasi (cek journal manual)" ;;
    esac

    # Poll jendela journal sampai DUA marker lengkap atau batas habis. Marker
    # dicek dari proses BARU (_PID) supaya baris proses lama yang berhenti saat
    # restart tidak dihitung sebagai bukti. Jangan break pada 'Dataset siap'
    # saja: untuk randomy dataset diinisialisasi SEBELUM login pool, jadi
    # assert login akan gagal padahal login sedang dalam perjalanan.
    if [ "$SKIP_MARKERS" -eq 1 ]; then
        DEADLINE=$(( $(date +%s) + 20 ))
    else
        DEADLINE=$(( $(date +%s) + 120 ))
    fi
    J=""
    JPID=""
    while :; do
        J=$(journalctl -u "$SVC" --since "@$START_TS" --no-pager -o cat 2>/dev/null || true)
        JPID=$(journalctl -u "$SVC" _PID="$NEW_PID" --since "@$START_TS" --no-pager -o cat 2>/dev/null || true)
        # Sapuan crash hanya untuk segmen SETELAH "Started" instance baru —
        # baris crash-loop instance LAMA yang mati saat restart (alasan umum
        # mengulang instalasi) tidak boleh menjatuhkan verifikasi instance baru.
        JSCAN=$(printf '%s\n' "$J" | awk '{ if ($0 ~ /^Started /) n = NR; lines[NR] = $0 } END { s = (n ? n : 1); for (i = s; i <= NR; i++) print lines[i] }')
        if [ "$SKIP_MARKERS" -eq 0 ] &&
           printf '%s\n' "$JPID" | grep -qiE 'authorized as|login pool ok|pool login ok|mining solo' &&
           printf '%s\n' "$JPID" | grep -q 'Dataset siap'; then
            break
        fi
        if printf '%s\n' "$JSCAN" | grep -qE 'Failed to start|Failed with result|start-limit|Scheduled restart job'; then break; fi
        [ "$(date +%s)" -ge "$DEADLINE" ] && break
        sleep 3
    done
    if printf '%s\n' "$JSCAN" | grep -qE 'Failed to start|Failed with result|start-limit|Scheduled restart job'; then
        ASSERT_FAIL="${ASSERT_FAIL}; journal: proses gagal/crash-loop"
    fi
    if [ "$SKIP_MARKERS" -eq 0 ]; then
        JPID=$(journalctl -u "$SVC" _PID="$NEW_PID" --since "@$START_TS" --no-pager -o cat 2>/dev/null || true)
        # 'mining solo' = jalur solo CONN (ConnMiner) yang tidak pernah
        # melakukan login pool — kesiapannya diwakili baris itu.
        printf '%s\n' "$JPID" | grep -qiE 'authorized as|login pool ok|pool login ok|mining solo' ||
            ASSERT_FAIL="${ASSERT_FAIL}; marker login tidak muncul"
        printf '%s\n' "$JPID" | grep -q 'Dataset siap' ||
            ASSERT_FAIL="${ASSERT_FAIL}; marker Dataset siap tidak muncul"
    fi

    if [ -n "$ASSERT_FAIL" ]; then
        printf '%s\n' "--- journal ${SVC} (jendela verifikasi) ---" >&2
        printf '%s\n' "$J" | tail -n 20 >&2
        die "verifikasi restart gagal:${ASSERT_FAIL#;} - rollback: ${ROLLBACK_HINT}"
    fi
    if [ "$SKIP_MARKERS" -eq 1 ]; then
        log "verifikasi: MainPID ${OLD_PID}->${NEW_PID}, active (marker dilewati, LOG_LEVEL=${_lv})"
    else
        log "verifikasi: MainPID ${OLD_PID}->${NEW_PID}, active, marker login + Dataset siap OK"
    fi

    # Layout lama: binary world-readable di /usr/local/bin — dihapus hanya
    # SETELAH restart terverifikasi, supaya kegagalan di tengah tidak
    # meninggalkan unit lama tanpa binary (jendela rusak yang dulu ada karena
    # penghapusan sebelum daemon-reload/restart).
    if [ -f /usr/local/bin/xcb ]; then
        rm -f /usr/local/bin/xcb /usr/local/bin/librandomx_v2.so
        log "layout lama dihapus: /usr/local/bin/xcb (+ librandomx_v2.so)"
    fi

    log "status: ${ACTIVE}"
    log "cek log: journalctl -u ${SVC} -n 30 --no-pager"
    log "cek proses: ps -eo pid,ppid,comm,args | grep -E '[s]ysd'"
    log "cek hidepid: grep ' /proc ' /proc/mounts | grep -o 'hidepid=[a-z0-9]*'"
    if [ "$HAVE_APPLY" -eq 1 ]; then
        log "rollback/uninstall: ${BIN_DIR}/sysd-apply rollback | ${BIN_DIR}/sysd-apply uninstall (backup ${BACKUP})"
    else
        log "tool rollback TIDAK terpasang (payload tanpa apply.sh) — pemulihan manual dari ${BACKUP}"
    fi
    if [ "$VACUUM" -eq 1 ]; then
        log "PERINGATAN: --vacuum-journal menghapus SEMUA riwayat journald di"
        log "PERINGATAN: host ini (semua unit, bukan hanya miner). Diperlukan"
        log "PERINGATAN: karena entri sebelum build redaksi wallet memuat wallet mentah."
        log "journal sebelum: $(journalctl --disk-usage)"
        journalctl --rotate
        journalctl --vacuum-time=1s
        log "journal sesudah: $(journalctl --disk-usage)"
    fi
else
    if [ "$VACUUM" -eq 1 ]; then
        printf '[dry-run] journalctl --rotate\n'
        printf '[dry-run] journalctl --vacuum-time=1s\n'
    fi
    log "dry-run selesai; tidak ada perubahan"
fi
