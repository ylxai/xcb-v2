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

# Variabel sementara selalu dimulai kosong: lingkungan pemanggil tidak boleh
# bisa menunjuk file yang nanti dihapus trap.
tmp=
pre=

usage() {
    cat <<'EOF'
Pakai:
  sh coin-switch.sh switch --algo randomy|bloz --pool HOST:PORT --wallet ADDRESS \
      --hosts FILE --canary WORKER [--dry-run]
  sh coin-switch.sh rollback --hosts FILE --stamp STAMP [--only WORKER] [--dry-run]
  sh coin-switch.sh verify-bloz --wallet ADDRESS --workers FILE \
      [--max-age SECONDS] [--sample-interval SECONDS]

Inventory satu baris per host: WORKER|SSH_DESTINATION[|VIA]. VIA diisi alias
gateway untuk worker yang hanya bisa dijangkau dari gateway (ssh bersarang,
kunci gateway yang dipakai); kosongkan untuk host yang bisa dihubungi langsung.
Jangan jalankan dengan sudo lokal.
EOF
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
valid_atom() { case $1 in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac; }
valid_wallet() { case $1 in ''|*[!a-zA-Z0-9]*) return 1 ;; esac; }

valid_pool() {
    case $1 in *:*) ;; *) return 1 ;; esac
    _vp_host=${1%:*}
    _vp_port=${1##*:}
    [ -n "$_vp_host" ] || return 1
    case $_vp_host in *[!a-zA-Z0-9.-]*) return 1 ;; esac
    case $_vp_port in ''|*[!0-9]*) return 1 ;; esac
    _vp_port=$(printf '%s' "$_vp_port" | sed 's/^0*//')
    [ -n "$_vp_port" ] || return 1
    # Di atas 5 digit, `[` bisa error dan jatuh ke return 0.
    [ "${#_vp_port}" -le 5 ] || return 1
    if [ "$_vp_port" -lt 1 ] || [ "$_vp_port" -gt 65535 ]; then
        return 1
    fi
    return 0
}

valid_epoch() {
    case $1 in ''|*[!0-9]*) return 1 ;; esac
    [ "${#1}" -le 10 ] || return 1
    return 0
}

redact_wallet() {
    if [ "${#1}" -lt 12 ]; then
        printf '***\n'
        return 0
    fi
    printf '%s\n' "$1" | sed 's/^\(......\).*\(....\)$/\1...\2/'
}

# ---------------------------------------------------------------- sisi host

miner_pid() {
    pid_out=$(sudo -n systemctl show -p MainPID --value "$SVC" 2>/dev/null) || return 1
    case $pid_out in ''|*[!0-9]*) return 1 ;; esac
    printf '%s\n' "$pid_out"
}

miner_count() {
    ps_out=$(sudo -n ps -eo comm= 2>/dev/null) || return 1
    printf '%s\n' "$ps_out" | awk '$1 == "sysd" || $1 == "xcb" { n++ } END { print n+0 }'
}

lock_acquire() {
    sudo -n mkdir "$SWITCH_ROOT.lock" 2>/dev/null ||
        die "lock $SWITCH_ROOT.lock masih ada (operasi lain atau sisa crash); periksa, lalu hapus manual bila yakin tidak ada operasi lain"
    # Lock hanya dilepas lewat EXIT, sekali. Sinyal harus menghentikan proses:
    # trap tanpa exit akan melepas lock sambil operasi terus berjalan.
    trap 'sudo -n rmdir "$SWITCH_ROOT.lock" 2>/dev/null || true' EXIT
    trap 'interrupted' HUP INT TERM
}

# Sinyal di tengah transaksi tidak boleh meninggalkan host tanpa miner atau
# dengan config yang belum diverifikasi. Pulihkan snapshot yang masih dipegang
# lock ini, lalu keluar.
interrupted() {
    trap '' HUP INT TERM
    # File sementara switch tidak diperlukan lagi; config asli belum tersentuh
    # atau akan dipulihkan di bawah.
    [ -z "${tmp:-}" ] || sudo -n rm -f "$tmp" 2>/dev/null || true
    case ${phase:-pre} in
        stopped|applied)
            if [ "${action:-}" = rollback ]; then
                if [ -n "${pre:-}" ] && sudo -n test -f "$pre"; then
                    # Rollback terputus: hentikan miner dulu, supaya config yang
                    # dipasang kembali tidak berbeda dari yang masih berjalan.
                    printf 'INTERRUPTED: memulihkan config pra-rollback\n' >&2
                    # Status exit stop tidak menentukan; probe yang memastikan
                    # tidak ada miner tersisa sebelum config diganti.
                    sudo -n systemctl stop "$SVC" >/dev/null 2>&1 || true
                    ip=$(miner_pid || echo -1)
                    ic=$(miner_count || echo -1)
                    if [ "$ip" != 0 ] || [ "$ic" -ne 0 ]; then
                        printf 'INTERRUPTED: miner masih hidup; config pra-rollback di %s\n' "$pre" >&2
                    elif ! install_config_atomic "$pre"; then
                        printf 'INTERRUPTED: gagal memasang config pra-rollback di %s\n' "$pre" >&2
                    else
                        sudo -n rm -f "$pre"
                        if [ "$live_state" = active ]; then
                            sudo -n systemctl start "$SVC" || true
                        fi
                    fi
                else
                    # Rollback sudah selesai atau dibatalkan (salinan pra-rollback
                    # sudah dibuang); jangan mengubah apa pun lagi.
                    printf 'INTERRUPTED: rollback sudah selesai/dibatalkan; tidak ada perubahan\n' >&2
                fi
            else
                printf 'INTERRUPTED: memulihkan snapshot %s\n' "$stamp" >&2
                restore_snapshot "$stamp" || true
            fi ;;
        *)
            # Belum ada perubahan service; buang salinan sementara rollback
            # bila sinyal datang setelah file itu dibuat.
            [ -z "${pre:-}" ] || sudo -n rm -f "$pre" 2>/dev/null || true
            printf 'INTERRUPTED: belum ada perubahan pada service/config (stamp %s)\n' "${stamp:-?}" >&2 ;;
    esac
    exit 130
}

# Kembalikan host ke snapshot: service berhenti, config lama, service menyala
# lagi bila sebelumnya aktif. Setiap langkah diperiksa; kegagalan dilaporkan
# sebagai RECOVERY_GAGAL, bukan diklaim berhasil.
restore_snapshot() {
    r_stamp=$1
    # Stop bisa mengembalikan nonzero padahal unitnya sudah berhenti. Yang
    # menentukan adalah probe PID/proses di bawah, bukan status exit systemctl.
    sudo -n systemctl stop "$SVC" >/dev/null 2>&1 || true
    r_pid=$(miner_pid) || { printf 'RECOVERY_GAGAL probe_pid stamp=%s\n' "$r_stamp" >&2; return 1; }
    r_count=$(miner_count) || { printf 'RECOVERY_GAGAL probe_ps stamp=%s\n' "$r_stamp" >&2; return 1; }
    if [ "$r_pid" != 0 ] || [ "$r_count" -ne 0 ]; then
        printf 'RECOVERY_GAGAL miner_masih_hidup pid=%s count=%s stamp=%s\n' "$r_pid" "$r_count" "$r_stamp" >&2
        return 1
    fi
    if ! install_config_atomic "$SWITCH_ROOT-$r_stamp/miner.env"; then
        printf 'RECOVERY_GAGAL restore_config stamp=%s\n' "$r_stamp" >&2
        return 1
    fi
    if ! r_state=$(sudo -n cat "$SWITCH_ROOT-$r_stamp/service.state" 2>/dev/null); then
        printf 'RECOVERY_GAGAL read_state stamp=%s\n' "$r_stamp" >&2
        return 1
    fi
    case $r_state in
        active)
            if ! sudo -n systemctl start "$SVC"; then
                printf 'RECOVERY_GAGAL start stamp=%s\n' "$r_stamp" >&2
                return 1
            fi ;;
        inactive) ;;
        *)
            printf 'RECOVERY_GAGAL state_tidak_valid stamp=%s\n' "$r_stamp" >&2
            return 1 ;;
    esac
    if [ "$r_state" = active ]; then
        printf 'RECOVERY_OK config-dipulihkan-start-dikirim stamp=%s\n' "$r_stamp"
    else
        printf 'RECOVERY_OK config-dipulihkan stamp=%s\n' "$r_stamp"
    fi
}

# Kegagalan setelah service berhenti tetapi sebelum config baru terpasang:
# config lama masih utuh, jadi miner lama harus dijalankan kembali.
resume_old_config() {
    # Host yang memang sengaja dimatikan tidak boleh dinyalakan oleh pemulihan.
    if [ "${live_state:-active}" != active ]; then
        printf 'RECOVERY_OK tetap-nonaktif stamp=%s\n' "$stamp" >&2
        return 0
    fi
    if sudo -n systemctl start "$SVC" >/dev/null 2>&1; then
        printf 'RECOVERY_OK start-config-lama stamp=%s\n' "$stamp" >&2
    else
        printf 'RECOVERY_GAGAL start-config-lama stamp=%s\n' "$stamp" >&2
    fi
}

# Pasang config secara atomik: tulis ke file sementara di direktori yang sama,
# lalu rename. `install` langsung ke tujuan bisa meninggalkan file separuh.
install_config_atomic() {
    _ic_src=$1
    _ic_tmp=$(sudo -n mktemp "${CONF}.XXXXXX") || return 1
    if ! sudo -n cp "$_ic_src" "$_ic_tmp" || ! sudo -n chown root:root "$_ic_tmp" ||
       ! sudo -n chmod 0600 "$_ic_tmp" || ! sudo -n mv -f "$_ic_tmp" "$CONF"; then
        sudo -n rm -f "$_ic_tmp"
        return 1
    fi
    return 0
}

abort_switch() {
    sudo -n rm -f "$tmp" 2>/dev/null || true
    # Probe yang gagal sekali belum tentu berarti tidak ada miner tersisa:
    # ulangi sebelum memutuskan untuk start.
    if ! a_pid=$(miner_pid); then
        sleep 1
        a_pid=$(miner_pid) ||
            { printf 'RECOVERY_GAGAL probe_pid stamp=%s\n' "$stamp" >&2; die "$*"; }
    fi
    if ! a_count=$(miner_count); then
        sleep 1
        a_count=$(miner_count) ||
            { printf 'RECOVERY_GAGAL probe_ps stamp=%s\n' "$stamp" >&2; die "$*"; }
    fi
    if [ "$a_pid" != 0 ] || [ "$a_count" -ne 0 ]; then
        printf 'RECOVERY_GAGAL miner_masih_hidup pid=%s count=%s stamp=%s\n' \
            "$a_pid" "$a_count" "$stamp" >&2
        die "$*"
    fi
    resume_old_config
    die "$*"
}

# Kegagalan setelah config baru terpasang: kembalikan snapshot, dan laporkan
# hasil pemulihannya apa adanya.
recover_or_report() {
    if restore_snapshot "$2"; then
        die "$1; config awal dipulihkan dan service dijalankan (stamp $2)"
    fi
    die "$1; PEMULIHAN GAGAL (stamp $2) — periksa host"
}

# Config yang ditulis skrip ini hanya format KEY=VALUE sederhana. Tolak bentuk
# yang tidak bisa ditulis ulang dengan aman, termasuk override transport lama
# yang bisa memaksa TLS/plain berbeda dari pool baru.
config_supported() {
    if sudo -n cat "$CONF" | grep -q '\\$'; then return 1; fi
    if sudo -n cat "$CONF" | grep -q '"'; then return 1; fi
    if sudo -n cat "$CONF" | grep -q "'"; then return 1; fi
    if sudo -n cat "$CONF" | grep -Eq '^[[:space:]]*(POOL_TLS|POOL_PLAIN)[[:space:]]*='; then
        return 1
    fi
    # lg::info menulis "Dataset siap"/"miner jalan"/login; level warn/error
    # membuat kesiapan tidak pernah terdeteksi dan switch selalu di-rollback.
    if sudo -n cat "$CONF" |
        grep -Eq '^[[:space:]]*LOG_LEVEL[[:space:]]*=[[:space:]]*(warn|error)[[:space:]]*$'; then
        return 1
    fi
    return 0
}

check_binary() {
    sudo -n test -x "$BIN" || die 'binary sysd tidak ditemukan'
    if ! bin_out=$(sudo -n "$BIN" --version 2>&1); then
        die 'gagal membaca versi binary'
    fi
    version=$(printf '%s\n' "$bin_out" | head -n 1)
    case $version in *randomy*bloz*) ;; *) die "binary tidak membuktikan dukungan randomy dan bloz: $version" ;; esac
}

remote_preflight() {
    [ -f "$CONF" ] || die "config tidak ditemukan: $CONF"
    [ ! -L "$CONF" ] || die "config berupa symlink; tidak didukung: $CONF"
    config_supported ||
        die 'config memakai bentuk yang tidak didukung (continuation/kutip, POOL_TLS/POOL_PLAIN, atau LOG_LEVEL warn/error)'
    [ "$(systemctl is-active "$SVC" 2>/dev/null || true)" = active ] || die "$SVC bukan active"
    check_binary
    sudo -n test -r "$CONF" || die 'config tidak terbaca'
    pid=$(miner_pid) || die 'tidak dapat membaca MainPID'
    count=$(miner_count) || die 'tidak dapat menghitung proses miner'
    if [ "$pid" -le 0 ] || [ "$count" -ne 1 ]; then
        die "miner tidak tunggal (MainPID=$pid count=$count)"
    fi
    printf 'PREFLIGHT_OK version=%s pid=%s\n' "$version" "$pid"
}

# Kesiapan dibatasi ke PID dan waktu mulai invocation ini; log PID lama tidak
# boleh memenuhi syarat. BLOZ butuh "miner jalan" karena "Dataset siap" muncul
# sebelum VM dan worker dibuat.
wait_ready() {
    wr_pid=$1
    wr_algo=$2
    wr_deadline=$(( $(date +%s) + $3 ))
    while [ "$(date +%s)" -lt "$wr_deadline" ]; do
        wr_logs=$(sudo -n journalctl -u "$SVC" _PID="$wr_pid" --since "@$4" \
            --no-pager -o cat 2>/dev/null || true)
        if printf '%s\n' "$wr_logs" | grep -Eqi 'login pool OK|Authorized as|Pool login OK' &&
           printf '%s\n' "$wr_logs" | grep -q 'Dataset siap'; then
            if [ "$wr_algo" != bloz ] || printf '%s\n' "$wr_logs" | grep -q 'miner jalan'; then
                return 0
            fi
        fi
        sleep 2
    done
    return 1
}

