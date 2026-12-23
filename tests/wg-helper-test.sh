#!/bin/sh
# Tests for `wg-helper.sh up`, `down`, `list` and the restore after a signal.
# A fake nmcli goes first on PATH. It keeps the active connections in a state
# file (one per line: UUID when activated, UUID:STATE in any other state),
# logs every `connection up|down` argv (each argument in <>) and answers
# `connection show --active` and the discovery query. Like NetworkManager it
# lists a connection in --active in every state from activating to
# deactivating; it also answers the UUID,TYPE query of 1.3.3, so the test
# can run against that helper (WG_HELPER=path). The real nmcli is never called, so nothing touches this machine's
# network. XDG_RUNTIME_DIR points into the test's own directory, so the
# helper's lock is the test's and never the panel's. TMPDIR too, so no
# file of the helper can hide among others.
#
# Profiles are letters; profile X has the UUID xxxxxxxx-0000-4000-8000-00000000000x.
# Knobs, each a list like "|A|B|":
#   FAIL_UP        `up` exits 4, profile stays down
#   UP_ERROR_ACTIVE `up` exits 4, profile comes up anyway
#   UP_NOT_ACTIVE  `up` exits 0, profile stays down
#   SLOW_UP        `up` sleeps 30 s first
#   LAG_UP         `up` sleeps 4 s first, then succeeds
#   STUBBORN_UP    `up` ignores TERM, writes its PID to $NMCLI_STATE.pid,
#                  sleeps 2 s, then succeeds
#   UP_ACTIVATING  `up` exits 0, profile left "activating"
#   FAIL_DOWN      `down` exits 10, profile stays up
#   DOWN_GONE      `down` exits 10, profile goes down anyway
#   DOWN_NOOP      `down` exits 0, profile stays up
#   DOWN_STUCK     `down` exits 3 (nmcli's timeout), profile left "deactivating"
#   SLOW_DOWN      `down` leaves the profile "deactivating", sleeps 30 s, then
#                  takes it down; killed in between, it stays "deactivating"
# FAIL_QUERY=1 makes `connection show --active` fail, FAIL_QUERY_AFTER=N
# every such query after the Nth, FAIL_LIST=1 the discovery query.
# NON_WG_ACTIVE is added to the active query's answer as it is (another
# connection type). SPAWN_LINGER=group makes `down` leave `sleep 300`
# behind in its process group, SPAWN_LINGER=setsid in a session of its own;
# its PID goes to $NMCLI_STATE.linger. QUERY_PAD=N puts rows of another
# connection type before the tunnels in the active query's answer, so the
# first tunnel starts right after byte N; with PAD_AFTER=K only in the queries
# after the Kth. PAD_LEAD=A keeps profile A in front of those rows.
# UP_BRINGS=UUID makes every successful `up` activate UUID as well, as when
# NetworkManager brings a profile up by itself. DROP_SCRATCH=1 removes the
# helper's scratch file during the query, so it cannot be read. LIST_OUT is the discovery output, PEERS_OUT every
# profile's `wireguard.peers`.
#
#   sh tests/wg-helper-test.sh      exit 0 when every case passes, 1 otherwise

set -u

here=$(cd "$(dirname "$0")" && pwd)
helper=${WG_HELPER:-$here/../wg-helper.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir "$tmp/bin"
cat > "$tmp/bin/nmcli" <<'EOF'
#!/bin/sh
case "$*" in
  "-t -f UUID,TYPE,STATE connection show --active"|"-t -f UUID,TYPE connection show --active")
    [ -n "${FAIL_QUERY:-}" ] && exit 1
    n=$(($(cat "$NMCLI_STATE.queries" 2>/dev/null || echo 0) + 1))
    echo "$n" > "$NMCLI_STATE.queries"
    [ -n "${FAIL_QUERY_AFTER:-}" ] && [ "$n" -gt "$FAIL_QUERY_AFTER" ] && exit 1
    [ -z "${DROP_SCRATCH:-}" ] || rm -f "$XDG_RUNTIME_DIR/omarchy-wireguard.active"
    if [ "$3" = UUID,TYPE,STATE ]; then
      rows() { sed 's/^\([^:]*\)$/\1:activated/; s/^\([^:]*\):/\1:wireguard:/' "$NMCLI_STATE"; }
      if [ -n "${QUERY_PAD:-}" ] && [ "$n" -gt "${PAD_AFTER:-0}" ]; then
        lead=${PAD_LEAD:-none}
        rows | grep -i "^$lead"
        # Whole rows of 62 bytes, the last one longer to end at byte N.
        awk -v n="$((QUERY_PAD - $(rows | grep -i "^$lead" | wc -c)))" 'BEGIN {
          for (i = 0; n >= 124; i++) { printf "%08x-0000-4000-8000-000000000000:802-3-ethernet:activated\n", i; n -= 62 }
          for (n -= 62; n > 0; n--) x = x "x"
          printf "%08x-0000-4000-8000-000000000000:802-3-ethernet%s:activated\n", i, x
        }'
        rows | grep -vi "^$lead"
      else
        rows
      fi
      [ -z "${NON_WG_ACTIVE:-}" ] || printf '%s:activated\n' "$NON_WG_ACTIVE"
    else
      sed 's/:.*//; s/$/:wireguard/' "$NMCLI_STATE"
      [ -z "${NON_WG_ACTIVE:-}" ] || printf '%s\n' "$NON_WG_ACTIVE"
    fi
    exit 0 ;;
  "-t -f UUID,TYPE,ACTIVE,TIMESTAMP,DEVICE,NAME connection show")
    [ -n "${FAIL_LIST:-}" ] && exit 10
    printf '%s\n' "$LIST_OUT"; exit 0 ;;
  "-g wireguard.peers connection show uuid "*)
    printf '%s\n' "${PEERS_OUT:-}"; exit 0 ;;
esac
for a in "$@"; do printf '<%s>' "$a"; done >> "$NMCLI_LOG"
printf '\n' >> "$NMCLI_LOG"
eval "u=\${$#}"
l="|$(printf '%s' "$u" | cut -c1 | tr a-f A-F)|"
has() { case "$1" in *"$l"*) return 0 ;; esac; return 1; }
drop() { grep -vi "^$u" "$NMCLI_STATE" > "$NMCLI_STATE.new"; mv "$NMCLI_STATE.new" "$NMCLI_STATE"; }
mark() { drop; printf '%s%s\n' "$u" "$1" >> "$NMCLI_STATE"; }
case "$4" in
  up)
    has "${SLOW_UP:-}" && sleep 30
    has "${LAG_UP:-}" && sleep 4
    if has "${STUBBORN_UP:-}"; then trap '' TERM; echo $$ > "$NMCLI_STATE.pid"; sleep 2; fi
    has "${FAIL_UP:-}" && exit 4
    has "${UP_NOT_ACTIVE:-}" && exit 0
    has "${UP_ACTIVATING:-}" && { mark :activating; exit 0; }
    mark ''
    [ -z "${UP_BRINGS:-}" ] || printf '%s\n' "$UP_BRINGS" >> "$NMCLI_STATE"
    has "${UP_ERROR_ACTIVE:-}" && exit 4
    exit 0 ;;
  down)
    case "${SPAWN_LINGER:-}" in
      group) sleep 300 </dev/null >/dev/null 2>&1 & echo $! > "$NMCLI_STATE.linger" ;;
      setsid) setsid sleep 300 </dev/null >/dev/null 2>&1 & echo $! > "$NMCLI_STATE.linger" ;;
    esac
    has "${FAIL_DOWN:-}" && exit 10
    has "${DOWN_NOOP:-}" && exit 0
    has "${DOWN_STUCK:-}" && { mark :deactivating; exit 3; }
    if has "${SLOW_DOWN:-}"; then mark :deactivating; sleep 30; fi
    drop
    has "${DOWN_GONE:-}" && exit 10
    exit 0 ;;
esac
exit 0
EOF
chmod +x "$tmp/bin/nmcli"
PATH="$tmp/bin:$PATH"
export PATH
mkdir -m 700 "$tmp/run"
XDG_RUNTIME_DIR="$tmp/run"
mkdir "$tmp/t"
TMPDIR="$tmp/t"
export XDG_RUNTIME_DIR TMPDIR
lockf="$XDG_RUNTIME_DIR/omarchy-wireguard.lock"
NMCLI_LOG="$tmp/log"
NMCLI_STATE="$tmp/state"
LIST_OUT=''
export NMCLI_LOG NMCLI_STATE LIST_OUT

if [ "$(command -v nmcli)" != "$tmp/bin/nmcli" ]; then
  echo "FAIL - fake nmcli is not first on PATH"
  exit 1
fi

id() { printf '%s-0000-4000-8000-00000000000%s' "$(printf '%s' "$1" | tr A-F a-f | sed 's/./&&&&&&&&/')" "$(printf '%s' "$1" | tr A-F a-f)"; }
A=$(id A) B=$(id B) C=$(id C)
up() { printf '<-w><20><connection><up><uuid><%s>\n' "$(id "$1")"; }
dn() { printf '<-w><10><connection><down><uuid><%s>\n' "$(id "$1")"; }
# The state file as a sorted line of letters, a "~" after one that is listed
# but not activated.
state() { sed -e 's/^\(.\)[^:]*:.*/\1~/' -e 's/^\(.\)[^~]*$/\1/' "$NMCLI_STATE" | tr a-f A-F | sort | tr -d '\n'; }

failed=0
pass=0

