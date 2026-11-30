#!/bin/sh
set -eu

repo=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
script=$repo/ops/fleet/coin-switch.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
assert_contains() {
    printf '%s\n' "$1" | grep -Eq "$2" ||
        { printf 'output:\n%s\n' "$1" >&2; fail "missing: $2"; }
}
assert_not_contains() {
    if printf '%s\n' "$1" | grep -Eq "$2"; then fail "unexpected: $2"; fi
}

command -v jq >/dev/null 2>&1 || fail 'jq diperlukan untuk tes ini'

mkdir -p "$tmp/bin"
export PATH="$tmp/bin:$PATH"
export MOCK_SSH_LOG="$tmp/ssh.log"
export MOCK_SVC_STATE="$tmp/svc.state"
export XCB_MINER_ENV="$tmp/miner.env"
export XCB_SWITCH_ROOT="$tmp/snapshot"
export XCB_BIN="$tmp/bin/sysd"

# --- mocks ---------------------------------------------------------------

cat > "$tmp/bin/sysd" <<'EOF'
#!/bin/sh
printf '%s\n' 'xcb 1.0.0 (randomy, conn, bloz, zcd; test)'
EOF

cat > "$tmp/bin/sudo" <<'EOF'
#!/bin/sh
[ "${1:-}" != -n ] || shift
case ${1:-} in
    chown)
        # File tes dimiliki user yang menjalankan tes; kepemilikan root
        # tidak bisa dibuat di sini, jadi argumennya yang diverifikasi.
        [ "${2:-}" = root:root ] ||
            { printf 'chown mock: argumen tak terduga: %s\n' "$*" >&2; exit 126; }
        exit 0 ;;
    systemctl|ps|journalctl|install|cp|mktemp|tee|chmod|mv|rm|test|cat|mkdir|rmdir|awk)
        exec "$@" ;;
    "$XCB_BIN")
        exec "$@" ;;
    *)
        printf 'sudo mock menolak perintah tak terduga: %s\n' "$*" >&2
        exit 126 ;;
esac
EOF

cat > "$tmp/bin/systemctl" <<'EOF'
#!/bin/sh
read -r state pid < "$MOCK_SVC_STATE" 2>/dev/null || { state=inactive; pid=0; }
case $1 in
    is-active) printf '%s\n' "$state" ;;
    show) printf '%s\n' "$pid" ;;
    stop)
        [ "${MOCK_STOP_FAIL:-0}" = 0 ] || exit 1
        printf 'inactive 0\n' > "$MOCK_SVC_STATE" ;;
    start) printf 'active %s\n' "${MOCK_NEW_PID:-4242}" > "$MOCK_SVC_STATE" ;;
    *) exit 2 ;;
esac
EOF

cat > "$tmp/bin/ps" <<'EOF'
#!/bin/sh
[ "${MOCK_PS_FAIL:-0}" = 0 ] || exit 1
read -r state pid < "$MOCK_SVC_STATE" 2>/dev/null || exit 0
[ "$state" = active ] && printf 'sysd\n'
exit 0
EOF

cat > "$tmp/bin/journalctl" <<'EOF'
#!/bin/sh
[ "${MOCK_JOURNAL_READY:-1}" = 1 ] || exit 0
printf '%s\n' 'login pool OK (pool, plain) worker bz.fl' 'Dataset siap (FAST, hugepages)'
EOF

cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_SSH_LOG"
case " $* " in
    *" rollback "*)
        case "$*" in *"@${MOCK_NO_SNAPSHOT_DEST:-none} "*)
            printf 'NO_SNAPSHOT stamp=x\n'; exit 3 ;; esac
        printf 'ROLLBACK_OK stamp=x state=active\n'; exit 0 ;;
    *" preflight "*)
        case "$*" in *"@${MOCK_SSH_FAIL_DEST:-none} "*)
            printf 'preflight gagal\n'; exit 1 ;; esac
        printf 'PREFLIGHT_OK version=v pid=1\n'; exit 0 ;;
    *" switch "*)
        printf 'SWITCH_OK stamp=x algo=bloz version=v pid=4242\n'; exit 0 ;;
