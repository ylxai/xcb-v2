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
export MOCK_SVC_CALLS="$tmp/svc.calls"
export XCB_MINER_ENV="$tmp/miner.env"
export XCB_SWITCH_ROOT="$tmp/snapshot"
export XCB_BIN="$tmp/bin/sysd"

# --- mocks ---------------------------------------------------------------

cat > "$tmp/bin/sysd" <<'EOF'
#!/bin/sh
if [ "${MOCK_BIN_SIGNAL:-0}" = 1 ]; then
    kill -TERM "$PPID"
    exit 0
fi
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
printf '%s\n' "$1" >> "$MOCK_SVC_CALLS"
case $1 in
    is-active|stop|start)
        [ "${2:-syscached}" = syscached ] ||
            { printf 'unit tak terduga: %s\n' "${2:-}" >&2; exit 2; } ;;
    show)
        for a in "$@"; do last=$a; done
        [ "$last" = syscached ] ||
            { printf 'unit tak terduga: %s\n' "$last" >&2; exit 2; } ;;
esac
read -r state pid < "$MOCK_SVC_STATE" 2>/dev/null || { state=inactive; pid=0; }
case $1 in
    is-active)
        printf '%s\n' "$state"
        [ "$state" = active ] || exit 3 ;;
    show) printf '%s\n' "$pid" ;;
    stop)
        [ "${MOCK_STOP_FAIL:-0}" = 0 ] || exit 1
        if [ "${MOCK_STOP_SIGNAL:-0}" = 1 ]; then
            # Sinyal tiba saat systemctl stop berjalan: unit sudah berhenti,
            # lalu skrip menerima TERM.
            printf 'inactive 0\n' > "$MOCK_SVC_STATE"
            kill -TERM "$PPID"
            exit 0
        fi
        printf 'inactive 0\n' > "$MOCK_SVC_STATE"
        [ "${MOCK_STOP_NONZERO:-0}" = 0 ] || exit 1 ;;
    start)
        [ "${MOCK_START_FAIL:-0}" = 0 ] || exit 1
        if [ "${MOCK_START_FAIL_ONCE:-0}" = 1 ] && [ ! -e "$MOCK_SVC_STATE.once" ]; then
            : > "$MOCK_SVC_STATE.once"
            exit 1
        fi
        printf 'active %s\n' "${MOCK_NEW_PID:-4242}" > "$MOCK_SVC_STATE" ;;
    *) exit 2 ;;
esac
EOF

cat > "$tmp/bin/ps" <<'EOF'
#!/bin/sh
[ "${MOCK_PS_FAIL:-0}" = 0 ] || exit 1
read -r state pid < "$MOCK_SVC_STATE" 2>/dev/null || exit 0
[ "${MOCK_PS_FAIL_STOPPED:-0}" = 0 ] || [ "$state" = active ] || exit 1
if [ "${MOCK_EXTRA_PROC:-0}" = 2 ]; then
    printf 'sysd\nxcb\n'
elif [ "$state" = active ] || [ "${MOCK_EXTRA_PROC:-0}" = 1 ]; then
    printf 'sysd\n'
fi
exit 0
EOF

cat > "$tmp/bin/journalctl" <<'EOF'
#!/bin/sh
[ "${MOCK_JOURNAL_READY:-1}" = 1 ] || exit 0
pid_arg=
since_arg=
for a in "$@"; do
    case $a in
        _PID=*) pid_arg=${a#_PID=} ;;
        --since=*) since_arg=${a#--since=} ;;
        @*) since_arg=$a ;;
    esac
done
[ -z "${MOCK_JOURNAL_PID:-}" ] || [ "$pid_arg" = "$MOCK_JOURNAL_PID" ] || exit 0
[ -z "${MOCK_JOURNAL_REQUIRE_SINCE:-}" ] || [ -n "$since_arg" ] || exit 0
printf '%s\n' 'login pool OK (pool, plain) worker bz.fl' 'Dataset siap (FAST, hugepages)'
if [ "${MOCK_JOURNAL_BLOZ_READY:-1}" = 1 ]; then
    printf '%s\n' 'miner jalan: 4 thread, tinggi 1, diff 100'