knobs() {
  FAIL_UP=${FAIL_UP:-} UP_NOT_ACTIVE=${UP_NOT_ACTIVE:-} SLOW_UP=${SLOW_UP:-} LAG_UP=${LAG_UP:-}
  FAIL_DOWN=${FAIL_DOWN:-} DOWN_GONE=${DOWN_GONE:-} FAIL_QUERY=${FAIL_QUERY:-}
  UP_ERROR_ACTIVE=${UP_ERROR_ACTIVE:-} STUBBORN_UP=${STUBBORN_UP:-}
  FAIL_QUERY_AFTER=${FAIL_QUERY_AFTER:-} NON_WG_ACTIVE=${NON_WG_ACTIVE:-} SPAWN_LINGER=${SPAWN_LINGER:-}
  UP_ACTIVATING=${UP_ACTIVATING:-} DOWN_NOOP=${DOWN_NOOP:-} DOWN_STUCK=${DOWN_STUCK:-} SLOW_DOWN=${SLOW_DOWN:-}
  QUERY_PAD=${QUERY_PAD:-} PAD_AFTER=${PAD_AFTER:-} PAD_LEAD=${PAD_LEAD:-}
  UP_BRINGS=${UP_BRINGS:-} DROP_SCRATCH=${DROP_SCRATCH:-}
  export QUERY_PAD PAD_AFTER PAD_LEAD UP_BRINGS DROP_SCRATCH
  export FAIL_UP UP_NOT_ACTIVE SLOW_UP LAG_UP FAIL_DOWN DOWN_GONE FAIL_QUERY UP_ERROR_ACTIVE STUBBORN_UP
  export FAIL_QUERY_AFTER NON_WG_ACTIVE SPAWN_LINGER UP_ACTIVATING DOWN_NOOP DOWN_STUCK SLOW_DOWN
  rm -f "$NMCLI_STATE.queries"
}
reset_knobs() {
  FAIL_UP='' UP_NOT_ACTIVE='' SLOW_UP='' LAG_UP='' FAIL_DOWN='' DOWN_GONE='' FAIL_QUERY=''
  UP_ERROR_ACTIVE='' STUBBORN_UP='' FAIL_QUERY_AFTER='' NON_WG_ACTIVE='' SPAWN_LINGER=''
  UP_ACTIVATING='' DOWN_NOOP='' DOWN_STUCK='' SLOW_DOWN=''
  QUERY_PAD='' PAD_AFTER='' PAD_LEAD='' UP_BRINGS='' DROP_SCRATCH=''
}

# Sets the active profiles, e.g. `active B C`; `C~` lists C as deactivating.
active() {
  : > "$NMCLI_STATE"
  for x in "$@"; do
    id "${x%\~}" >> "$NMCLI_STATE"
    [ "$x" = "${x%\~}" ] || printf ':deactivating' >> "$NMCLI_STATE"
    printf '\n' >> "$NMCLI_STATE"
  done
}

verdict() {
  name=$1 want=$2 got=$3 expected=$4 want_state=$5
  log=$(cat "$NMCLI_LOG")
  got_state=$(state)
  if [ "$got" -eq "$want" ] && [ "$log" = "$expected" ] && [ "$got_state" = "$want_state" ]; then
    echo "ok   - $name"
    pass=$((pass + 1))
  else
    echo "FAIL - $name: exit $got (want $want), active \"$got_state\" (want \"$want_state\")"
    echo "       nmcli calls:"
    printf '%s\n' "$log" | sed 's/^/         /'
    echo "       wanted:"
    printf '%s\n' "$expected" | sed 's/^/         /'
    failed=$((failed + 1))
  fi
  reset_knobs
}

# check NAME WANT_EXIT EXPECTED_LOG WANT_STATE -- HELPER_ARGS...
# Knobs and the starting state are set before the call. When want_out is
# set, stdout must be exactly that line (the result line of `up`).
check() {
  name=$1 want=$2 expected=$3 want_state=$4
  shift 5
  knobs
  : > "$NMCLI_LOG"
  sh "$helper" "$@" >"$tmp/out" 2>/dev/null; rc=$?
  if [ -n "${want_out+set}" ] && [ "$(cat "$tmp/out")" != "$want_out" ]; then
    echo "       stdout: \"$(cat "$tmp/out")\" (want \"$want_out\")"
    rc=$((rc + 1000))
  fi
  unset want_out
  verdict "$name" "$want" "$rc" "$expected" "$want_state"
}

reset_knobs

active
check "plain connect ok" 0 "$(up A)" "A" -- up "$A"

active; FAIL_UP="|A|"; want_out=""
check "plain connect fails, target taken down" 1 "$(up A; dn A)" "" -- up "$A"

active B C; want_out="-$B -$C"
check "switch ok" 0 "$(dn B; dn C; up A)" "A" -- up --exclusive --max-others 2 "$A"

