#!/bin/sh
set -eu

repo=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
script=$repo/ops/fleet/xcb-status.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

mkdir -p "$tmp/bin" "$tmp/home/.ssh"
export HOME="$tmp/home"
export PATH="$tmp/bin:$PATH"
export XCB_MINER_ENV="$tmp/miner.env"
export MOCK_JOURNAL_LOG="$tmp/journal.log"
export MOCK_SSH_LOG="$tmp/ssh.log"
export MOCK_SYSTEMCTL_CALLS="$tmp/systemctl.calls"
export MOCK_STATE=active
export MOCK_PID=123
export MOCK_START='Fri 2026-11-28 16:00:00 UTC'

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_contains() {
    if ! printf '%s\n' "$1" | grep -Eq "$2"; then
        printf 'output was:\n%s\n' "$1" >&2
        fail "output missing: $2"
    fi
}

assert_not_contains() {
    if printf '%s\n' "$1" | grep -Eq "$2"; then
        fail "output unexpectedly contains: $2"
    fi
}

cat > "$tmp/bin/systemctl" <<'EOF'
#!/bin/sh
case "$*" in
    "is-active syscached") printf '%s\n' "${MOCK_STATE:-active}" ;;
    "show -p MainPID --value syscached") printf '%s\n' "${MOCK_PID:-123}" ;;
    "show -p ActiveEnterTimestamp --value syscached")
        case ${MOCK_START_MODE:-} in
            restart_once|restart_always)
                calls=0
                [ ! -f "$MOCK_SYSTEMCTL_CALLS" ] || read -r calls < "$MOCK_SYSTEMCTL_CALLS"
                calls=$((calls + 1))
                printf '%s\n' "$calls" > "$MOCK_SYSTEMCTL_CALLS"
                if [ "${MOCK_START_MODE}" = restart_once ]; then
                    if [ "$calls" -eq 1 ]; then
                        printf '%s\n' 'Fri 2026-11-28 16:00:00 UTC'
                    else
                        printf '%s\n' 'Sat 2026-11-28 16:01:02 UTC'
                    fi
                else
                    printf '%s\n' "Sat 2026-11-28 16:01:0${calls} UTC"
                fi
                ;;
            *) printf '%s\n' "${MOCK_START:-n/a}" ;;
        esac
        ;;
    *) exit 2 ;;
esac
EOF

cat > "$tmp/bin/sudo" <<'EOF'
#!/bin/sh
[ "${1:-}" != -n ] || shift
exec "$@"
EOF

cat > "$tmp/bin/journalctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_JOURNAL_LOG"
[ "${MOCK_JOURNAL_EMPTY:-0}" -eq 0 ] || exit 1
case "$*" in
    *'Auth error|reconnecting in|submit pool gagal'*)
        [ "${MOCK_JOURNAL_NO_ERRORS:-0}" -eq 0 ] || exit 1
        printf '%s\n' 'Auth error: invalid address' 'reconnecting in 2s' 'submit pool gagal'
        ;;
    *'New job'*)
        printf '%s\n' '[16:00:02.000] [sysd] New job abc123 target deadbeef'
        ;;
    *'stats'*)
        printf '%s\n' '[16:00:05.000] [stats] HR 1.89 kH/s (avg 2.20 kH/s) | A 2 R 0 W 0 | diff 4.04M | pool | job abc123'
        ;;
    *) exit 2 ;;
esac
EOF

cat > "$tmp/bin/curl" <<'EOF'
#!/bin/sh
case ${MOCK_CURL_FAIL:-0} in
    1) exit 22 ;;
