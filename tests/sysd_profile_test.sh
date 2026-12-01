#!/bin/sh
# Tes sysd-profile.sh dengan systemctl tiruan. Tidak menyentuh systemd host.
set -eu

repo=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
script=$repo/ops/systemd/sysd-profile.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

assert_eq() {
    [ "$1" = "$2" ] || fail "expected [$2], dapat [$1]"
}
assert_contains() {
    printf '%s\n' "$1" | grep -Eq "$2" ||
        { printf 'output:\n%s\n' "$1" >&2; fail "tidak ada: $2"; }
}
assert_not_contains() {
    if printf '%s\n' "$1" | grep -Eq "$2"; then
        printf 'output:\n%s\n' "$1" >&2
        fail "tidak boleh ada: $2"
    fi
}

mkdir -p "$tmp/bin" "$tmp/env" "$tmp/state"
export PATH="$tmp/bin:$PATH"
export SYSD_ENV_DIR="$tmp/env"
export MOCK_STATE="$tmp/state"
export MOCK_CALLS="$tmp/calls"

cat > "$tmp/bin/systemctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_CALLS"
cmd=${1:-}
[ $# -eq 0 ] || shift
q=0
if [ "${1:-}" = "--quiet" ]; then q=1; shift; fi
unit=${1:-}
statef=$MOCK_STATE/$unit.state
enff=$MOCK_STATE/$unit.enabled
case $cmd in
    is-active)
        st=$(cat "$statef" 2>/dev/null || printf 'inactive')
        [ "$q" = 1 ] || printf '%s\n' "$st"
        if [ "$st" = active ]; then exit 0; else exit 3; fi ;;
    is-enabled)
        if [ -f "$enff" ]; then st=enabled; rc=0; else st=disabled; rc=1; fi
        [ "$q" = 1 ] || printf '%s\n' "$st"
        exit "$rc" ;;
    stop)
        # Simulasikan sinyal yang datang saat unit sedang dihentikan.
        if [ "${MOCK_SIGNAL_ON_STOP:-}" = "$unit" ]; then
            kill -TERM "$PPID"
        fi
        printf 'inactive\n' > "$statef" ;;
    start)
        if [ "${MOCK_START_FAIL:-}" = "$unit" ]; then
            printf 'failed\n' > "$statef"
            exit 1
        fi
        printf 'active\n' > "$statef" ;;
    enable) : > "$enff" ;;
    disable) rm -f "$enff" ;;
    *) exit 2 ;;
esac
EOF
chmod +x "$tmp/bin/systemctl"

write_env() { # <a|b>
    cat > "$SYSD_ENV_DIR/$1.env" <<'EOF'
ALGO=bloz
POOL=eu.rplant.xyz:7170
WALLET=wallet-test
WORKER=host-test
THREADS=4
EOF
}

set_unit() { # <unit> <state> <enabled 0|1>
    printf '%s\n' "$2" > "$MOCK_STATE/$1.state"
    if [ "$3" = 1 ]; then
        : > "$MOCK_STATE/$1.enabled"
    else
        rm -f "$MOCK_STATE/$1.enabled"
    fi
}

unit_state() { cat "$MOCK_STATE/$1.state" 2>/dev/null || printf 'missing'; }
unit_enabled() {
    if [ -f "$MOCK_STATE/$1.enabled" ]; then printf 'yes'; else printf 'no'; fi
}

reset() {
    rm -rf "$MOCK_STATE"
    mkdir -p "$MOCK_STATE"
    : > "$MOCK_CALLS"
    write_env a
    write_env b
    set_unit syscached@a.service active 1
    set_unit syscached@b.service inactive 0
    set_unit syscached.service inactive 0
}

run() {
    rc=0
    out=$(sh "$script" "$@" 2>&1) || rc=$?
}

call_line() { # <exact call>
    grep -n -F -x "$1" "$MOCK_CALLS" | head -1 | cut -d: -f1
}

# --- show ----------------------------------------------------------------
reset
run show
assert_eq "$rc" 0
assert_contains "$out" 'profil aktif : a'
assert_contains "$out" 'profil boot  : a'
assert_contains "$out" 'syscached@b\.service +aktif=inactive +enabled=disabled +env=ada'

# --- switch a -> b: urutan stop, enable, start ---------------------------
reset
run switch b
assert_eq "$rc" 0
assert_contains "$out" 'PROFIL=b AKTIF'
assert_eq "$(unit_state syscached@a.service)" inactive
assert_eq "$(unit_state syscached@b.service)" active
assert_eq "$(unit_enabled syscached@a.service)" no
assert_eq "$(unit_enabled syscached@b.service)" yes