active B; FAIL_UP="|A|"; want_out="+$B"
check "switch fails, restore works" 3 "$(dn B; up A; dn A; up B)" "B" -- up --exclusive --max-others 1 "$A"

active B C; FAIL_UP="|A|"; want_out="+$B +$C"
check "switch fails, two others restored in order" 3 \
  "$(dn B; dn C; up A; dn A; up B; up C)" "BC" -- up --exclusive --max-others 2 "$A"

active B; FAIL_UP="|A|B|"; want_out="-$B"
check "switch fails, restore fails" 4 "$(dn B; up A; dn A; up B)" "" -- up --exclusive --max-others 1 "$A"

active B C; FAIL_UP="|A|C|"; want_out="+$B -$C"
check "switch fails, one of two restores fails, both tried" 4 \
  "$(dn B; dn C; up A; dn A; up B; up C)" "B" -- up --exclusive --max-others 2 "$A"

# Exclusive switching: a previous tunnel that is still up after its down
# stops the switch before the target is touched, and the others come back.
active B; FAIL_DOWN="|B|"
check "previous tunnel stays up: target not activated, 3" 3 "$(dn B)" "B" -- up --exclusive --max-others 1 "$A"

active B C; FAIL_DOWN="|B|"
check "one of two previous stays up: the other comes back, 3" 3 \
  "$(dn B; dn C; up C)" "BC" -- up --exclusive --max-others 2 "$A"

active B C; FAIL_DOWN="|B|"; UP_NOT_ACTIVE="|C|"
check "one previous stays up, the other does not come back: 4" 4 \
  "$(dn B; dn C; up C)" "B" -- up --exclusive --max-others 2 "$A"

active B; FAIL_QUERY_AFTER=1; FAIL_DOWN="|B|"; want_out="-$B"
check "later query fails and a down fails: target not activated, 8" 8 "$(dn B; up B)" "B" -- up --exclusive --max-others 1 "$A"

active B; FAIL_UP="|A|"; DOWN_GONE="|B|"
check "other whose down errored but went down is restored" 3 \
  "$(dn B; up A; dn A; up B)" "B" -- up --exclusive --max-others 1 "$A"

# A failed target that stays active is reported as such (5) and the
# previous tunnels stay down, so two gateways are never up together.
active B; UP_ERROR_ACTIVE="|A|"; FAIL_DOWN="|A|"; want_out="-$B"
check "failed target cannot be taken down: previous left down, 5" 5 \
  "$(dn B; up A; dn A)" "A" -- up --exclusive --max-others 1 "$A"

active; UP_ERROR_ACTIVE="|A|"; FAIL_DOWN="|A|"
check "failed target cannot be taken down, nothing before: 5" 5 "$(up A; dn A)" "A" -- up "$A"

active; FAIL_QUERY=1; UP_ERROR_ACTIVE="|A|"; FAIL_DOWN="|A|"
check "query fails and the failed target's down fails: 8" 8 "$(up A; dn A)" "A" -- up "$A"

active B; UP_ERROR_ACTIVE="|A|"
check "failed target that came up is taken down: 3" 3 "$(dn B; up A; dn A; up B)" "B" -- up --exclusive --max-others 1 "$A"

active B; UP_NOT_ACTIVE="|A|"
check "up returns 0 but target not active: restore" 3 \
  "$(dn B; up A; dn A; up B)" "B" -- up --exclusive --max-others 1 "$A"

active B; FAIL_UP="|A|"; UP_NOT_ACTIVE="|B|"
check "restore up returns 0 but other not active: 4" 4 \
  "$(dn B; up A; dn A; up B)" "" -- up --exclusive --max-others 1 "$A"

active; FAIL_UP="|A|"
check "other not active before is left alone" 1 "$(up A; dn A)" "" -- up --exclusive --max-others 1 "$A"

# A query that fails is never read as success (reviewer round on 1.3.3,
# finding 1 and the same pattern elsewhere): exit 8, nothing claimed.
active B; FAIL_QUERY_AFTER=1; want_out="-$B"
check "check after the downs fails: target not touched, B back, 8" 8 "$(dn B; up B)" "B" \
  -- up --exclusive --max-others 1 "$A"

active B; FAIL_QUERY_AFTER=1; DOWN_NOOP="|B|"; want_out="-$B"
check "B's down says 0 but B stays up, check fails: A never up, 8" 8 "$(dn B; up B)" "B" \
  -- up --exclusive --max-others 1 "$A"

active B; FAIL_QUERY_AFTER=2; want_out="-$B"
check "switch: A up, the final query fails: 8, not 0" 8 "$(dn B; up A)" "A" \
  -- up --exclusive --max-others 1 "$A"

active; FAIL_QUERY=1; want_out=""
check "plain up: A up, the final query fails: 8, not 0" 8 "$(up A)" "A" -- up "$A"