remote_switch() {
    algo=$1
    pool=$2
    wallet=$3
    stamp=$4
    wait_s=$5
    case $wait_s in ''|*[!0-9]*) die 'wait_s harus integer' ;; esac
    wait_s=$(printf '%s' "$wait_s" | sed 's/^0*//')
    [ -n "$wait_s" ] || die 'wait_s harus lebih dari nol'
    [ "$wait_s" -le 3600 ] || die 'wait_s terlalu besar (maksimum 3600)'

    # Lock diambil sebelum pengecekan state: rollback atau switch lain tidak
    # boleh menyela di antara pengecekan dan snapshot.
    lock_acquire
    phase=pre
    [ -f "$CONF" ] || die "config tidak ditemukan: $CONF"
    [ ! -L "$CONF" ] || die "config berupa symlink; tidak didukung: $CONF"
    config_supported ||
        die 'config memakai bentuk yang tidak didukung (continuation/kutip, POOL_TLS/POOL_PLAIN, atau LOG_LEVEL warn/error)'
    live_state=$(systemctl is-active "$SVC" 2>/dev/null || true)
    [ "$live_state" = active ] || die "$SVC bukan active sebelum switch"
    check_binary
    pid=$(miner_pid) || die 'tidak dapat membaca MainPID'
    count=$(miner_count) || die 'tidak dapat menghitung proses miner'
    if [ "$pid" -le 0 ] || [ "$count" -ne 1 ]; then
        die "miner tidak tunggal (MainPID=$pid count=$count)"
    fi

    [ ! -e "$SWITCH_ROOT-$stamp" ] || die "snapshot sudah ada: $stamp"
    sudo -n install -d -m 0700 "$SWITCH_ROOT-$stamp" || die 'gagal membuat snapshot'
    sudo -n cp -a "$CONF" "$SWITCH_ROOT-$stamp/miner.env" || die 'gagal backup config'
    state=$live_state
    printf '%s\n' "$state" | sudo -n tee "$SWITCH_ROOT-$stamp/service.state" >/dev/null ||
        die 'gagal simpan state service'
    sudo -n chmod 0600 "$SWITCH_ROOT-$stamp/service.state" || die 'gagal set permission snapshot'

    # File sementara dibuat sebelum service berhenti, supaya kegagalan awal
    # tidak meninggalkan host tanpa miner.
    if ! tmp=$(sudo -n mktemp "${CONF}.XXXXXX"); then
        die 'gagal membuat file sementara; config belum berubah'
    fi
    # Fase "stopped" ditetapkan sebelum stop: sinyal yang tiba saat systemctl
    # stop masih berjalan bisa meninggalkan unit sudah berhenti, jadi trap
    # harus memulihkan, bukan menganggap belum ada perubahan.
    phase=stopped
    if ! sudo -n systemctl stop "$SVC"; then
        # Stop bisa mengembalikan nonzero padahal unitnya sudah berhenti.
        s_pid=$(miner_pid || echo -1)
        s_count=$(miner_count || echo -1)
        if [ "$s_pid" != 0 ] || [ "$s_count" -ne 0 ]; then
            sudo -n rm -f "$tmp"
            die 'stop service gagal dan miner masih hidup; config belum berubah'
        fi
    fi
    pid=$(miner_pid) || abort_switch 'probe MainPID gagal setelah stop'
    count=$(miner_count) || abort_switch 'probe proses gagal setelah stop'
    if [ "$pid" != 0 ] || [ "$count" -ne 0 ]; then
        sudo -n rm -f "$tmp"
        # Jangan start ulang: proses yang masih hidup akan menjadi miner kedua.
        if restore_snapshot "$stamp"; then
            die "miner masih hidup (MainPID=$pid count=$count); kondisi awal dipulihkan"
        fi
        die "miner masih hidup (MainPID=$pid count=$count); PEMULIHAN GAGAL — periksa host"
    fi

    # Ditampung dulu, bukan dialirkan langsung ke tee: tanpa pipefail status
    # pipeline adalah status tee, sehingga awk yang gagal tetap menghasilkan
    # config kosong yang lolos. Pola juga menerima indentasi dan duplikat.
    target=$(sudo -n awk -v algo="$algo" -v pool="$pool" -v wallet="$wallet" '
        BEGIN { a=p=w=0 }
        /^[ \t]*ALGO[ \t]*=/ { print "ALGO=" algo; a=1; next }
        /^[ \t]*POOL[ \t]*=/ { print "POOL=" pool; p=1; next }
        /^[ \t]*WALLET[ \t]*=/ { print "WALLET=" wallet; w=1; next }
        { print }
        END { if (!a) print "ALGO=" algo; if (!p) print "POOL=" pool; if (!w) print "WALLET=" wallet }
    ' "$CONF") || abort_switch 'gagal menyusun config; config lama tetap'
    if [ -z "$target" ] || ! printf '%s\n' "$target" | sudo -n tee "$tmp" >/dev/null; then
        abort_switch 'gagal menulis config; config lama tetap'
    fi
    if ! sudo -n chown root:root "$tmp" || ! sudo -n chmod 0600 "$tmp" || ! sudo -n mv -f "$tmp" "$CONF"; then
        abort_switch 'gagal memasang config; config lama tetap'
    fi
    phase=applied

    switch_start=$(date +%s)
    if ! sudo -n systemctl start "$SVC"; then
        recover_or_report 'start target gagal' "$stamp"
    fi

    # Tunggu MainPID baru muncul, lalu cakup pembacaan journal ke PID itu saja:
    # jendela berbasis detik bisa memuat baris dari proses sebelumnya.
    pid=
    i=0
    while [ "$i" -lt 15 ]; do
        pid=$(miner_pid 2>/dev/null || true)
        [ -n "$pid" ] && [ "$pid" -gt 0 ] && break
        i=$((i + 1))
        sleep 1
    done
    if [ -z "$pid" ] || [ "$pid" -le 0 ]; then
        recover_or_report 'proses target tidak muncul' "$stamp"
    fi

    if ! wait_ready "$pid" "$algo" "$wait_s" "$switch_start"; then
        recover_or_report 'target belum siap' "$stamp"
    fi
    final_pid=$(miner_pid || echo 0)
    if [ "$final_pid" != "$pid" ]; then
        recover_or_report "proses target berganti ($pid -> $final_pid)" "$stamp"
    fi
    final_count=$(miner_count || echo -1)
    if [ "$final_count" -ne 1 ]; then
        recover_or_report "jumlah proses miner tidak tunggal (count=$final_count)" "$stamp"
    fi
    phase="done"
    printf 'SWITCH_OK stamp=%s algo=%s version=%s pid=%s\n' "$stamp" "$algo" "$version" "$pid"
}

# Config historis gagal hidup atau tidak siap: pasang kembali config
# pra-rollback bila host sebelumnya memang aktif. Bila pemulihan juga gagal,
# file $pre dipertahankan agar operator masih punya salinannya.
rollback_recover() {
    # Status exit stop tidak menentukan; probe di bawah yang memutuskan.
    sudo -n systemctl stop "$SVC" >/dev/null 2>&1 || true
    rp=$(miner_pid || echo -1)
    rc=$(miner_count || echo -1)
    if [ "$rp" != 0 ] || [ "$rc" -ne 0 ]; then
        die "config historis gagal; miner masih hidup (pid=$rp count=$rc), salinan pra-rollback di $1"
    fi
    if ! install_config_atomic "$1"; then
        die "config historis gagal; pemulihan config gagal, salinan pra-rollback di $1"
    fi
    if [ "$live_state" = active ]; then
        if sudo -n systemctl start "$SVC"; then
            sudo -n rm -f "$1"
            die 'config historis gagal; config pra-rollback dipulihkan dan miner dijalankan'
        fi
        sudo -n rm -f "$1"
        die 'config historis gagal; config pra-rollback dipasang tetapi start gagal'
    fi
    sudo -n rm -f "$1"
    die 'config historis gagal; config pra-rollback dipulihkan (host tetap nonaktif)'
}

remote_rollback() {
    stamp=$1
    bd=$SWITCH_ROOT-$stamp
    # Lock diambil sebelum cek snapshot: rollback yang berjalan bersamaan
    # dengan switch harus ditolak sebagai "sedang sibuk", bukan NO_SNAPSHOT.
    lock_acquire
    phase=pre
    [ -f "$CONF" ] || die "config tidak ditemukan: $CONF"
    [ ! -L "$CONF" ] || die "config berupa symlink; tidak didukung: $CONF"
    # Bedakan "tidak ada snapshot" dari kegagalan sudo: exit 3 membuat
    # controller melewati host ini, jadi hanya dipakai bila memang absen.
    sudo -n cat /dev/null >/dev/null 2>&1 || die 'sudo -n tidak tersedia; snapshot tidak dapat diperiksa'
    if ! sudo -n test -f "$bd/miner.env"; then
        # Host yang belum pernah di-switch dengan stamp ini: bukan kegagalan.
        printf 'NO_SNAPSHOT stamp=%s\n' "$stamp"
        exit 3
    fi
    state=$(sudo -n cat "$bd/service.state" 2>/dev/null) || die 'state service tidak terbaca'
    case $state in active|inactive) ;; *) die "state service tidak valid: $state" ;; esac

    # Simpan config dan state yang sekarang supaya host tidak ditinggal mati
    # atau tiba-tiba menyala bila config historis gagal start.
    # failed/activating tetap boleh di-rollback (itu justru alasan operator
    # memulihkan); hanya "active" yang dianggap menyala.
    live_state=$(systemctl is-active "$SVC" 2>/dev/null || true)
    [ "$live_state" = active ] || live_state=inactive
    pre=$(sudo -n mktemp "${CONF}.XXXXXX") || die 'gagal membuat file sementara rollback'
    if ! sudo -n cp -a "$CONF" "$pre"; then
        sudo -n rm -f "$pre"
        die 'gagal menyimpan config sebelum rollback'
    fi
    # Sama seperti switch: sinyal saat stop berjalan harus memicu pemulihan,
    # karena unit bisa sudah berhenti ketika trap dijalankan.
    phase=stopped
    if ! sudo -n systemctl stop "$SVC" >/dev/null 2>&1; then
        s_pid=$(miner_pid || echo -1)
        s_count=$(miner_count || echo -1)
        if [ "$s_pid" != 0 ] || [ "$s_count" -ne 0 ]; then
            sudo -n rm -f "$pre"
            die 'stop service gagal dan miner masih hidup; rollback dibatalkan'
        fi
    fi
    if ! pid=$(miner_pid); then
        sudo -n rm -f "$pre"
        resume_old_config
        die 'probe MainPID gagal; rollback dibatalkan'
    fi
    if ! count=$(miner_count); then
        sudo -n rm -f "$pre"
        resume_old_config
        die 'probe proses gagal; rollback dibatalkan'
    fi
    if [ "$pid" != 0 ] || [ "$count" -ne 0 ]; then
        sudo -n rm -f "$pre"
        die "miner masih hidup (MainPID=$pid count=$count); rollback dibatalkan"
    fi
    if ! install_config_atomic "$bd/miner.env"; then
        sudo -n rm -f "$pre"
        resume_old_config
        die 'restore config gagal; config lama tetap'
    fi
    phase=applied
    if [ "$state" = active ]; then
        rollback_start=$(date +%s)
        if ! sudo -n systemctl start "$SVC"; then
            rollback_recover "$pre"
        fi
        rpid=
        i=0
        while [ "$i" -lt 15 ]; do
            rpid=$(miner_pid 2>/dev/null || true)
            [ -n "$rpid" ] && [ "$rpid" -gt 0 ] && break
            i=$((i + 1))
            sleep 1
        done
        # systemd memakai assignment terakhir; samakan dengan itu.
        restored_algo=$(sudo -n cat "$CONF" |
            sed -n 's/^[[:space:]]*ALGO[[:space:]]*=[[:space:]]*//p' | tail -n 1 | tr -d '[:space:]')
        if [ -z "$rpid" ] || [ "$rpid" -le 0 ] ||
           ! wait_ready "$rpid" "${restored_algo:-randomy}" 60 "$rollback_start"; then
            rollback_recover "$pre"
        fi
        rfinal=$(miner_pid || echo -1)
        rcount=$(miner_count || echo -1)
        if [ "$rfinal" != "$rpid" ] || [ "$rcount" -ne 1 ]; then
            rollback_recover "$pre"
        fi
    fi
    sudo -n rm -f "$pre"
    phase="done"
    printf 'ROLLBACK_OK stamp=%s state=%s\n' "$stamp" "$state"
}

if [ "${XCB_SWITCH_REMOTE:-0}" = 1 ]; then
    action=${1:-}
    shift || true
    case $action in
        preflight) remote_preflight ;;
        switch) remote_switch "$@" ;;
        rollback) remote_rollback "$@" ;;
        *) die "aksi remote tidak dikenal: $action" ;;
    esac
    exit
fi

# ---------------------------------------------------------------- sisi operator

shift || true
algo=
pool=
wallet=
canary=
stamp=
only=
only_set=0
workers=
dry=0
max_age=1800
sample_interval=60
while [ $# -gt 0 ]; do
    case $1 in
        --algo|--pool|--wallet|--hosts|--canary|--stamp|--only|--workers|--max-age|--sample-interval)
            [ $# -ge 2 ] || die "opsi $1 butuh nilai"
            ;;
    esac
    case $1 in
        --algo) algo=${2:-}; shift 2 ;;
        --pool) pool=${2:-}; shift 2 ;;
        --wallet) wallet=${2:-}; shift 2 ;;
        --hosts) HOSTS_FILE=${2:-}; shift 2 ;;
        --canary) canary=${2:-}; shift 2 ;;
        --stamp) stamp=${2:-}; shift 2 ;;
        --only) only=${2:-}; only_set=1; shift 2 ;;
        --workers) workers=${2:-}; shift 2 ;;
        --max-age) max_age=${2:-}; shift 2 ;;
        --sample-interval) sample_interval=${2:-}; shift 2 ;;
        --dry-run) dry=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "opsi tidak dikenal: $1" ;;
    esac
done

if [ "$only_set" -eq 1 ]; then
    # --only kosong berarti "semua host" bagi loop rollback; tolak eksplisit.
    valid_atom "$only" || die '--only butuh nama worker yang valid'
fi

if [ "$MODE" = verify-bloz ]; then
    [ "$dry" -eq 0 ] || die '--dry-run tidak berlaku untuk verify-bloz'
    valid_wallet "$wallet" || die 'wallet wajib dan hanya boleh alfanumerik'
    if [ -z "$workers" ] || [ ! -r "$workers" ]; then die '--workers FILE wajib'; fi
    command -v curl >/dev/null 2>&1 || die 'curl tidak ditemukan'
    command -v jq >/dev/null 2>&1 || die 'jq tidak ditemukan'
    case $max_age in ''|*[!0-9]*) die '--max-age harus integer positif' ;; esac
    max_age=$(printf '%s' "$max_age" | sed 's/^0*//')
    [ -n "$max_age" ] || die '--max-age harus lebih dari nol'
    [ "${#max_age}" -le 5 ] || die '--max-age terlalu besar'
    case $sample_interval in ''|*[!0-9]*) die '--sample-interval harus integer positif' ;; esac
    sample_interval=$(printf '%s' "$sample_interval" | sed 's/^0*//')
    [ -n "$sample_interval" ] || die '--sample-interval harus lebih dari nol'
    [ "${#sample_interval}" -le 4 ] || die '--sample-interval terlalu besar'

    worker_list=
    worker_n=0
    while IFS= read -r worker || [ -n "$worker" ]; do
        case $worker in ''|\#*) continue ;; esac
        valid_atom "$worker" || die "nama worker tidak valid: $worker"
        worker_list="$worker_list $worker"
        worker_n=$((worker_n + 1))
    done < "$workers"
    [ "$worker_n" -gt 0 ] || die "tidak ada worker di $workers"

    endpoint="https://pool.rplant.xyz/api/walletEx/blockzero/$wallet"
    first=$(curl -fsS -A 'Mozilla/5.0' --max-time 15 "$endpoint") || die 'gagal mengambil walletEx BLOZ'
    printf '%s\n' "$first" | jq -e '.miners | type == "array"' >/dev/null ||
        die 'respons BLOZ tidak memiliki miners[]'
    sleep "$sample_interval" || die 'gagal menunggu sampel kedua'
    second=$(curl -fsS -A 'Mozilla/5.0' --max-time 15 "$endpoint") || die 'gagal mengambil sampel kedua walletEx BLOZ'
    printf '%s\n' "$second" | jq -e '.miners | type == "array"' >/dev/null ||
        die 'respons BLOZ kedua tidak memiliki miners[]'
    now=$(date +%s)
    failed=0
    for worker in $worker_list; do
        old_present=$(printf '%s\n' "$first" | jq -r --arg w "$worker" \
            '[.miners[] | select((.ID // .name) == $w)] | length') ||
            die 'JSON BLOZ tidak valid'
        case $old_present in ''|*[!0-9]*) die "respons BLOZ tidak valid untuk $worker" ;; esac
        old=$(printf '%s\n' "$first" | jq -r --arg w "$worker" \
            '[.miners[] | select((.ID // .name) == $w) | (.last_share // 0)] | max // 0') ||
            die 'JSON BLOZ tidak valid'
        latest=$(printf '%s\n' "$second" | jq -r --arg w "$worker" \
            '[.miners[] | select((.ID // .name) == $w) | (.last_share // 0)] | max // 0') ||
            die 'JSON BLOZ tidak valid'
        if ! valid_epoch "$old" || ! valid_epoch "$latest"; then
            die "last_share tidak valid untuk $worker"
        fi
        if [ "$latest" -eq 0 ]; then
            printf '%s MISSING_OR_NO_SHARE\n' "$worker"
            failed=1
        elif [ "$old_present" -eq 0 ]; then
            # Tanpa baseline, kenaikan tidak bisa dibuktikan.
            printf '%s NO_BASELINE\n' "$worker"
            failed=1
        elif [ "$latest" -le "$old" ]; then
            printf '%s NO_NEW_SHARE\n' "$worker"
            failed=1
        else
            age=$((now - latest))
            if [ "$age" -lt 0 ]; then
                printf '%s INVALID_FUTURE_TIMESTAMP\n' "$worker"
                failed=1
            elif [ "$age" -le "$max_age" ]; then
                printf '%s SHARE_ADVANCED age=%ss\n' "$worker" "$age"
            else
                printf '%s STALE age=%ss\n' "$worker" "$age"
                failed=1
            fi
        fi
    done
    exit "$failed"