fi
EOF

cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_SSH_LOG"
case " $* " in
    *" rollback "*)
        case "$*" in *"@${MOCK_NO_SNAPSHOT_DEST:-none} "*)
            printf 'NO_SNAPSHOT stamp=x\n'; exit 3 ;; esac
        case "$*" in *"@${MOCK_ROLLBACK_FAIL_DEST:-none} "*)
            printf 'rollback gagal\n'; exit 1 ;; esac
        printf 'ROLLBACK_OK stamp=x state=active\n'; exit 0 ;;
    *" preflight"*)
        case "$*" in *"@${MOCK_SSH_FAIL_DEST:-none} "*)
            printf 'preflight gagal\n'; exit 1 ;; esac
        printf 'PREFLIGHT_OK version=v pid=1\n'; exit 0 ;;
    *" switch "*)
        case "$*" in *"@${MOCK_SWITCH_FAIL_DEST:-none} "*)
            printf 'switch gagal\n'; exit 1 ;; esac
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
sed -i 's/^agents-4|agents-4$/fl|agents-4/' "$tmp/dupn"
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

write_inventory "$tmp/badvia"
sed -i 's/^ai-workers-1|ai-workers-1$/ai-workers-1|ai-workers-1|-bad/' "$tmp/badvia"
if sh "$script" switch --algo bloz --pool p:1 --wallet w --hosts "$tmp/badvia" \
    --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted invalid gateway field'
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
for badpool in 'bad pool' ':' 'pool.example' 'pool.example:abc' 'pool.example:0' \
               'pool.example:99999' 'pool.example:999999999999999999999999'; do
    if sh "$script" switch --algo bloz --pool "$badpool" --wallet w --hosts "$tmp/hosts" \
        --canary fl --dry-run >/dev/null 2>&1; then
        fail "accepted invalid pool: $badpool"
    fi
done
if sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 --hosts "$tmp/hosts" \
    --wallet >/dev/null 2>&1; then
    fail 'accepted option without value'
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
 {"ID":"fl","last_share":$((now - 120))},
 {"ID":"worker2","last_share":$((now - 60))},
 {"name":"worker3","last_share":1000}
]}
EOF
cat > "$tmp/second.json" <<EOF
{"miners":[
 {"ID":"fl","last_share":$((now - 60))},
 {"ID":"worker2","last_share":$((now - 60))},
 {"name":"worker3","last_share":2000},
 {"ID":"worker5","last_share":$((now - 30))}
]}
EOF
cat > "$tmp/bin/curl" <<'EOF'
#!/bin/sh
url=
for a in "$@"; do url=$a; done
if [ -n "${MOCK_EXPECT_WALLET:-}" ]; then
    case $url in *"/blockzero/$MOCK_EXPECT_WALLET") ;; *)
        printf 'curl mock: URL tak terduga: %s\n' "$url" >&2
        exit 22 ;;
    esac
fi
n=0
[ ! -f "$MOCK_CURL_COUNT" ] || read -r n < "$MOCK_CURL_COUNT"
n=$((n + 1))
printf '%s\n' "$n" > "$MOCK_CURL_COUNT"
if [ "$n" -eq 1 ]; then cat "$MOCK_CURL_FIRST"; else cat "$MOCK_CURL_SECOND"; fi
EOF
chmod +x "$tmp/bin/curl"
export MOCK_CURL_COUNT="$tmp/curl.count" MOCK_CURL_FIRST="$tmp/first.json" \
    MOCK_CURL_SECOND="$tmp/second.json" MOCK_EXPECT_WALLET=bzaddress

printf 'fl\nworker2\nworker3\nworker4\nworker5\n' > "$tmp/workers"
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
assert_contains "$out" 'worker5 NO_BASELINE'

