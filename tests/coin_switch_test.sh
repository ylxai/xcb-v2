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
printf 'ssh called\n' >> "$MOCK_SSH_LOG"
exit 99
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

printf 'coin-switch tests: PASS\n'
