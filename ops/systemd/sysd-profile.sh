#!/bin/sh
# sysd-profile.sh — pilih profil miner di satu host tanpa menulis ulang env.
#
#   sudo sysd-profile show
#   sudo sysd-profile switch a      # a = XCB/RandomY
#   sudo sysd-profile switch b      # b = BLOZ
#   sudo sysd-profile switch xcb    # alias a
#   sudo sysd-profile switch bloz   # alias b
#
# Profil adalah instance dari template syscached@.service:
#   syscached@a.service -> /etc/sysd/a.env (XCB/RandomY)
#   syscached@b.service -> /etc/sysd/b.env (BLOZ)
#
# Urutan switch dibuat eksplisit: hentikan unit yang aktif, pindahkan
# enablement, lalu start target. `Conflicts=` saja tidak menjamin urutan
# stop/start, dan tanpa memindahkan enablement reboot akan menyalakan instance
# yang lama. Kalau target gagal, profil sebelumnya dinyalakan kembali.
set -eu

ENV_DIR=${SYSD_ENV_DIR:-/etc/sysd}
LEGACY=syscached.service

# Dipakai trap: phase=stopped berarti host sedang tidak menjalankan miner dan
# sinyal harus memulihkan PREV_ACTIVE, bukan meninggalkan host berhenti.
PHASE=idle
PREV_ACTIVE=none

usage() {
    cat <<'EOF'
Pakai: sysd-profile show
       sysd-profile switch <a|b|xcb|bloz>

  show    tampilkan profil aktif, profil boot, dan ketersediaan env
  switch  pindah ke profil tujuan (a/xcb = XCB, b/bloz = BLOZ)
EOF
}

die() { printf 'sysd-profile: %s\n' "$*" >&2; exit 1; }

unit_of() { printf 'syscached@%s.service' "$1"; }

unit_for() { # <a|b|legacy>
    if [ "$1" = legacy ]; then
        printf '%s' "$LEGACY"
    else
        unit_of "$1"
    fi
}

env_value() { # <file> <key>
    sed -n "s/^[[:space:]]*$2=//p" "$1" | tail -n 1 |
        sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//"
}

check_env() { # <a|b>
    _f=$ENV_DIR/$1.env
    [ -f "$_f" ] || die "env $_f tidak ada"
    [ -r "$_f" ] || die "env $_f tidak bisa dibaca; jalankan sebagai root"

    _wallet=$(env_value "$_f" WALLET)
    _worker=$(env_value "$_f" WORKER)
    _pool=$(env_value "$_f" POOL)
    [ -n "$_pool" ] || _pool=$(env_value "$_f" CONN_POOL)

    if [ -z "$_wallet" ] || [ "$_wallet" = ISI_WALLET_CONN ]; then
        die "WALLET di $_f kosong atau masih placeholder"
    fi
    if [ -z "$_worker" ] || [ "$_worker" = CHANGE_ME ]; then
        die "WORKER di $_f kosong atau masih placeholder"
    fi
    [ -n "$_pool" ] || die "POOL/CONN_POOL di $_f kosong"
}

active_profile() {
    for _p in a b; do
        if systemctl is-active --quiet "$(unit_of "$_p")"; then
            printf '%s' "$_p"
            return 0
        fi
    done
    if systemctl is-active --quiet "$LEGACY"; then
        printf 'legacy'
        return 0
    fi
    printf 'none'
}

enabled_profile() {
    for _p in a b; do
        if systemctl is-enabled --quiet "$(unit_of "$_p")"; then
            printf '%s' "$_p"
            return 0
        fi
    done
    if systemctl is-enabled --quiet "$LEGACY"; then
        printf 'legacy'
        return 0
    fi
    printf 'none'
}

stop_active_except() { # <target a|b>
    for _u in "$LEGACY" "$(unit_of a)" "$(unit_of b)"; do
        if [ "$_u" != "$(unit_of "$1")" ]; then
            if systemctl is-active --quiet "$_u"; then
                systemctl stop "$_u" || die "gagal menghentikan $_u"
            fi
        fi
    done
}

disable_except() { # <target a|b>
    for _u in "$LEGACY" "$(unit_of a)" "$(unit_of b)"; do
        if [ "$_u" != "$(unit_of "$1")" ]; then
            systemctl disable "$_u" >/dev/null 2>&1 || true
        fi
    done
}