esac
exit 99
EOF

chmod +x "$tmp/bin/"*

write_inventory() {
    inv_file=$1
    inv_last_nl=${2:-1}
    : > "$inv_file"
    n=0
    for host in fl ai-workers-1 ai-workers-2 ai-workers-3 ai-workers-4 \
                security-learning agents-1 agents-2 agents-3 agents-4 micro; do
        n=$((n + 1))
        if [ "$n" -eq 11 ] && [ "$inv_last_nl" -eq 0 ]; then
            printf '%s|%s' "$host" "$host" >> "$inv_file"
        else
            printf '%s|%s\n' "$host" "$host" >> "$inv_file"
        fi
    done
}

# --- inventory and option validation -------------------------------------

write_inventory "$tmp/hosts"
out=$(sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 --wallet bzaddress \
    --hosts "$tmp/hosts" --canary fl --dry-run)
assert_contains "$out" 'DRY-RUN: tidak ada koneksi'
assert_not_contains "$out" 'bzaddress'
[ ! -e "$MOCK_SSH_LOG" ] || fail 'dry-run contacted ssh'

head -n 10 "$tmp/hosts" > "$tmp/short"
if sh "$script" switch --algo randomy --pool pool.example:8008 --wallet xcbwallet \
    --hosts "$tmp/short" --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted inventory without all 11 hosts'
fi

write_inventory "$tmp/dupn"
printf 'fl|other\n' >> "$tmp/dupn"
if sh "$script" switch --algo bloz --pool p:1 --wallet w --hosts "$tmp/dupn" \
    --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted duplicate worker'
fi

write_inventory "$tmp/dupd"
sed -i 's/^micro|micro$/micro|fl/' "$tmp/dupd"
if sh "$script" switch --algo bloz --pool p:1 --wallet w --hosts "$tmp/dupd" \
    --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted duplicate destination'
fi

write_inventory "$tmp/nomicro"
sed -i 's/^micro|micro$/microx|microx/' "$tmp/nomicro"
if sh "$script" switch --algo bloz --pool p:1 --wallet w --hosts "$tmp/nomicro" \
    --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted inventory without micro'
fi

if sh "$script" switch --algo unknown --pool p:1 --wallet w --hosts "$tmp/hosts" \
    --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted unsupported algorithm'
fi
if sh "$script" switch --algo bloz --pool 'bad pool' --wallet w --hosts "$tmp/hosts" \
    --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted invalid pool'
fi
if sh "$script" switch --algo bloz --pool p:1 --wallet w --hosts "$tmp/hosts" \
    --canary nothere --dry-run >/dev/null 2>&1; then
    fail 'accepted unknown canary'
fi
if sh "$script" switch --algo bloz --pool p:1 --wallet w --hosts "$tmp/hosts" \
    --canary fl --only fl --dry-run >/dev/null 2>&1; then
    fail 'accepted --only on switch'
fi
WAIT_S=08 sh "$script" switch --algo bloz --pool p:1 --wallet w \
    --hosts "$tmp/hosts" --canary fl --dry-run >/dev/null 2>&1 ||
    fail 'WAIT_S with leading zero was rejected instead of normalized'
[ ! -e "$MOCK_SSH_LOG" ] || fail 'validation errors contacted ssh'

# --- verify-bloz ---------------------------------------------------------

now=$(date +%s)
cat > "$tmp/first.json" <<EOF
{"miners":[
 {"name":"fl","last_share":$((now - 120))},
 {"name":"worker2","last_share":$((now - 60))},
 {"name":"worker3","last_share":1000}
]}
EOF
cat > "$tmp/second.json" <<EOF
{"miners":[
 {"name":"fl","last_share":$((now - 60))},
 {"name":"worker2","last_share":$((now - 60))},
 {"name":"worker3","last_share":2000}
]}
EOF
cat > "$tmp/bin/curl" <<'EOF'
#!/bin/sh
n=0
[ ! -f "$MOCK_CURL_COUNT" ] || read -r n < "$MOCK_CURL_COUNT"
n=$((n + 1))
printf '%s\n' "$n" > "$MOCK_CURL_COUNT"
if [ "$n" -eq 1 ]; then cat "$MOCK_CURL_FIRST"; else cat "$MOCK_CURL_SECOND"; fi
EOF
chmod +x "$tmp/bin/curl"
export MOCK_CURL_COUNT="$tmp/curl.count" MOCK_CURL_FIRST="$tmp/first.json" \
    MOCK_CURL_SECOND="$tmp/second.json"

printf 'fl\nworker2\nworker3\nworker4\n' > "$tmp/workers"
set +e
out=$(sh "$script" verify-bloz --wallet bzaddress --workers "$tmp/workers" \
    --max-age 1800 --sample-interval 1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'incomplete pool verification returned success'
assert_contains "$out" 'fl SHARE_ADVANCED'
assert_contains "$out" 'worker2 NO_NEW_SHARE'
assert_contains "$out" 'worker3 STALE'
assert_contains "$out" 'worker4 MISSING_OR_NO_SHARE'

printf '# hanya komentar\n' > "$tmp/empty-workers"
if sh "$script" verify-bloz --wallet bzaddress --workers "$tmp/empty-workers" \
    --sample-interval 1 >/dev/null 2>&1; then
    fail 'empty worker list returned success'
fi

printf '%s\n' '{"miners":{}}' > "$tmp/bad.json"
if MOCK_CURL_FIRST="$tmp/bad.json" MOCK_CURL_SECOND="$tmp/bad.json" \
    sh "$script" verify-bloz --wallet bzaddress --workers "$tmp/workers" \
    --sample-interval 1 >/dev/null 2>&1; then
    fail 'bad schema returned success'
fi

# --- canary gating and inventory snapshot --------------------------------

: > "$MOCK_SSH_LOG"
set +e
sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 --wallet bzaddress \
    --hosts "$tmp/hosts" --canary fl < /dev/null >/dev/null 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail 'switch continued past canary at EOF'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 1 ] || fail 'rollout did not stop after canary'

: > "$MOCK_SSH_LOG"
set +e
printf 'yes\n' | sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 --wallet bzaddress \
    --hosts "$tmp/hosts" --canary fl >/dev/null 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail 'non-exact confirmation continued the rollout'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 1 ] || fail 'non-exact confirmation switched another host'

: > "$MOCK_SSH_LOG"
printf 'CONTINUE\n' | sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 --wallet bzaddress \
    --hosts "$tmp/hosts" --canary fl >/dev/null 2>&1 || fail 'full rollout failed'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 11 ] || fail 'CONTINUE did not switch every host once'

# Inventory whose last row has no trailing newline must not be skipped.
write_inventory "$tmp/nonl" 0
: > "$MOCK_SSH_LOG"
printf 'CONTINUE\n' | sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 --wallet bzaddress \
    --hosts "$tmp/nonl" --canary fl >/dev/null 2>&1 || fail 'rollout with unterminated inventory failed'
[ "$(grep -c ' preflight$' "$MOCK_SSH_LOG")" -eq 11 ] || fail 'last inventory row was not preflighted'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 11 ] || fail 'last inventory row was not switched'
grep -q '@micro .* switch ' "$MOCK_SSH_LOG" || fail 'micro was not switched'

# A preflight failure anywhere must abort before any switch.
: > "$MOCK_SSH_LOG"
set +e
MOCK_SSH_FAIL_DEST=micro sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 \
    --wallet bzaddress --hosts "$tmp/hosts" --canary fl < /dev/null >/dev/null 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail 'preflight failure returned success'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 0 ] || fail 'switch ran despite failed preflight'

# --- remote switch -------------------------------------------------------

printf 'active 4242\n' > "$MOCK_SVC_STATE"
cat > "$XCB_MINER_ENV" <<'EOF'
ALGO=randomy
POOL=sg.catchthatrabbit.com:8008
WALLET=oldwallet
WORKER=fl
THREADS=4
EOF
chmod 600 "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/miner.env.orig"

out=$(XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 bzaddress 20261201-010101 08 2>&1) ||
    fail 'remote switch failed'