fi

[ "$MODE" = switch ] || [ "$MODE" = rollback ] || { usage; exit 2; }
[ -r "$HOSTS_FILE" ] || die "inventory tidak dapat dibaca: $HOSTS_FILE"
command -v ssh >/dev/null 2>&1 || die 'ssh tidak ditemukan'

# ConnectTimeout hanya berlaku saat handshake; keepalive menghentikan ssh yang
# menggantung setelah autentikasi (host mati atau tunnel putus).
ssh_run() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 \
        -o ServerAliveCountMax=4 -i "$SSH_KEY" "$@"
}

# Destination boleh berisi user sendiri (`user@host`) untuk host yang akunnya
# bukan SSH_USER; tanpa `@` dipakai SSH_USER.
ssh_target() {
    case $1 in
        *@*) printf '%s\n' "$1" ;;
        *) printf '%s@%s\n' "$SSH_USER" "$1" ;;
    esac
}

# Kirim skrip ini ke host tujuan. VIA kosong = ssh langsung; VIA terisi =
# ssh bersarang lewat gateway, supaya kunci gateway yang dipakai — worker tidak
# mengotorisasi kunci mesin operator. Argumen sudah divalidasi ke charset aman
# tanpa kutip, jadi aman disisipkan ke perintah gateway.
remote_run() {
    _rr_dest=$1
    _rr_via=$2
    _rr_cmd=$3
    _rr_target=$(ssh_target "$_rr_dest")
    if [ -n "$_rr_via" ]; then
        _rr_gw=$(ssh_target "$_rr_via")
        ssh_run "$_rr_gw" \
            "ssh -o BatchMode=yes -o ConnectTimeout=8 $_rr_target '$_rr_cmd'" < "$0"
    else
        ssh_run "$_rr_target" "$_rr_cmd" < "$0"
    fi
}
if [ "$MODE" = switch ] && [ -n "$only" ]; then
    die '--only hanya berlaku untuk rollback'
fi

# Inventory dinormalisasi sekali ke file sementara: baris terakhir tanpa newline
# ikut terbaca, dan rollout memakai daftar yang sama dengan preflight meski
# file aslinya berubah selama menunggu CONTINUE.
inv=$(mktemp "${TMPDIR:-/tmp}/xcb-switch-hosts.XXXXXX") || die 'gagal membuat daftar host sementara'
trap 'rm -f "$inv"' EXIT
count=0
names=
dests=
while IFS='|' read -r name dest via extra || [ -n "$name$dest$via$extra" ]; do
    case $name in ''|\#*) continue ;; esac
    valid_atom "$name" || die "nama worker inventory invalid: $name"
    case $dest in ''|-*|*[!a-zA-Z0-9_.:@-]*) die "destination SSH invalid: $dest" ;; esac
    case $dest in
        *@*@*) die "destination SSH invalid: $dest" ;;
        *@*)
            _dest_user=${dest%@*}
            _dest_host=${dest#*@}
            valid_atom "$_dest_user" || die "user pada destination invalid: $dest"
            case $_dest_host in ''|-*|*[!a-zA-Z0-9_.-]*) die "host pada destination invalid: $dest" ;; esac ;;
    esac
    if [ -n "$via" ]; then
        case $via in -*|*[!a-zA-Z0-9_.:@-]*) die "gateway inventory invalid: $via" ;; esac
    fi
    [ -z "$extra" ] || die "field inventory berlebih: $name"
    case " $names " in *" $name "*) die "worker duplikat: $name" ;; esac
    case " $dests " in *" $dest "*) die "destination duplikat: $dest" ;; esac
    names="$names $name"
    dests="$dests $dest"
    printf '%s|%s|%s\n' "$name" "$dest" "$via" >> "$inv"
    count=$((count + 1))