stop_line=$(call_line 'stop syscached@a.service')
disable_line=$(call_line 'disable syscached@a.service')
enable_line=$(call_line 'enable syscached@b.service')
start_line=$(call_line 'start syscached@b.service')
if [ -z "$stop_line" ] || [ -z "$disable_line" ] ||
    [ -z "$enable_line" ] || [ -z "$start_line" ]; then
    fail 'urutan switch tidak lengkap'
fi
[ "$stop_line" -lt "$disable_line" ] ||
    fail 'disable harus setelah stop sumber'
[ "$disable_line" -lt "$enable_line" ] ||
    fail 'enable target harus setelah disable sumber'
[ "$enable_line" -lt "$start_line" ] ||
    fail 'start target harus setelah enable target'

# --- switch b -> a memakai alias -----------------------------------------
run switch xcb
assert_eq "$rc" 0
assert_contains "$out" 'PROFIL=a AKTIF'
assert_eq "$(unit_state syscached@a.service)" active
assert_eq "$(unit_enabled syscached@a.service)" yes
assert_eq "$(unit_state syscached@b.service)" inactive
assert_eq "$(unit_enabled syscached@b.service)" no

run switch bloz
assert_eq "$rc" 0
assert_contains "$out" 'PROFIL=b AKTIF'

# --- profil sudah aktif: tidak ada mutasi --------------------------------
reset
run switch a
assert_eq "$rc" 0
assert_contains "$out" 'sudah aktif'
assert_not_contains "$(cat "$MOCK_CALLS")" '^stop '
assert_not_contains "$(cat "$MOCK_CALLS")" '^start '

# --- env tidak ada / placeholder: sumber tetap jalan ---------------------
reset
rm -f "$SYSD_ENV_DIR/b.env"
run switch b
[ "$rc" -ne 0 ] || fail 'switch tanpa env harus gagal'
assert_contains "$out" 'tidak ada'
assert_eq "$(unit_state syscached@a.service)" active
assert_not_contains "$(cat "$MOCK_CALLS")" '^stop '

reset
sed -i 's/^WALLET=.*/WALLET=ISI_WALLET_CONN/' "$SYSD_ENV_DIR/b.env"
run switch b
[ "$rc" -ne 0 ] || fail 'switch dengan placeholder harus gagal'
assert_contains "$out" 'placeholder'
assert_eq "$(unit_state syscached@a.service)" active
assert_not_contains "$(cat "$MOCK_CALLS")" '^stop '

# --- target gagal start: profil lama dipulihkan --------------------------
reset
export MOCK_START_FAIL=syscached@b.service
run switch b
unset MOCK_START_FAIL
[ "$rc" -ne 0 ] || fail 'start target yang gagal harus mengembalikan rc!=0'
assert_contains "$out" 'RECOVERY_OK'
assert_eq "$(unit_state syscached@a.service)" active
assert_eq "$(unit_enabled syscached@a.service)" yes
assert_eq "$(unit_state syscached@b.service)" inactive
assert_eq "$(unit_enabled syscached@b.service)" no

# --- sinyal saat stop: profil lama dinyalakan lagi -----------------------
reset
export MOCK_SIGNAL_ON_STOP=syscached@a.service
run switch b
unset MOCK_SIGNAL_ON_STOP
[ "$rc" -ne 0 ] || fail 'sinyal harus mengembalikan rc!=0'
assert_contains "$out" 'RECOVERY_OK'
assert_eq "$(unit_state syscached@a.service)" active
assert_eq "$(unit_state syscached@b.service)" inactive
assert_eq "$(unit_enabled syscached@b.service)" no

# --- migrasi dari unit legacy --------------------------------------------
reset
set_unit syscached@a.service inactive 0
set_unit syscached.service active 1
run switch a
assert_eq "$rc" 0
assert_contains "$out" 'PROFIL=a AKTIF'
assert_eq "$(unit_state syscached.service)" inactive
assert_eq "$(unit_enabled syscached.service)" no
assert_eq "$(unit_state syscached@a.service)" active
assert_eq "$(unit_enabled syscached@a.service)" yes
[ -n "$(call_line 'stop syscached.service')" ] ||
    fail 'unit legacy harus dihentikan'

# --- profil tak dikenal ---------------------------------------------------
reset
run switch c
[ "$rc" -ne 0 ] || fail 'profil c harus ditolak'
assert_contains "$out" 'tidak dikenal'
assert_eq "$(unit_state syscached@a.service)" active

printf 'OK: sysd_profile_test\n'