assert_contains "$out" 'SWITCH_OK stamp=20261201-010101'
assert_contains "$(cat "$XCB_MINER_ENV")" '^ALGO=bloz$'
assert_contains "$(cat "$XCB_MINER_ENV")" '^POOL=eu\.rplant\.xyz:7170$'
assert_contains "$(cat "$XCB_MINER_ENV")" '^WALLET=bzaddress$'
assert_contains "$(cat "$XCB_MINER_ENV")" '^WORKER=fl$'
assert_contains "$(cat "$XCB_MINER_ENV")" '^THREADS=4$'
[ "$(stat -c %a "$XCB_MINER_ENV")" = 600 ] || fail 'config mode was not 0600'
cmp -s "$XCB_SWITCH_ROOT-20261201-010101/miner.env" "$tmp/miner.env.orig" ||
    fail 'snapshot did not keep the pre-switch config'

# Indented duplicate keys must all be rewritten, otherwise the old value wins.
cat > "$XCB_MINER_ENV" <<'EOF'
ALGO=randomy
POOL=sg.catchthatrabbit.com:8008
WALLET=oldwallet
WORKER=fl
THREADS=4
  ALGO=randomy
EOF
cp "$XCB_MINER_ENV" "$tmp/miner.env.orig"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 bzaddress 20261201-030303 5 \
    >/dev/null 2>&1 || fail 'switch with indented duplicate failed'
[ "$(grep -c '^ALGO=bloz$' "$XCB_MINER_ENV")" -eq 2 ] || fail 'duplicate ALGO was not fully rewritten'
assert_not_contains "$(cat "$XCB_MINER_ENV")" 'ALGO=randomy'

# Unready target must restore the previous config and restart the miner.
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
out=$(MOCK_JOURNAL_READY=0 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-020202 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'unready target returned success'
assert_contains "$out" 'RECOVERY_OK'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'failed switch did not restore the old config'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = active ] || fail 'failed switch left the service stopped'

# A failing ps probe must abort before the config is replaced.
printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
MOCK_PS_FAIL=1 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-040404 5 >/dev/null 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail 'ps failure was ignored'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'ps failure still replaced the config'

# --- remote rollback -----------------------------------------------------

mkdir -p "$XCB_SWITCH_ROOT-ROLL1"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_SWITCH_ROOT-ROLL1/miner.env"
printf 'active\n' > "$XCB_SWITCH_ROOT-ROLL1/service.state"
printf 'ALGO=bloz\nPOOL=new:2\nWALLET=bzaddress\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
out=$(XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLL1 2>&1) || fail 'rollback failed'
assert_contains "$out" 'ROLLBACK_OK stamp=ROLL1'
assert_contains "$(cat "$XCB_MINER_ENV")" '^ALGO=randomy$'
assert_contains "$(cat "$XCB_MINER_ENV")" '^WALLET=oldwallet$'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = active ] || fail 'rollback did not restore the active state'

mkdir -p "$XCB_SWITCH_ROOT-ROLL2"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_SWITCH_ROOT-ROLL2/miner.env"
printf 'inactive\n' > "$XCB_SWITCH_ROOT-ROLL2/service.state"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLL2 >/dev/null 2>&1 || fail 'inactive rollback failed'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = inactive ] || fail 'rollback started a service that was inactive'

printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
MOCK_STOP_FAIL=1 XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLL1 >/dev/null 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail 'rollback ignored a failed stop'

# --- controller rollback: missing snapshot is skipped, not fatal ----------

: > "$MOCK_SSH_LOG"
out=$(MOCK_NO_SNAPSHOT_DEST=ai-workers-2 sh "$script" rollback --hosts "$tmp/hosts" --stamp S1 2>&1) ||
    fail 'rollback aborted on a host without snapshot'
assert_contains "$out" 'rollback: 10 dipulihkan, 1 tanpa snapshot, 0 gagal'

if sh "$script" rollback --hosts "$tmp/hosts" --stamp S1 --only nothere >/dev/null 2>&1; then
    fail 'unknown --only worker returned success'
fi
[ "$(grep -c ' rollback ' "$MOCK_SSH_LOG")" -eq 11 ] || fail 'rollback did not contact every host once'

printf 'coin-switch tests: PASS\n'