esac
case "$*" in
    */accounts/*)
        printf '%s\n' '{"workersOnline":1,"workersOffline":0,"stats":{"lastShare":1700000000,"balance":1,"immature":0},"roundShares":1}'
        ;;
    */workers/*)
        printf '%s\n' '{"workers":{"workerX1":{"offline":false,"hr":1,"lastBeat":1700000000}}}'
        ;;
    *) exit 2 ;;
esac
EOF

cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >> "$MOCK_SSH_LOG"
case ${MOCK_SSH_MODE:-success} in
    hang) sleep 5 ;;
    partial)
        printf '%s\n' 'partial-row'
        exit 255
        ;;
    success)
        cat >/dev/null
        printf '%s\n' 'remote-ok'
        ;;
esac
EOF

chmod +x "$tmp/bin/"*

: > "$MOCK_JOURNAL_LOG"
output=$(XCBLBL=inactive-host MOCK_STATE=inactive MOCK_PID=0 MOCK_START=n/a \
    sh "$script" 2>&1)
assert_contains "$output" 'inactive-host[[:space:]]+inactive[[:space:]]+0[[:space:]]+belum ada baris stats'
[ ! -s "$MOCK_JOURNAL_LOG" ] || fail 'queried journal with an empty/n/a activation time'

: > "$MOCK_JOURNAL_LOG"
output=$(XCBLBL=active-host sh "$script" 2>&1)
assert_contains "$output" 'active-host[[:space:]]+active[[:space:]]+123[[:space:]]+2[[:space:]]+0[[:space:]]+1.89kH/s[[:space:]]+4.04M[[:space:]]+abc123[[:space:]]+3'
grep -q -- '--grep=' "$MOCK_JOURNAL_LOG" || fail 'journal queries were not filtered'
assert_not_contains "$output" 'reconnecting in 2s'

output=$(MOCK_JOURNAL_NO_ERRORS=1 XCBLBL=clean-host sh "$script" 2>&1)
assert_contains "$output" 'clean-host[[:space:]]+active[[:space:]]+123[[:space:]]+2[[:space:]]+0[[:space:]]+1.89kH/s[[:space:]]+4.04M[[:space:]]+abc123[[:space:]]+0'

# Host baru start: journalctl --grep tidak menemukan apa pun (exit 1). Itu
# bukan error izin dan tidak boleh dilaporkan sebagai "tidak bisa baca journal".
output=$(MOCK_JOURNAL_EMPTY=1 XCBLBL=starting-host sh "$script" 2>&1)
assert_contains "$output" 'starting-host[[:space:]]+active[[:space:]]+123[[:space:]]+belum ada baris stats'
assert_not_contains "$output" 'tidak bisa baca journal'

: > "$MOCK_SYSTEMCTL_CALLS"
: > "$MOCK_JOURNAL_LOG"
output=$(MOCK_START_MODE=restart_once XCBLBL=restart-host sh "$script" 2>&1)
assert_contains "$output" 'restart-host[[:space:]]+active[[:space:]]+123[[:space:]]+2[[:space:]]+0[[:space:]]+1.89kH/s[[:space:]]+4.04M[[:space:]]+abc123[[:space:]]+3'
[ "$(cat "$MOCK_SYSTEMCTL_CALLS")" -eq 4 ] || fail 'service restart was not retried'
grep -q 'Fri 2026-11-28 16:00:00 UTC' "$MOCK_JOURNAL_LOG" ||
    fail 'first journal window was not queried'
grep -q 'Sat 2026-11-28 16:01:02 UTC' "$MOCK_JOURNAL_LOG" ||
    fail 'journal window was not retried with the new activation time'

cat > "$tmp/fleet.hosts" <<'EOF'
  # comment with leading whitespace
  
  worker.1 = 10.0.0.2
EOF
export XCB_FLEET_HOSTS="$tmp/fleet.hosts"
: > "$MOCK_SSH_LOG"
output=$(MOCK_SSH_MODE=success SSH_USER=deploy SSH_KEY="$tmp/key" \
    sh "$script" -w wallet -H 2>&1)
assert_contains "$output" 'Belum tercatat di pool:[[:space:]]+worker\.1'
assert_contains "$output" 'remote-ok'
[ "$(grep -c '^deploy@10\.0\.0\.2$' "$MOCK_SSH_LOG")" -eq 1 ] ||
    fail 'remote host was not probed exactly once'
grep -q '^deploy@10\.0\.0\.2$' "$MOCK_SSH_LOG" ||
    fail 'configured SSH user was not used'
grep -q -- '-i' "$MOCK_SSH_LOG" || fail 'configured SSH identity was not passed'
grep -q '^StrictHostKeyChecking=yes$' "$MOCK_SSH_LOG" ||
    fail 'strict host-key checking was not enabled'
grep -q '^StrictHostKeyChecking=no$' "$MOCK_SSH_LOG" &&
    fail 'host-key checking was disabled'

cat > "$tmp/fleet.hosts" <<'EOF'
worker=10.0.0.2
EOF
: > "$MOCK_SSH_LOG"
set +e
output=$(MOCK_SSH_MODE=partial sh "$script" -w wallet -H 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'partial SSH output returned success'
assert_contains "$output" 'worker[[:space:]]+tidak terjangkau'
assert_not_contains "$output" 'partial-row'

set +e
output=$(MOCK_SSH_MODE=hang SSH_TIMEOUT=1 sh "$script" -w wallet -H 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'timed-out SSH returned success'
assert_contains "$output" 'worker[[:space:]]+timeout'

cat > "$tmp/fleet.hosts" <<'EOF'
worker' ; touch /tmp/xcb-status-test-injected=10.0.0.2
EOF
: > "$MOCK_SSH_LOG"
set +e
output=$(sh "$script" -w wallet -H 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'invalid fleet entry returned success'
assert_contains "$output" 'entri fleet.hosts tidak valid'
[ ! -s "$MOCK_SSH_LOG" ] || {
    cat "$MOCK_SSH_LOG" >&2
    fail 'invalid fleet label reached ssh'
}

cat > "$tmp/fleet.hosts" <<'EOF'
local=local
EOF
set +e
output=$(MOCK_CURL_FAIL=1 sh "$script" -w wallet -H 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'pool failure returned success'
assert_contains "$output" 'gagal mengambil akun'
assert_contains "$output" 'local[[:space:]]+active'

printf 'xcb-status tests: PASS\n'