active B; FAIL_QUERY_AFTER=2; FAIL_UP="|A|"; want_out="-$B"
check "A fails, query after its down fails: B left down, 8" 8 \
  "$(dn B; up A; dn A)" "" -- up --exclusive --max-others 1 "$A"

active; FAIL_QUERY=1; UP_ERROR_ACTIVE="|A|"; DOWN_NOOP="|A|"; want_out=""
check "A fails, its down says 0 but A stays up, query fails: 8, not 1" 8 \
  "$(up A; dn A)" "A" -- up "$A"

# The panel no longer passes the previous tunnels: in exclusive mode the
# helper reads them itself under the lock (finding 1 of the second Codex
# review). The panel's list said nothing was active, B was.
active B
check "stale empty list, B active: B taken down first, then A" 0 "$(dn B; up A)" "A" \
  -- up --exclusive --max-others 1 "$A"

active B; FAIL_UP="|A|"
check "stale empty list, A fails: B restored, 3" 3 "$(dn B; up A; dn A; up B)" "B" \
  -- up --exclusive --max-others 1 "$A"

active B; FAIL_QUERY=1; want_out=""
check "active query fails: nothing changed, 6" 6 "" "B" -- up --exclusive --max-others 1 "$A"

active B C; want_out=""
check "more previous tunnels than --max-others: nothing changed, 7" 7 "" "BC" \
  -- up --exclusive --max-others 1 "$A"

active B; NON_WG_ACTIVE="eeeeeeee-0000-4000-8000-00000000000e:802-3-ethernet"
check "another connection type is not a previous tunnel" 0 "$(dn B; up A)" "A" \
  -- up --exclusive --max-others 1 "$A"

active B; want_out=""
check "plain up leaves the other tunnels alone" 0 "$(up A)" "AB" -- up "$A"

# The result line names what was verified, not what the panel last saw
# (finding 3 of the second Codex review): the panel's list said B and C
# were active, only B was.
active B; FAIL_UP="|A|"; want_out="+$B"
check "stale list with B and C active, only B was: result names B only" 3 \
  "$(dn B; up A; dn A; up B)" "B" -- up --exclusive --max-others 2 "$A"

active
check "--max-others 0 is refused" 65 "" "" -- up --exclusive --max-others 0 "$A"
check "--max-others 32 is refused" 65 "" "" -- up --exclusive --max-others 32 "$A"
check "--max-others with a leading zero is refused" 65 "" "" -- up --exclusive --max-others 01 "$A"
check "up with two UUIDs is refused" 64 "" "" -- up "$A" "$B"
check "--exclusive without --max-others is refused" 64 "" "" -- up --exclusive "$A"

active
check "a name instead of a UUID is refused" 65 "" "" -- up "wg one"

active A
check "uppercase UUID accepted" 0 "<-w><10><connection><down><uuid><$(printf '%s' "$A" | tr a-f A-F)>" "" \
  -- down "$(printf '%s' "$A" | tr a-f A-F)"

active B; DOWN_GONE="|B|"
check "down errors but tunnel went down: ok" 0 "$(dn B)" "" -- down "$B"

active B; FAIL_DOWN="|B|"
check "down fails and tunnel stays up: 1" 1 "$(dn B)" "B" -- down "$B"

active B; FAIL_QUERY=1; DOWN_NOOP="|B|"
check "down says 0, B stays up, the query fails: 8, not 0" 8 "$(dn B)" "B" -- down "$B"

active B; DOWN_STUCK="|B|"
check "down leaves B deactivating: 1, not 0" 1 "$(dn B)" "B~" -- down "$B"

# Listed is not up (reviewer round on 1.3.3, finding 2): NetworkManager
# lists a connection in --active while it activates and deactivates.
active B; DOWN_STUCK="|B|"; want_out="+$B"
check "B left deactivating: switch stopped, B brought back up, 3" 3 "$(dn B; up B)" "B" \
  -- up --exclusive --max-others 1 "$A"

active B; UP_ACTIVATING="|A|"; want_out="+$B"
check "A only activating after its up: not a success, restored, 3" 3 \
  "$(dn B; up A; dn A; up B)" "B" -- up --exclusive --max-others 1 "$A"

active B C~; FAIL_UP="|A|"; want_out="+$B"
check "deactivating C is taken down but not restored" 3 \
  "$(dn B; dn C; up A; dn A; up B)" "B" -- up --exclusive --max-others 2 "$A"

# An answer longer than the helper reads is a failed query, never a shorter
# list (Codex review of 1.3.4): a tunnel past the limit would read as gone.
# The limit comes from the helper under test (MAX_LIST_BYTES before
# MAX_QUERY_BYTES existed), so every cut lands on the same byte of the row.
# B's row is 57 bytes: 36 of UUID, ":wireguard:activated" and the newline.
cap=$(sed -n 's/^MAX_QUERY_BYTES=\([0-9]*\).*/\1/p' "$helper")
[ -n "$cap" ] || cap=$(sed -n 's/^MAX_LIST_BYTES=\([0-9]*\).*/\1/p' "$helper")