restore_profile() { # <a|b|legacy|none>
    _u=$(unit_for "$1")
    case "$1" in
        a|b|legacy)
            systemctl enable "$_u" >/dev/null 2>&1 || true
            systemctl start "$_u" >/dev/null 2>&1 || return 1
            systemctl is-active --quiet "$_u" || return 1
            ;;
        *)
            return 0
            ;;
    esac
}

recover() { # <target a|b> <enabled before switch>
    PHASE=recovering
    systemctl stop "$(unit_of "$1")" >/dev/null 2>&1 || true
    systemctl disable "$(unit_of "$1")" >/dev/null 2>&1 || true

    _restore=$PREV_ACTIVE
    if [ "$_restore" = none ]; then
        _restore=$2
    fi
    if restore_profile "$_restore"; then
        printf 'RECOVERY_OK: profil %s aktif kembali\n' "$_restore" >&2
    else
        printf 'RECOVERY_GAGAL: nyalakan %s secara manual\n' "$_restore" >&2
    fi
}

on_signal() {
    trap - INT TERM HUP
    if [ "$PHASE" = stopped ]; then
        printf '\nsinyal diterima saat host berhenti; memulihkan %s\n' \
            "$PREV_ACTIVE" >&2
        if restore_profile "$PREV_ACTIVE"; then
            printf 'RECOVERY_OK\n' >&2
        else
            printf 'RECOVERY_GAGAL: nyalakan %s secara manual\n' \
                "$PREV_ACTIVE" >&2
        fi
    fi
    exit 1
}
trap on_signal INT TERM HUP

switch_to() { # <a|b>
    _target=$1
    check_env "$_target"

    PREV_ACTIVE=$(active_profile)
    _prev_enabled=$(enabled_profile)

    if [ "$PREV_ACTIVE" = "$_target" ]; then
        if ! systemctl is-enabled --quiet "$(unit_of "$_target")"; then
            systemctl enable "$(unit_of "$_target")" >/dev/null ||
                die "gagal enable $(unit_of "$_target")"
        fi
        printf 'profil %s sudah aktif dan enabled\n' "$_target"
        return 0
    fi

    # Dari sini host bisa berhenti; trap memulihkan PREV_ACTIVE kalau proses
    # ini terhenti sebelum target aktif.
    PHASE=stopped
    stop_active_except "$_target"
    disable_except "$_target"

    if ! systemctl enable "$(unit_of "$_target")" >/dev/null; then
        printf 'GAGAL: tidak bisa enable %s\n' "$(unit_of "$_target")" >&2
        recover "$_target" "$_prev_enabled"
        return 1
    fi

    if systemctl start "$(unit_of "$_target")" &&
        systemctl is-active --quiet "$(unit_of "$_target")"; then
        PHASE=finished
        printf 'PROFIL=%s AKTIF (enabled untuk boot)\n' "$_target"
        return 0
    fi

    printf 'GAGAL: %s tidak mau start; memulihkan %s\n' \
        "$(unit_of "$_target")" "$PREV_ACTIVE" >&2
    recover "$_target" "$_prev_enabled"
    return 1
}

show_status() {
    _active=$(active_profile)
    _enabled=$(enabled_profile)
    printf 'profil aktif : %s\n' "$_active"
    printf 'profil boot  : %s\n' "$_enabled"

    for _p in a b; do
        _u=$(unit_of "$_p")
        _st=$(systemctl is-active "$_u" 2>/dev/null || true)
        _en=$(systemctl is-enabled "$_u" 2>/dev/null || true)
        if [ -f "$ENV_DIR/$_p.env" ]; then
            _env=ada
        else
            _env=tidak-ada
        fi
        printf '%-24s aktif=%-9s enabled=%-9s env=%s\n' \
            "$_u" "${_st:-unknown}" "${_en:-unknown}" "$_env"
    done

    _st=$(systemctl is-active "$LEGACY" 2>/dev/null || true)
    _en=$(systemctl is-enabled "$LEGACY" 2>/dev/null || true)
    printf '%-24s aktif=%-9s enabled=%s\n' \
        "$LEGACY" "${_st:-unknown}" "${_en:-unknown}"
}

case "${1:-}" in
    show)
        [ $# -eq 1 ] || die 'show tidak memakai argumen'
        show_status
        ;;
    switch)
        [ $# -eq 2 ] || die 'pakai: sysd-profile switch <a|b|xcb|bloz>'
        case "$2" in
            a|xcb) switch_to a ;;
            b|bloz) switch_to b ;;
            *) die "profil tidak dikenal: $2 (pakai a/xcb atau b/bloz)" ;;
        esac
        ;;
    -h|--help|help)
        usage
        ;;
    '')
        usage >&2
        exit 2
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac
