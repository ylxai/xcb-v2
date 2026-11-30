#!/bin/sh
set -eu
repo=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
script=$repo/ops/fleet/coin-switch.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
assert_contains() { printf '%s\n' "$1" | grep -Eq "$2" || fail "missing: $2"; }

# A valid inventory is required, but dry-run must not invoke ssh.
: > "$tmp/hosts"
for host in fl ai-workers-1 ai-workers-2 ai-workers-3 ai-workers-4 security-learning agents-1 agents-2 agents-3 agents-4 micro; do
    printf '%s|%s\n' "$host" "$host" >> "$tmp/hosts"
done
mkdir -p "$tmp/bin"
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_SSH_LOG"
exit "${MOCK_SSH_EXIT:-99}"
EOF
chmod +x "$tmp/bin/ssh"
export PATH="$tmp/bin:$PATH" MOCK_SSH_LOG="$tmp/ssh.log"
out=$(sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 --wallet bzaddress \
    --hosts "$tmp/hosts" --canary fl --dry-run)
assert_contains "$out" 'DRY-RUN: tidak ada koneksi'
[ ! -e "$MOCK_SSH_LOG" ] || fail 'dry-run contacted ssh'

# Invalid or incomplete inventory fails before SSH.
head -n 10 "$tmp/hosts" > "$tmp/short"
if sh "$script" switch --algo randomy --pool pool.example:8008 --wallet xcbwallet \
    --hosts "$tmp/short" --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted inventory without all 11 hosts'
fi
if sh "$script" switch --algo unknown --pool pool.example:8008 --wallet xcbwallet \
    --hosts "$tmp/hosts" --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted unsupported algorithm'
fi
[ ! -e "$MOCK_SSH_LOG" ] || fail 'preflight validation contacted ssh'

# Verify BLOZ response parsing and last_share freshness using mocked curl/jq.
cat > "$tmp/bin/curl" <<'EOF'
#!/bin/sh
printf '%s\n' '{"miners":[{"name":"fl","last_share":1700000000},{"name":"worker2","last_share":1}]}'
EOF
cat > "$tmp/bin/jq" <<'EOF'
#!/bin/sh
if [ "$1" = -e ]; then cat >/dev/null; printf true; exit 0; fi
worker=
while [ "$#" -gt 0 ]; do
    [ "$1" = --arg ] && { worker=$3; shift 3; continue; }
    shift
done
n=0
[ ! -f "$MOCK_JQ_CALLS.$worker" ] || read -r n < "$MOCK_JQ_CALLS.$worker"
n=$((n + 1))
printf '%s\n' "$n" > "$MOCK_JQ_CALLS.$worker"
case $worker:$n in
    fl:1) printf '1600000000\n' ;;
    fl:2) printf '1700000000\n' ;;
    worker2:*) printf '1\n' ;;
    worker3:1) printf '1000\n' ;;
    worker3:2) printf '2000\n' ;;
    *) : ;;
esac
EOF
chmod +x "$tmp/bin/curl" "$tmp/bin/jq"
printf 'fl\nworker2\nworker3\n' > "$tmp/workers"
set +e
out=$(MOCK_JQ_CALLS="$tmp/jq.calls" sh "$script" verify-bloz --wallet bzaddress \
    --workers "$tmp/workers" --max-age 100000000 --sample-interval 1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'non-advancing worker returned success'
assert_contains "$out" 'fl SHARE_ADVANCED'
assert_contains "$out" 'worker2 NO_NEW_SHARE'
assert_contains "$out" 'worker3 STALE'

# Canary must gate the rollout: without CONTINUE only the canary is switched.
: > "$MOCK_SSH_LOG"
set +e
out=$(MOCK_SSH_EXIT=0 sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 \
    --wallet bzaddress --hosts "$tmp/hosts" --canary fl < /dev/null 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'switch continued past the canary without CONTINUE'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 1 ] || fail 'rollout did not stop after the canary'

# Remote switch path: snapshot, stop, atomic config write, start, readiness.
cat > "$tmp/bin/sudo" <<'EOF'
#!/bin/sh
[ "${1:-}" != -n ] || shift
exec "$@"
EOF
cat > "$tmp/bin/chown" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$tmp/bin/systemctl" <<'EOF'
#!/bin/sh
read -r state pid < "$MOCK_SVC_STATE" 2>/dev/null || { state=inactive; pid=0; }
case "$1" in
    is-active) printf '%s\n' "$state" ;;
    show) printf '%s\n' "$pid" ;;
    stop) printf 'inactive 0\n' > "$MOCK_SVC_STATE" ;;
    start) printf 'active 4242\n' > "$MOCK_SVC_STATE" ;;
    *) exit 2 ;;
esac
EOF
cat > "$tmp/bin/ps" <<'EOF'
#!/bin/sh
read -r state pid < "$MOCK_SVC_STATE" 2>/dev/null
[ "$state" = active ] && printf 'sysd\n'
exit 0
EOF
cat > "$tmp/bin/journalctl" <<'EOF'
#!/bin/sh
[ "${MOCK_JOURNAL_READY:-1}" = 1 ] || exit 0
printf '%s\n' 'login pool OK (pool, plain) worker bz.fl' 'Dataset siap (FAST, hugepages)'
EOF
cat > "$tmp/bin/sysd" <<'EOF'
#!/bin/sh
printf '%s\n' 'xcb 1.0.0 (randomy, conn, bloz, zcd; test)'
EOF
chmod +x "$tmp/bin/sudo" "$tmp/bin/chown" "$tmp/bin/systemctl" "$tmp/bin/ps" \
    "$tmp/bin/journalctl" "$tmp/bin/sysd"
printf 'active 4242\n' > "$tmp/svc.state"
export MOCK_SVC_STATE="$tmp/svc.state" XCB_MINER_ENV="$tmp/miner.env" \
    XCB_SWITCH_ROOT="$tmp/snapshot-root" XCB_BIN="$tmp/bin/sysd"

cat > "$tmp/miner.env" <<'EOF'
ALGO=randomy
POOL=sg.catchthatrabbit.com:8008
WALLET=oldwallet
WORKER=fl
THREADS=4
EOF
chmod 600 "$tmp/miner.env"
cp "$tmp/miner.env" "$tmp/miner.env.orig"

out=$(XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 bzaddress 20261201-010101 5 2>&1) ||
    fail 'remote switch failed'
assert_contains "$out" 'SWITCH_OK stamp=20261201-010101'
assert_contains "$(cat "$tmp/miner.env")" '^ALGO=bloz$'
assert_contains "$(cat "$tmp/miner.env")" '^POOL=eu\.rplant\.xyz:7170$'
assert_contains "$(cat "$tmp/miner.env")" '^WALLET=bzaddress$'
assert_contains "$(cat "$tmp/miner.env")" '^WORKER=fl$'
assert_contains "$(cat "$tmp/miner.env")" '^THREADS=4$'
[ "$(stat -c %a "$tmp/miner.env")" = 600 ] || fail 'config mode was not 0600'
cmp -s "$tmp/snapshot-root-20261201-010101/miner.env" "$tmp/miner.env.orig" ||
    fail 'snapshot did not keep the pre-switch config'

# A target that never becomes ready must restore the previous config.
cp "$tmp/miner.env.orig" "$tmp/miner.env"
printf 'active 4242\n' > "$tmp/svc.state"
set +e
out=$(MOCK_JOURNAL_READY=0 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 bzaddress 20261201-020202 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'unready target returned success'
cmp -s "$tmp/miner.env" "$tmp/miner.env.orig" || fail 'failed switch did not restore the old config'
[ "$(cut -d' ' -f1 "$tmp/svc.state")" = active ] || fail 'failed switch left the service stopped'

# Rollback restores config and service state from a snapshot.
mkdir -p "$tmp/snapshot-root-ROLL1"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$tmp/snapshot-root-ROLL1/miner.env"
printf 'active\n' > "$tmp/snapshot-root-ROLL1/service.state"
printf 'ALGO=bloz\nPOOL=new:2\nWALLET=bzaddress\nWORKER=fl\nTHREADS=4\n' > "$tmp/miner.env"
out=$(XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLL1 2>&1) || fail 'rollback failed'
assert_contains "$out" 'ROLLBACK_OK stamp=ROLL1'
assert_contains "$(cat "$tmp/miner.env")" '^ALGO=randomy$'
assert_contains "$(cat "$tmp/miner.env")" '^WALLET=oldwallet$'

printf 'coin-switch tests: PASS\n'