active B; QUERY_PAD=$cap; PAD_LEAD=$A; want_out=""
check "first query too long, B past the limit: nothing changed, 6" 6 "" "B" \
  -- up --exclusive --max-others 1 "$A"

active B; QUERY_PAD=$((cap - 50)); PAD_LEAD=$A; want_out=""
check "first query cut inside B's state: nothing changed, 6" 6 "" "B" \
  -- up --exclusive --max-others 1 "$A"

# The first byte past the limit is the newline of C's row, which a command
# substitution drops: what is left is exactly the limit, with B still behind.
active C B; QUERY_PAD=$((cap - 56)); want_out=""
check "first query one newline too long at the limit: nothing changed, 6" 6 "" "BC" \
  -- up --exclusive --max-others 2 "$A"

active B; QUERY_PAD=$cap; PAD_AFTER=1; DOWN_NOOP="|B|"; want_out="-$B"
check "check after the downs too long, B still up: A never up, 8" 8 "$(dn B; up B)" "B" \
  -- up --exclusive --max-others 1 "$A"

active B; QUERY_PAD=$((cap - 20)); PAD_AFTER=2; PAD_LEAD=$A; UP_BRINGS=$B; want_out="-$B"
check "final query cut inside B's UUID, B back up: 8, not 0" 8 "$(dn B; up A)" "AB" \
  -- up --exclusive --max-others 1 "$A"

active B; QUERY_PAD=$((cap - 20)); PAD_AFTER=2; UP_ERROR_ACTIVE="|A|"; DOWN_NOOP="|A|"; want_out="-$B"
check "restore: query cut inside A's UUID, A still up: B left down, 8" 8 "$(dn B; up A; dn A)" "A" \
  -- up --exclusive --max-others 1 "$A"

active B; QUERY_PAD=$((cap - 20)); PAD_AFTER=3; PAD_LEAD=$B; FAIL_UP="|A|"; UP_BRINGS=$A; want_out="-$B"
check "restore: final query cut inside A's UUID, A back up: 8, not 3" 8 "$(dn B; up A; dn A; up B)" "AB" \
  -- up --exclusive --max-others 1 "$A"

active B; QUERY_PAD=$cap; DOWN_NOOP="|B|"
check "down: query too long, B still up past the limit: 8, not 0" 8 "$(dn B)" "B" -- down "$B"

active B; QUERY_PAD=$((cap - 20)); DOWN_NOOP="|B|"
check "down: query cut inside B's UUID, B still up: 8, not 0" 8 "$(dn B)" "B" -- down "$B"

active B; DROP_SCRATCH=1; DOWN_NOOP="|B|"
check "down: the query's answer cannot be read, B still up: 8, not 0" 8 "$(dn B)" "B" -- down "$B"

active B; QUERY_PAD=$((cap - 57)); want_out="-$B"
check "queries exactly as long as the limit are complete: switch ok" 0 "$(dn B; up A)" "A" \
  -- up --exclusive --max-others 1 "$A"

# list_check NAME WANT_EXIT WANT_OUTPUT: `wg-helper.sh list` against LIST_OUT.
list_check() {
  out=$(sh "$helper" list 2>/dev/null); rc=$?
  if [ "$rc" -eq "$2" ] && [ "$out" = "$3" ]; then echo "ok   - $1"; pass=$((pass + 1))
  else echo "FAIL - $1: exit $rc (want $2)"; echo "       got:  $out"; echo "       want: $3"; failed=$((failed + 1)); fi
}

# A failed discovery is not an empty one: exit 1 and nothing on stdout, so
# the panel keeps its last snapshot.
active B; LIST_OUT="$B:wireguard:yes:1700000000:wg0:work"; FAIL_LIST=1; export FAIL_LIST
list_check "discovery query fails: exit 1, no JSON" 1 ""
FAIL_LIST=''
LIST_OUT="$C:vpn:no:0::other"
list_check "no WireGuard profiles: [] and exit 0" 0 "[]"
LIST_OUT=''
list_check "no profiles at all: [] and exit 0" 0 "[]"

# Quotes, backslashes and control characters in every string field. nmcli
# escapes ":" and "\" in terse mode. A name and an interface name may hold
# a quote or a backslash and are JSON-escaped; a UUID or a host cannot, so
# the profile is skipped or the host left empty; an interface name with a
# control character is left empty.
soh=$(printf '\001')
LIST_OUT="$A:wireguard:yes:1700000000:wg\"0:wo\\:rk\"q\\\\b
$B:wireguard:no:0:wg\\\\1:b
$C:wireguard:no:0:wg${soh}2:c
bbbbbbbb-0000-4000-8000-00000000000\":wireguard:no:0::quoted-uuid"
PEERS_OUT='public-key=k, endpoint=ho"st\:51820'; export PEERS_OUT
list_check "quotes and backslashes in every string field" 0 \
  "[{\"uuid\":\"$A\",\"name\":\"wo:rk\\\"q\\\\b\",\"active\":true,\"iface\":\"wg\\\"0\",\"host\":\"\",\"since\":1700000000},{\"uuid\":\"$B\",\"name\":\"b\",\"active\":false,\"iface\":\"wg\\\\1\",\"host\":\"\",\"since\":0},{\"uuid\":\"$C\",\"name\":\"c\",\"active\":false,\"iface\":\"\",\"host\":\"\",\"since\":0}]"