done < "$HOSTS_FILE"
[ "$count" -eq 11 ] || die "inventory harus berisi tepat 11 host (ditemukan $count)"
# 11 baris + semua nama wajib = himpunan yang tepat; typo nama host tertolak.
for expected_host in fl ai-workers-1 ai-workers-2 ai-workers-3 ai-workers-4 \
    security-learning agents-1 agents-2 agents-3 agents-4 micro; do
    case " $names " in
        *" $expected_host "*) ;;
        *) die "inventory tidak memuat host wajib: $expected_host" ;;
    esac
done

if [ "$MODE" = switch ]; then
    case $algo in randomy|bloz) ;; *) die '--algo wajib randomy atau bloz' ;; esac
    valid_pool "$pool" || die '--pool tidak valid'
    valid_wallet "$wallet" || die '--wallet tidak valid'
    valid_atom "$canary" || die '--canary wajib'
    case " $names " in *" $canary "*) ;; *) die "canary tidak ada di inventory: $canary" ;; esac
    stamp=${stamp:-$(date -u +%Y%m%d-%H%M%S)}
    valid_atom "$stamp" || die 'stamp tidak valid'
    case $WAIT_S in ''|*[!0-9]*) die 'WAIT_S harus integer positif' ;; esac
    WAIT_S=$(printf '%s' "$WAIT_S" | sed 's/^0*//')
    [ -n "$WAIT_S" ] || die 'WAIT_S harus lebih dari nol'
    [ "$WAIT_S" -le 3600 ] || die 'WAIT_S terlalu besar (maksimum 3600)'

    printf 'Target algo=%s pool=%s wallet=%s canary=%s stamp=%s hosts=%s\n' \
        "$algo" "$pool" "$(redact_wallet "$wallet")" "$canary" "$stamp" "$count"
    [ "$dry" -eq 0 ] || { printf 'DRY-RUN: tidak ada koneksi atau perubahan host.\n'; exit 0; }

    while IFS='|' read -r name dest via; do
        printf 'Preflight %s ... ' "$name"
        _cmd='sudo -n env XCB_SWITCH_REMOTE=1 sh -s -- preflight'
        output=$(remote_run "$dest" "$via" "$_cmd" 2>&1) ||
            { printf '%s\n' "$output"; die "preflight gagal pada $name; tidak ada host diubah"; }
        printf '%s\n' "$output"
    done < "$inv"

    switch_host() {
        host_name=$1
        host_dest=$2
        host_via=$3
        printf 'Switch %s ...\n' "$host_name"
        _cmd="sudo -n env XCB_SWITCH_REMOTE=1 sh -s -- switch \"$algo\" \"$pool\" \"$wallet\" \"$stamp\" \"$WAIT_S\""
        remote_run "$host_dest" "$host_via" "$_cmd" ||
            die "switch gagal pada $host_name; rollout dihentikan"
    }
    canary_dest=
    canary_via=
    while IFS='|' read -r name dest via; do
        [ "$name" = "$canary" ] && { canary_dest=$dest; canary_via=$via; }
    done < "$inv"
    switch_host "$canary" "$canary_dest" "$canary_via"
    printf 'Verifikasi pool-side canary %s sebelum lanjut. Ketik CONTINUE: ' "$canary"
    IFS= read -r answer || exit 1
    [ "$answer" = CONTINUE ] || die 'rollout dihentikan setelah canary'
    while IFS='|' read -r name dest via; do
        [ "$name" = "$canary" ] && continue
        switch_host "$name" "$dest" "$via"
    done < "$inv"
else
    valid_atom "$stamp" || die '--stamp wajib'
    if [ -n "$only" ]; then
        case " $names " in *" $only "*) ;; *) die "--only $only tidak ada di inventory" ;; esac
    fi
    [ "$dry" -eq 0 ] || {
        printf 'DRY-RUN rollback stamp=%s hosts=%s only=%s\n' "$stamp" "$count" "${only:-all}"
        exit 0
    }
    ok=0
    skipped=0
    failed=0
    while IFS='|' read -r name dest via; do
        [ -z "$only" ] || [ "$name" = "$only" ] || continue
        printf 'Rollback %s ...\n' "$name"
        _cmd="sudo -n env XCB_SWITCH_REMOTE=1 sh -s -- rollback \"$stamp\""
        output=$(remote_run "$dest" "$via" "$_cmd" 2>&1)
        status=$?
        if [ "$status" -eq 3 ]; then
            printf '%s\n' "$output"
            skipped=$((skipped + 1))
        elif [ "$status" -ne 0 ]; then
            printf '%s\n' "$output"
            printf 'GAGAL rollback %s\n' "$name"
            failed=$((failed + 1))
        else
            printf '%s\n' "$output"
            ok=$((ok + 1))
        fi
    done < "$inv"
    printf 'rollback: %s dipulihkan, %s tanpa snapshot, %s gagal\n' "$ok" "$skipped" "$failed"
    [ "$failed" -eq 0 ]
fi