# Semua worker sehat: verifier harus bisa menyatakan sukses.
printf 'fl\n' > "$tmp/workers-ok"
: > "$tmp/curl.count"
out=$(sh "$script" verify-bloz --wallet bzaddress --workers "$tmp/workers-ok" \
    --max-age 1800 --sample-interval 1) || fail 'healthy workers were not accepted'
assert_contains "$out" 'fl SHARE_ADVANCED'

: > "$tmp/curl.count"
if sh "$script" verify-bloz --wallet bzaddress --workers "$tmp/workers-ok" \
    --sample-interval 00 >/dev/null 2>&1; then
    fail 'accepted --sample-interval 00'
fi
[ ! -s "$tmp/curl.count" ] || fail 'invalid --sample-interval still called the pool'
: > "$tmp/curl.count"
if sh "$script" verify-bloz --wallet bzaddress --workers "$tmp/workers-ok" \
    --dry-run >/dev/null 2>&1; then
    fail 'verify-bloz accepted --dry-run'
fi
[ ! -s "$tmp/curl.count" ] || fail 'verify-bloz --dry-run still called the pool'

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

# Worker di belakang gateway: skrip harus ssh bersarang lewat gateway, bukan
# menghubungi worker dengan kunci mesin operator.
write_inventory "$tmp/viahosts"
sed -i 's/^ai-workers-1|ai-workers-1$/ai-workers-1|ai-workers-1|fl/' "$tmp/viahosts"
: > "$MOCK_SSH_LOG"
printf 'CONTINUE\n' | sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 \
    --wallet bzaddress --hosts "$tmp/viahosts" --canary micro >/dev/null 2>&1 ||
    fail 'rollout with via inventory failed'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 11 ] || fail 'via rollout did not switch every host'
grep -Fq "ubuntu@fl ssh -o BatchMode=yes -o ConnectTimeout=8 ubuntu@ai-workers-1 'sudo -n env XCB_SWITCH_REMOTE=1 sh -s -- switch" \
    "$MOCK_SSH_LOG" || fail 'via host was not reached through its gateway'
grep -q '@micro sudo -n env XCB_SWITCH_REMOTE=1' "$MOCK_SSH_LOG" ||
    fail 'direct host was sent through a gateway'

# Destination boleh membawa user sendiri (mis. micro memakai akun eouser).
write_inventory "$tmp/userhosts"
sed -i 's/^micro|micro$/micro|eouser@203.0.113.9/' "$tmp/userhosts"
: > "$MOCK_SSH_LOG"
printf 'CONTINUE\n' | sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 \
    --wallet bzaddress --hosts "$tmp/userhosts" --canary micro >/dev/null 2>&1 ||
    fail 'rollout with user-qualified destination failed'
grep -q 'eouser@203.0.113.9 sudo -n env XCB_SWITCH_REMOTE=1' "$MOCK_SSH_LOG" ||
    fail 'user-qualified destination was not used'

write_inventory "$tmp/baduser"
sed -i 's/^micro|micro$/micro|@203.0.113.9/' "$tmp/baduser"
if sh "$script" switch --algo bloz --pool p:1 --wallet w --hosts "$tmp/baduser" \
    --canary fl --dry-run >/dev/null 2>&1; then
    fail 'accepted destination with empty user'
fi

# Canary boleh bukan baris pertama: micro harus tetap di-switch lebih dulu.
: > "$MOCK_SSH_LOG"
printf 'CONTINUE\n' | sh "$script" switch --algo bloz --pool eu.rplant.xyz:7170 --wallet bzaddress \
    --hosts "$tmp/hosts" --canary micro >/dev/null 2>&1 || fail 'rollout with micro canary failed'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 11 ] || fail 'micro canary rollout did not switch every host'
first_switch=$(grep ' switch ' "$MOCK_SSH_LOG" | head -n 1)
case $first_switch in *'@micro '*) ;; *) fail 'micro canary was not switched first' ;; esac

# Kegagalan canary harus menghentikan rollout walau CONTINUE sudah diantre.
: > "$MOCK_SSH_LOG"
set +e
printf 'CONTINUE\n' | MOCK_SWITCH_FAIL_DEST=micro sh "$script" switch --algo bloz \
    --pool eu.rplant.xyz:7170 --wallet bzaddress --hosts "$tmp/hosts" --canary micro \
    >/dev/null 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail 'failed canary returned success'
[ "$(grep -c ' switch ' "$MOCK_SSH_LOG")" -eq 1 ] || fail 'rollout continued after a failed canary'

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

printf 'active 1111\n' > "$MOCK_SVC_STATE"
cat > "$XCB_MINER_ENV" <<'EOF'
ALGO=randomy
POOL=sg.catchthatrabbit.com:8008
WALLET=oldwallet
WORKER=fl
THREADS=4
EOF
chmod 600 "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/miner.env.orig"

# Preflight remote langsung: sehat diterima, service mati dan miner ganda ditolak.
XCB_SWITCH_REMOTE=1 sh "$script" preflight >/dev/null 2>&1 ||
    fail 'remote preflight rejected a healthy host'
printf 'inactive 0\n' > "$MOCK_SVC_STATE"
if XCB_SWITCH_REMOTE=1 sh "$script" preflight >/dev/null 2>&1; then
    fail 'preflight accepted an inactive service'
fi
printf 'active 1111\n' > "$MOCK_SVC_STATE"
if MOCK_EXTRA_PROC=2 XCB_SWITCH_REMOTE=1 sh "$script" preflight >/dev/null 2>&1; then
    fail 'preflight accepted two miners'
fi
printf 'LOG_LEVEL=warn\n' >> "$XCB_MINER_ENV"
if XCB_SWITCH_REMOTE=1 sh "$script" preflight >/dev/null 2>&1; then
    fail 'preflight accepted LOG_LEVEL=warn'
fi
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"

out=$(MOCK_JOURNAL_PID=4242 MOCK_JOURNAL_REQUIRE_SINCE=1 \
    XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 bzaddress 20261201-010101 08 2>&1) ||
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

# Stamp yang sama tidak boleh menimpa snapshot atau config yang sudah ada.
cp "$XCB_MINER_ENV" "$tmp/after-first"
set +e
out=$(XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 bzaddress \
    20261201-010101 5 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'reused stamp was accepted'
assert_contains "$out" 'snapshot sudah ada'
cmp -s "$XCB_MINER_ENV" "$tmp/after-first" || fail 'reused stamp changed the live config'

# Probe yang gagal setelah service berhenti harus menghidupkan miner lama.
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"
printf 'active 1111\n' > "$MOCK_SVC_STATE"
set +e
out=$(MOCK_PS_FAIL_STOPPED=1 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-050505 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'post-stop ps failure was ignored'
assert_contains "$out" 'RECOVERY_GAGAL probe_ps'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'post-stop ps failure changed the config'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = inactive ] ||
    fail 'unknown post-stop state was started anyway'

# Proses miner kedua saat service sudah berhenti: batalkan tanpa start.
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"
printf 'active 1111\n' > "$MOCK_SVC_STATE"
: > "$MOCK_SVC_CALLS"
set +e
out=$(MOCK_EXTRA_PROC=1 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-060606 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'extra miner process was ignored'
assert_contains "$out" 'RECOVERY_GAGAL miner_masih_hidup'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'extra process case changed the config'
if grep -qx start "$MOCK_SVC_CALLS"; then
    fail 'orphan-miner case started another miner'
fi

# Lock yang sudah ada harus menolak switch dan rollback tanpa mengubah apa pun.
mkdir -p "$XCB_SWITCH_ROOT.lock"
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"
printf 'active 1111\n' > "$MOCK_SVC_STATE"
set +e
out=$(XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-111111 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'switch ignored an existing host lock'
assert_contains "$out" 'lock'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'locked switch changed the config'
set +e
out=$(XCB_SWITCH_REMOTE=1 sh "$script" rollback 20261201-010101 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'rollback ignored an existing host lock'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'locked rollback changed the config'
rmdir "$XCB_SWITCH_ROOT.lock"

# Start target gagal sekali: snapshot dipulihkan dan miner lama hidup lagi.
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"
printf 'active 1111\n' > "$MOCK_SVC_STATE"
rm -f "$MOCK_SVC_STATE.once"
set +e
out=$(MOCK_START_FAIL_ONCE=1 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-070707 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'failed start reported success'
assert_contains "$out" 'start target gagal; config awal dipulihkan'
assert_contains "$out" 'RECOVERY_OK'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'failed start did not restore the old config'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = active ] || fail 'failed start left the miner stopped'

# Start selalu gagal: pemulihan harus dilaporkan gagal, bukan diklaim sukses.
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"
printf 'active 1111\n' > "$MOCK_SVC_STATE"
set +e
out=$(MOCK_START_FAIL=1 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-080808 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'unrecoverable start failure returned success'
assert_contains "$out" 'RECOVERY_GAGAL start'
assert_contains "$out" 'PEMULIHAN GAGAL'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'unrecoverable start did not restore the old config'

# Journal hanya milik PID lama tidak boleh dianggap siap.
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"
printf 'active 1111\n' > "$MOCK_SVC_STATE"
set +e
out=$(MOCK_JOURNAL_PID=1111 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-090909 1 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'readiness accepted logs from the old PID'
assert_contains "$out" 'target belum siap; config awal dipulihkan'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.orig" || fail 'old-PID readiness case did not restore the config'

# BLOZ belum siap sebelum "miner jalan" muncul.
cp "$tmp/miner.env.orig" "$XCB_MINER_ENV"
printf 'active 1111\n' > "$MOCK_SVC_STATE"
set +e
out=$(MOCK_JOURNAL_BLOZ_READY=0 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress 20261201-101010 1 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'BLOZ readiness ignored the missing miner jalan marker'
assert_contains "$out" 'target belum siap'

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

# Rollback menolak config berupa symlink, seperti switch.
mv "$XCB_MINER_ENV" "$tmp/miner.env.real"
ln -s "$tmp/miner.env.real" "$XCB_MINER_ENV"
if XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLL1 >/dev/null 2>&1; then
    fail 'rollback accepted a symlinked config'
fi
rm -f "$XCB_MINER_ENV"
mv "$tmp/miner.env.real" "$XCB_MINER_ENV"

mkdir -p "$XCB_SWITCH_ROOT-ROLL2"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_SWITCH_ROOT-ROLL2/miner.env"
printf 'inactive\n' > "$XCB_SWITCH_ROOT-ROLL2/service.state"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLL2 >/dev/null 2>&1 || fail 'inactive rollback failed'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = inactive ] || fail 'rollback started a service that was inactive'

# Config historis gagal start: config pra-rollback dipasang dan dijalankan lagi.
mkdir -p "$XCB_SWITCH_ROOT-ROLL3"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_SWITCH_ROOT-ROLL3/miner.env"
printf 'active\n' > "$XCB_SWITCH_ROOT-ROLL3/service.state"
printf 'ALGO=bloz\nPOOL=live:9\nWALLET=livewallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/live-before-roll3"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
rm -f "$MOCK_SVC_STATE.once"
set +e
out=$(MOCK_START_FAIL_ONCE=1 XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLL3 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'rollback with a failed historical start returned success'
assert_contains "$out" 'config pra-rollback dipulihkan dan miner dijalankan'
cmp -s "$XCB_MINER_ENV" "$tmp/live-before-roll3" ||
    fail 'rollback recovery did not restore the live config'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = active ] ||
    fail 'rollback recovery did not restart the miner'

# Sinyal saat rollback menunggu kesiapan: miner harus berhenti dulu, config
# pra-rollback dipasang, lalu service dijalankan lagi.
mkdir -p "$XCB_SWITCH_ROOT-ROLLSIG"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_SWITCH_ROOT-ROLLSIG/miner.env"
printf 'active\n' > "$XCB_SWITCH_ROOT-ROLLSIG/service.state"
printf 'ALGO=bloz\nPOOL=live:9\nWALLET=livewallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/live-before-sig"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
MOCK_JOURNAL_READY=0 XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLLSIG \
    >"$tmp/sig.out" 2>&1 &
sig_pid=$!
sleep 2
kill -TERM "$sig_pid" 2>/dev/null
wait "$sig_pid"
status=$?
set -e
[ "$status" -ne 0 ] || fail 'interrupted rollback returned success'
cmp -s "$XCB_MINER_ENV" "$tmp/live-before-sig" ||
    fail 'interrupted rollback left the wrong config'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = active ] ||
    fail 'interrupted rollback did not restore the service'

# Sinyal saat systemctl stop sedang berjalan (switch): unit sudah berhenti,
# jadi trap harus memulihkan snapshot dan menyalakan miner lagi.
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/miner.env.before-stop-signal"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
out=$(MOCK_STOP_SIGNAL=1 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz eu.rplant.xyz:7170 \
    bzaddress SIGSTOPSW 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'interrupted switch during stop returned success'
assert_contains "$out" 'INTERRUPTED: memulihkan snapshot SIGSTOPSW'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.before-stop-signal" ||
    fail 'interrupted switch during stop left the wrong config'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = active ] ||
    fail 'interrupted switch during stop did not restart the miner'

# Sinyal saat stop pada rollback: config pra-rollback dipasang kembali dan
# service dinyalakan lagi, bukan ditinggal mati.
mkdir -p "$XCB_SWITCH_ROOT-ROLLSTOPSIG"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_SWITCH_ROOT-ROLLSTOPSIG/miner.env"
printf 'active\n' > "$XCB_SWITCH_ROOT-ROLLSTOPSIG/service.state"
printf 'ALGO=bloz\nPOOL=live:9\nWALLET=livewallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/live-before-rollstop"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
out=$(MOCK_STOP_SIGNAL=1 XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLLSTOPSIG 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'interrupted rollback during stop returned success'
assert_contains "$out" 'INTERRUPTED: memulihkan config pra-rollback'
cmp -s "$XCB_MINER_ENV" "$tmp/live-before-rollstop" ||
    fail 'interrupted rollback during stop left the wrong config'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = active ] ||
    fail 'interrupted rollback during stop did not restart the miner'

# Stop mengembalikan nonzero padahal unit sudah berhenti: pemulihan tidak
# boleh gagal hanya karena status exit systemctl.
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/miner.env.before-stop-nonzero"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
out=$(MOCK_STOP_NONZERO=1 MOCK_JOURNAL_READY=0 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz \
    eu.rplant.xyz:7170 bzaddress STOPNONZERO 1 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'stop-nonzero readiness failure returned success'
assert_contains "$out" 'RECOVERY_OK'
cmp -s "$XCB_MINER_ENV" "$tmp/miner.env.before-stop-nonzero" ||
    fail 'stop-nonzero recovery did not restore the config'
[ "$(cut -d' ' -f1 "$MOCK_SVC_STATE")" = active ] ||
    fail 'stop-nonzero recovery did not restart the miner'

# Stop "berhasil" tetapi masih ada proses miner: handler rollback tidak boleh
# memasang config atau menyalakan service kedua.
mkdir -p "$XCB_SWITCH_ROOT-ROLLORPHAN"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_SWITCH_ROOT-ROLLORPHAN/miner.env"
printf 'active\n' > "$XCB_SWITCH_ROOT-ROLLORPHAN/service.state"
printf 'ALGO=bloz\nPOOL=live:9\nWALLET=livewallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/live-before-rollorphan"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
: > "$MOCK_SVC_CALLS"
set +e
out=$(MOCK_STOP_SIGNAL=1 MOCK_EXTRA_PROC=1 XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLLORPHAN 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'orphan rollback returned success'
assert_contains "$out" 'miner masih hidup'
cmp -s "$XCB_MINER_ENV" "$tmp/live-before-rollorphan" ||
    fail 'orphan rollback changed the config'
if grep -qx start "$MOCK_SVC_CALLS"; then
    fail 'orphan rollback started a second miner'
fi

# Variabel lingkungan tmp/pre tidak boleh dipakai trap untuk menghapus file.
sentinel="$tmp/inherited-tmp"
: > "$sentinel"
printf 'ALGO=randomy\nPOOL=old:1\nWALLET=oldwallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
out=$(tmp="$sentinel" MOCK_BIN_SIGNAL=1 XCB_SWITCH_REMOTE=1 sh "$script" switch bloz \
    eu.rplant.xyz:7170 bzaddress INHERITED 2 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'inherited-tmp switch returned success'
[ -f "$sentinel" ] || fail 'signal trap deleted a file from the inherited tmp variable'

printf 'ALGO=bloz\nPOOL=live:9\nWALLET=livewallet\nWORKER=fl\nTHREADS=4\n' > "$XCB_MINER_ENV"
cp "$XCB_MINER_ENV" "$tmp/live-before-stopfail"
printf 'active 4242\n' > "$MOCK_SVC_STATE"
set +e
MOCK_STOP_FAIL=1 XCB_SWITCH_REMOTE=1 sh "$script" rollback ROLL1 >/dev/null 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail 'rollback ignored a failed stop'
cmp -s "$XCB_MINER_ENV" "$tmp/live-before-stopfail" ||
    fail 'failed stop changed the live config'

# --- controller rollback: missing snapshot is skipped, not fatal ----------

: > "$MOCK_SSH_LOG"
out=$(MOCK_NO_SNAPSHOT_DEST=ai-workers-2 sh "$script" rollback --hosts "$tmp/hosts" --stamp S1 2>&1) ||
    fail 'rollback aborted on a host without snapshot'
assert_contains "$out" 'rollback: 10 dipulihkan, 1 tanpa snapshot, 0 gagal'

# Kegagalan satu host tidak boleh menghentikan host berikutnya.
: > "$MOCK_SSH_LOG"
set +e
out=$(MOCK_ROLLBACK_FAIL_DEST=agents-2 sh "$script" rollback --hosts "$tmp/hosts" --stamp S1 2>&1)
status=$?
set -e
[ "$status" -ne 0 ] || fail 'rollback failure returned success'
assert_contains "$out" 'rollback: 10 dipulihkan, 0 tanpa snapshot, 1 gagal'
[ "$(grep -c ' rollback ' "$MOCK_SSH_LOG")" -eq 11 ] ||
    fail 'rollback did not continue after a failure'

: > "$MOCK_SSH_LOG"
sh "$script" rollback --hosts "$tmp/hosts" --stamp S1 --only micro >/dev/null 2>&1 ||
    fail '--only rollback failed'
[ "$(grep -c ' rollback ' "$MOCK_SSH_LOG")" -eq 1 ] || fail '--only did not limit the rollback'
grep -q '@micro .* rollback ' "$MOCK_SSH_LOG" || fail '--only contacted the wrong host'

if sh "$script" rollback --hosts "$tmp/hosts" --stamp S1 --only nothere >/dev/null 2>&1; then
    fail 'unknown --only worker returned success'
fi
if sh "$script" rollback --hosts "$tmp/hosts" --stamp S1 --only '' >/dev/null 2>&1; then
    fail 'empty --only was accepted'
fi
[ "$(grep -c ' rollback ' "$MOCK_SSH_LOG")" -eq 1 ] ||
    fail 'rejected --only values contacted ssh'

printf 'coin-switch tests: PASS\n'