LIST_OUT="$A:wireguard:yes:1700000000:wg0:a"
PEERS_OUT='public-key=k, endpoint=203.0.113.5\:51820'
list_check "peer endpoint host" 0 \
  "[{\"uuid\":\"$A\",\"name\":\"a\",\"active\":true,\"iface\":\"wg0\",\"host\":\"203.0.113.5\",\"since\":1700000000}]"
PEERS_OUT=''

# Two profiles with one name: discovery keeps both, each with its UUID.
LIST_OUT="$A:wireguard:yes:1700000000:wg0:work
$B:wireguard:no:0::work
$C:vpn:no:0::other"
got=$(sh "$helper" list)
want="[{\"uuid\":\"$A\",\"name\":\"work\",\"active\":true,\"iface\":\"wg0\",\"host\":\"\",\"since\":1700000000},{\"uuid\":\"$B\",\"name\":\"work\",\"active\":false,\"iface\":\"\",\"host\":\"\",\"since\":0}]"
if [ "$got" = "$want" ]; then echo "ok   - list keeps two profiles with one name, by UUID"; pass=$((pass + 1))
else echo "FAIL - list keeps two profiles with one name, by UUID"; echo "       got:  $got"; echo "       want: $want"; failed=$((failed + 1)); fi
LIST_OUT=''

active A
check "second of two same-name profiles is addressed by its UUID" 0 "$(dn A; up B)" "B" -- up --exclusive --max-others 1 "$B"

# The supervising timeout fires while the target's up hangs. The trap kills
# the step and restores in its own process group; the outer exit is 124.
# wait_state STATE: up to 12 s for the restore to settle.
wait_state() {
  i=0
  while [ "$(state)" != "$1" ] && [ "$i" -lt 60 ]; do sleep 0.2; i=$((i + 1)); done
  sleep 0.5
}

active B; SLOW_UP="|A|"; knobs; : > "$NMCLI_LOG"
timeout -k 3 1 sh "$helper" up --exclusive --max-others 1 "$A" >/dev/null 2>&1; rc=$?
wait_state B
verdict "deadline mid-switch: previous tunnel restored" 124 "$rc" "$(dn B; up A; dn A; up B)" "B"

# The restore itself is slow, so the outer KILL (3 s after the TERM) lands
# while it runs. The restore is in its own process group and finishes. It
# holds the lock it inherited, so a new `up A` sent right after the KILL
# (what the panel does once its process is gone) exits 75 and touches
# nothing; without the lock it brought A up and the restore then B: AB.
active B; SLOW_UP="|A|"; LAG_UP="|B|"; knobs; : > "$NMCLI_LOG"
timeout -k 3 1 sh "$helper" up --exclusive --max-others 1 "$A" >/dev/null 2>&1; rc=$?
reset_knobs; knobs
sh "$helper" up "$A" >/dev/null 2>&1; rc2=$?
[ "$rc" -eq 137 ] || rc2=$((rc + 1000))
wait_state B
verdict "outer KILL during the restore: restore finishes, new up refused with 75" 75 "$rc2" "$(dn B; up A; dn A; up B)" "B"

# The helper killed by the outer KILL never ran its EXIT trap. Its scratch
# file is the restore's too, and the restore removed it.
left=$(ls -A "$TMPDIR" "$XDG_RUNTIME_DIR" | grep -v -e '^omarchy-wireguard\.lock$' -e ':$' -e '^$')
if [ -z "$left" ]; then echo "ok   - outer KILL during the restore: no scratch file left"; pass=$((pass + 1))
else echo "FAIL - outer KILL during the restore: left behind: $left"; failed=$((failed + 1)); fi

# Another process holds the lock: `up` and `down` exit 75 at once and touch
# nothing; `list` does not take the lock.
flock "$lockf" sleep 2 &
holder=$!
i=0; while flock -n "$lockf" true && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
active B
check "lock held elsewhere: up exits 75, nothing touched" 75 "" "B" -- up --exclusive --max-others 1 "$A"
active B
check "lock held elsewhere: down exits 75, nothing touched" 75 "" "B" -- down "$B"
LIST_OUT="$B:wireguard:yes:1700000000:wg0:b"
list_check "lock held elsewhere: list still answers" 0 \
  "[{\"uuid\":\"$B\",\"name\":\"b\",\"active\":true,\"iface\":\"wg0\",\"host\":\"\",\"since\":1700000000}]"
LIST_OUT=''
wait "$holder"

# No usable XDG_RUNTIME_DIR: the lock goes to a private directory in the
# cache directory.
mkdir "$tmp/home"
active B; knobs; : > "$NMCLI_LOG"
env -u XDG_RUNTIME_DIR -u XDG_CACHE_HOME HOME="$tmp/home" sh "$helper" down "$B" >/dev/null 2>&1; rc=$?
[ -f "$tmp/home/.cache/omarchy-wireguard/omarchy-wireguard.lock" ] || rc=$((rc + 1000))
verdict "no XDG_RUNTIME_DIR: lock under ~/.cache, down works" 0 "$rc" "$(dn B)" ""

# TERM straight to the helper: it survives, waits for the restore and exits
# with the verified code.
active B; SLOW_UP="|A|"; knobs; : > "$NMCLI_LOG"
sh "$helper" up --exclusive --max-others 1 "$A" >/dev/null 2>&1 &
pid=$!
sleep 1
kill -TERM "$pid"
wait "$pid"; rc=$?
verdict "TERM to the helper mid-switch: restored, exit 3" 3 "$rc" "$(dn B; up A; dn A; up B)" "B"

# TERM while B deactivates (a cancelled switch): the restore finds B
# deactivating, which is not restored, and brings it back up.
active B; SLOW_DOWN="|B|"; knobs; : > "$NMCLI_LOG"
sh "$helper" up --exclusive --max-others 1 "$A" >/dev/null 2>&1 &
pid=$!
i=0; while [ "$(state)" != "B~" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
kill -TERM "$pid"
wait "$pid"; rc=$?
verdict "TERM while B deactivates: B brought back up, 3" 3 "$rc" "$(dn B; dn A; up B)" "B"

# The activation ignores TERM. The trap kills the step's whole process
# group, not only its `timeout`, so the activation never lands after the
# restore: the fake nmcli is dead when the helper exits and B stays the only
# active profile once the 2 s it would have slept are over. Under dash,
# `kill -KILL -- -PGID` fails and only the `timeout` died.
active B; STUBBORN_UP="|A|"; knobs; : > "$NMCLI_LOG"; rm -f "$NMCLI_STATE.pid"
sh "$helper" up --exclusive --max-others 1 "$A" >/dev/null 2>&1 &
pid=$!
i=0; while [ ! -s "$NMCLI_STATE.pid" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
kill -TERM "$pid"
wait "$pid"; rc=$?
if kill -0 "$(cat "$NMCLI_STATE.pid")" 2>/dev/null; then rc=99; fi
sleep 2.5
verdict "activation that ignores TERM is killed with its group: exit 3" 3 "$rc" "$(dn B; up A; dn A; up B)" "B"

# A step that leaves a child behind (finding 2 of the second Codex review).
# The child runs without fd 9, so it cannot keep the lock, and the step's
# group is killed when the step ends, so it cannot change anything later.
# gone_pid PID: up to 2 s for PID to be gone (a killed child is reaped by
# init, which takes a moment).
gone_pid() {
  i=0
  while kill -0 "$1" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
  ! kill -0 "$1" 2>/dev/null
}
active B; SPAWN_LINGER=group; rm -f "$NMCLI_STATE.linger"
check "down whose nmcli leaves a child in its group: ok" 0 "$(dn B)" "" -- down "$B"
linger=$(cat "$NMCLI_STATE.linger" 2>/dev/null)
active
check "the next up is not locked out by that child" 0 "$(up A)" "A" -- up "$A"
if [ -n "$linger" ] && gone_pid "$linger"; then echo "ok   - the child left in the step's group is killed"; pass=$((pass + 1))
else echo "FAIL - the child left in the step's group is still running: ${linger:-no pid}"; failed=$((failed + 1)); kill "$linger" 2>/dev/null; fi

active B; SPAWN_LINGER=setsid; rm -f "$NMCLI_STATE.linger"
check "down whose nmcli leaves a child in its own session: ok" 0 "$(dn B)" "" -- down "$B"
linger=$(cat "$NMCLI_STATE.linger" 2>/dev/null)
active
check "a child outside the step's group does not hold the lock" 0 "$(up A)" "A" -- up "$A"
[ -z "$linger" ] || kill "$linger" 2>/dev/null

# BusyBox ash is refused: its `timeout` applet has other exit codes.
active B; knobs; : > "$NMCLI_LOG"
BB_ASH_VERSION=1.36.1 sh "$helper" up --exclusive --max-others 1 "$A" >/dev/null 2>&1; rc=$?
verdict "BusyBox ash is refused: 70, nothing touched" 70 "$rc" "" "B"

echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
