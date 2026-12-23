#!/bin/sh
# Helper for the WireGuard bar widget (Panel.qml). Every external command the
# widget runs goes through here, always as
#
#   timeout -k 3 <deadline> sh wg-helper.sh <command> [args...]
#
# so each operation has a wall-clock deadline that covers its whole process
# group, fixed argv (nothing is ever re-tokenised by a shell), and bounded
# output: every value is validated and clipped on the producer side before the
# widget sees it. Exit 65 means an argument was rejected, 70 that the helper
# cannot run here (BusyBox ash, no lock file or no flock), 75 that another
# command that changes connections still holds the lock.
#
# `up`, `down` and `restore` change connections and hold one lock (flock on
# omarchy-wireguard.lock in $XDG_RUNTIME_DIR, or in
# ${XDG_CACHE_HOME:-~/.cache}/omarchy-wireguard when that is unset) for
# their whole run. A command that finds it taken exits 75 at once without
# touching anything: its arguments come from a snapshot taken before the
# holder changed things, so waiting and then running would act on stale
# state. The restore an interrupted `up` starts inherits the lock and holds
# it until it ends, and so does every step still dying, so no new `up` or
# `down` runs while the old one can still change a profile. `list`,
# `stats`, `ip` and the toasts never take it.
#
# Commands
#   list                      JSON array of WireGuard profiles known to
#                             NetworkManager: [{uuid, name, active, iface, host, since}].
#                             Exit 1 and no output when nmcli fails
#   stats IFACE               rx and tx byte counters of a kernel interface
#   ip                        the exit IPv4 address, or nothing
#   up UUID                   bring UUID up (the non-exclusive setting); exit 0
#                             UUID activated, 1 failed and UUID gone, 5 failed
#                             and UUID still listed, 8 state not read
#   up --exclusive --max-others N UUID
#                             under the lock, read every active WireGuard
#                             connection in any state; all of them but UUID
#                             are the others, and those in state "activated"
#                             the previous tunnels. Exit 6 when that query
#                             fails and 7 when there are more than N others,
#                             both with nothing changed. Otherwise bring the
#                             others down, then UUID up. If one is still
#                             listed after its down, or that cannot be read,
#                             UUID is not touched; if UUID fails it is taken
#                             down. Either way the previous tunnels are brought
#                             up again. Exit 0 UUID activated and every other
#                             gone, 1 failed with none before, 3 failed and
#                             every previous one activated again, 4 failed and
#                             some not, 5 failed and UUID still listed (the
#                             previous ones then stay down). In 1, 3 and 4
#                             UUID is gone. Exits 0 to 5 come only from a
#                             query of the active connections that succeeded.
#                             A query whose answer is too long to be read
#                             whole counts as failed.
#                             Exit 8: the query that decides failed, so
#                             nothing is claimed; a previous tunnel is then
#                             brought back only when UUID was never brought
#                             up. TERM, INT or HUP in the middle start the
#                             same restore in its own process group, so it
#                             outlives the KILL that follows its supervisor's
#                             TERM, and it holds the lock until it ends.
#                             Exits 0 to 5 and 8 print one result line: every
#                             previous tunnel, space separated, as +UUID when
#                             the last query showed it activated and -UUID
#                             otherwise (empty when there was none). The
#                             restore after a signal prints nothing
#   down UUID...              bring every UUID down; exit 0 when the query
#                             after shows none of them in any state, 1 when
#                             one is still listed, 8 when that query fails
#   restore UUID [PREV...]    internal: the restore of a failed or interrupted up
#   notify URGENCY BODY       desktop toast
#   notify-connect LEAD [IP]  connect toast that reports the exit IP and flags
#                             a mismatch with the expected gateway IP
#
# Every profile is addressed by UUID: NetworkManager allows two profiles with
# the same name, and `nmcli connection up NAME` then picks one of them.

set -u

# bash or dash with GNU coreutils `timeout`. BusyBox ash runs its own
# `timeout` applet first, whose exit codes and kill-after differ, so it is
# refused rather than half supported.
if [ -n "${BB_ASH_VERSION:-}" ]; then
  echo "wg-helper.sh: needs bash or dash and coreutils timeout, not BusyBox ash" >&2
  exit 70
fi

MAX_PROFILES=32        # profiles listed and accepted as arguments
MAX_NAME_BYTES=256     # a NetworkManager connection id
MAX_HOST_BYTES=253     # a DNS name
MAX_TEXT_BYTES=300     # a toast line
MAX_LIST_BYTES=65536   # nmcli output consumed by `list`
MAX_QUERY_BYTES=1048576 # the active-connections query; longer is a failed query
MAX_PEERS_BYTES=8192   # nmcli output consumed per profile
MAX_HTTP_BYTES=4096    # Cloudflare trace response
NM_DOWN_WAIT=10        # seconds nmcli waits for a deactivation
NM_UP_WAIT=20          # seconds nmcli waits for an activation
NM_QUERY_WAIT=5        # seconds for the active-connections query
# Worst cases, each step bounded by `timeout -k 3`: a down 15 s, an up 25 s,
# a query 8 s, the lock 10 s (creating its directory 5 s, taking it 5 s).
# `up` with N previous tunnels: 90 + 40 N s. Panel.qml's deadline is
# 95 + 40 N with N the --max-others bound, and the helper refuses a larger
# set (exit 7), so the panel's deadline is always the longer one.
# `down` of N: 18 + 15 N s (Panel.qml: 20 + 15 N). The restore after a
# signal, which only checks the lock it inherits (5 s): 36 + 25 N s, run
# under 40 + 25 N.
GLYPH="󰖂"

clip() { printf '%s' "$1" | tr -d '\000-\037\177' | head -c "$2"; }
json_str() { clip "$1" "$2" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
bytes() { printf '%s' "$1" | wc -c; }

# A profile name: non-empty, no control characters, bounded.
valid_name() {
  [ -n "$1" ] || return 1
  [ "$(bytes "$1")" -le "$MAX_NAME_BYTES" ] || return 1
  [ "$(printf '%s' "$1" | tr -d '\000-\037\177')" = "$1" ]
}

# A NetworkManager connection UUID, 8-4-4-4-12 hex digits.
valid_uuid() {
  printf '%s' "$1" | grep -Eq '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$'
}

# The kernel's dev_valid_name(): 1-15 bytes, not "." or "..", no "/", ":" or
# whitespace. Checked before the name goes anywhere near /sys/class/net.
# Control characters, which the kernel allows, are refused too: the name is
# shown and travels in JSON. A quote or a backslash is allowed and escaped.
valid_iface() {
  case "$1" in ''|.|..|*/*|*:*|*[[:space:]]*|*[[:cntrl:]]*) return 1 ;; esac
  [ "$(bytes "$1")" -le 15 ]
}

# Exactly four decimal octets 0-255, no leading zeros.
valid_ipv4() {
  printf '%s' "$1" | grep -Eq '^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'
}

# A peer endpoint host: DNS label characters, or an IPv4/IPv6 literal.
valid_host() {
  printf '%s' "$1" | grep -Eq '^[][A-Za-z0-9.:-]{1,253}$'
}

cmd_list() {
  # One nmcli call for identity and state. NAME goes last because nmcli
  # escapes ":" and "\" inside it in terse mode; the fields before it never
  # contain a colon, so the name is everything after the fifth one. A failed
  # query exits 1 with nothing printed, so it never reads as "no profiles".
  # A row cut at MAX_LIST_BYTES has no newline, so `read` drops it whole.
  out=$(nmcli -t -f UUID,TYPE,ACTIVE,TIMESTAMP,DEVICE,NAME connection show 2>/dev/null) || exit 1
  printf '%s\n' "$out" \
    | head -c "$MAX_LIST_BYTES" \
    | {
      n=0
      sep=''
      printf '['
      while IFS= read -r line; do
        uuid=${line%%:*}; rest=${line#*:}
        type=${rest%%:*}; rest=${rest#*:}
        [ "$type" = wireguard ] || continue
        valid_uuid "$uuid" || continue
        n=$((n + 1))
        [ "$n" -le "$MAX_PROFILES" ] || break
        active=${rest%%:*}; rest=${rest#*:}
        ts=${rest%%:*}; rest=${rest#*:}
        dev=${rest%%:*}
        case "$dev" in *\\*) dev=$(printf '%s' "$dev" | sed 's/\\\(.\)/\1/g') ;; esac
        name=$(printf '%s' "${rest#*:}" | sed 's/\\\(.\)/\1/g')
        valid_name "$name" || continue
        [ "$active" = yes ] && active=true || active=false
        case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
        [ "$(bytes "$ts")" -le 12 ] || ts=0
        valid_iface "$dev" || dev=''
        case "$dev" in *[\"\\]*) dev=$(printf '%s' "$dev" | sed 's/\\/\\\\/g; s/"/\\"/g') ;; esac
        # The first peer endpoint, host part only. nmcli escapes the ":" before
        # the port; a bracketed IPv6 literal keeps its own colons.
        host=$(nmcli -g wireguard.peers connection show uuid "$uuid" 2>/dev/null \
          | head -c "$MAX_PEERS_BYTES" | tr -d '\\' \
          | sed -n 's/.*endpoint=\([^ ]*\):[0-9]\{1,5\}.*/\1/p' | head -n 1)
        valid_host "$host" || host=''
        # Every string field is JSON-safe here: the name and the interface
        # are escaped, the UUID and the host are validated to characters
        # that need no escaping.
        printf '%s{"uuid":"%s","name":"%s","active":%s,"iface":"%s","host":"%s","since":%s}' \
          "$sep" "$uuid" "$(json_str "$name" "$MAX_NAME_BYTES")" "$active" "$dev" "$host" "$ts"
        sep=','
      done
      printf ']\n'
    }
}

cmd_stats() {
  valid_iface "$1" || exit 65
  dir="/sys/class/net/$1/statistics"
  for f in rx_bytes tx_bytes; do
    v=$(head -c 32 "$dir/$f" 2>/dev/null | tr -d '\n')
    case "$v" in ''|*[!0-9]*) v=-1 ;; esac
    printf '%s\n' "$v"
  done
}

# Prints the exit IPv4 address, or nothing. HTTPS only, no redirects,
# connect and total deadlines, response capped by curl and again by head;
# accepted only when the trace has exactly one canonical ip= line.
cmd_ip() {
  out=$(curl -4 -s -f --proto '=https' --max-redirs 0 --connect-timeout 3 -m 6 \
        --max-filesize "$MAX_HTTP_BYTES" https://1.1.1.1/cdn-cgi/trace 2>/dev/null \
        | head -c "$MAX_HTTP_BYTES" | tr -d '\r')
  ips=$(printf '%s\n' "$out" | sed -n 's/^ip=//p')
  [ "$(printf '%s\n' "$ips" | grep -c .)" -eq 1 ] || return 1
  ip=$(printf '%s\n' "$ips" | head -n 1)
  valid_ipv4 "$ip" || return 1
  printf '%s\n' "$ip"
}

# UUIDs are hex digits and dashes only, so lists of them are kept as
# space-separated strings and expanded unquoted: no word splitting or glob
# surprise is possible.
check_uuids() {
  [ $# -ge 1 ] && [ $# -le "$MAX_PROFILES" ] || exit 65
  for x in "$@"; do valid_uuid "$x" || exit 65; done
}

# run BOUND CMD...: CMD under `timeout -k 3 BOUND`, which gives it its own
# process group, started in the background and waited for. A signal then
# interrupts `wait` and its trap runs at once, not after the step. The step
# runs without fd 9, so nothing it leaves behind holds the lock, and when it
# ends (done or at its deadline) whatever is left of its group is killed, so
# nothing of it can change a connection once the next step or command runs.
# A process with a KILL pending runs no more code, so there is no wait.
step=''
untouched=''
run() {
  b=$1; shift
  timeout -k 3 "$b" "$@" 9>&- &
  reap
}
reap() {
  step=$!
  wait "$step"; r=$?
  kill -KILL "-$step" 2>/dev/null
  step=''
  return "$r"
}
nm_up() { run $((NM_UP_WAIT + 2)) nmcli -w "$NM_UP_WAIT" connection up uuid "$1" >/dev/null 2>&1; }
nm_down() { run $((NM_DOWN_WAIT + 2)) nmcli -w "$NM_DOWN_WAIT" connection down uuid "$1" >/dev/null 2>&1; }

# Reads the active connections into $act, one UUID:TYPE:STATE per line.
# NetworkManager lists a connection there from "activating" to
# "deactivating", so being listed does not mean being up. Fails when nmcli
# fails, when its answer cannot be read and when it is longer than
# MAX_QUERY_BYTES (it lists every connection type, so MAX_PROFILES does not
# bound it): a tunnel missing from a cut answer would read as gone. So a
# caller can tell "not active" from "unknown". $known is set while the last
# query succeeded. One byte past the limit is read to see the overflow, and
# the "x" keeps the command substitution from dropping a newline there.
known=''
query_active() {
  known='' act=''
  run "$NM_QUERY_WAIT" nmcli -t -f UUID,TYPE,STATE connection show --active >"$scratch" 2>/dev/null || return 1
  act=$(head -c $((MAX_QUERY_BYTES + 1)) "$scratch" 2>/dev/null && echo x) || { act=''; return 1; }
  act=${act%x}
  [ "$(bytes "$act")" -le "$MAX_QUERY_BYTES" ] || { act=''; return 1; }
  known=1
}
# A UUID is hex digits and dashes, so it is safe in the pattern. is_up: in
# $act and "activated". is_listed: in $act in any state, so not yet gone.
is_up() { printf '%s\n' "$act" | grep -qi "^$1:[^:]*:activated$"; }
is_listed() { printf '%s\n' "$act" | grep -qi "^$1:"; }
lower() { printf '%s' "$1" | tr A-F a-f; }
# The WireGuard connections in $act other than $target, lowercase: every
# one in any state into $others (their number into $nothers), the
# "activated" ones also into $prev.
active_wireguard() {
  prev='' others='' nothers=0
  t=$(lower "$target")
  for e in $(printf '%s\n' "$act" | sed -n 's/^\([0-9A-Fa-f-]*\):wireguard:\([a-z-]*\)$/\1:\2/p' | tr A-F a-f); do
    x=${e%%:*}
    valid_uuid "$x" || continue
    [ "$x" != "$t" ] || continue
    case " $others " in *" $x "*) continue ;; esac
    others="$others $x" nothers=$((nothers + 1))
    [ "${e#*:}" != activated ] || prev="$prev $x"
  done
}

# The directory of the lock and the scratch file: $XDG_RUNTIME_DIR, or a
# private one in the cache directory when that is unset or not the user's.
lock_dir() {
  if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ] && [ -O "$XDG_RUNTIME_DIR" ]; then
    lockdir=$XDG_RUNTIME_DIR
  else
    [ -n "${HOME:-}" ] || exit 70
    lockdir="${XDG_CACHE_HOME:-$HOME/.cache}/omarchy-wireguard"
    [ -d "$lockdir" ] || timeout -k 3 2 mkdir -p -m 700 "$lockdir" 9>&- 2>/dev/null || exit 70
    [ -O "$lockdir" ] || exit 70
  fi
}

# Opens the lock file on fd 9 and takes the lock, or exits 75 when another
# process holds it. Only the helper and the restore it hands over to hold
# fd 9: every other command runs with it closed (see `run`).
take_lock() {
  lock_dir
  { command exec 9>>"$lockdir/omarchy-wireguard.lock"; } 2>/dev/null || exit 70
  timeout -k 3 2 flock -E 75 -n 9 2>/dev/null &
  reap
  case $? in
    0) ;;
    75|124|137) exit 75 ;;
    *) exit 70 ;;
  esac
}

# The query output goes through a file because the query runs in the
# background (see `run`); a command substitution would hold a signal's trap
# until it ends. One fixed file next to the lock, written only by the lock
# holder: the restore after an interruption reuses it and removes it when
# it ends, so a helper killed by the outer KILL leaves nothing behind.
open_scratch() {
  scratch="$lockdir/omarchy-wireguard.active"
  trap 'timeout -k 3 2 rm -f "$scratch" 9>&-' EXIT
}

# finish CODE: the result line of `up` (+UUID verified activated by the last
# query, -UUID not), then exit CODE. The panel names tunnels from this line
# only, never from its own list.
finish() {
  line=''
  for x in $prev; do
    if [ -n "$known" ] && is_up "$x"; then line="$line +$x"; else line="$line -$x"; fi
  done
  printf '%s\n' "${line# }"
  exit "$1"
}

# Takes TARGET down (unless it was never brought up) and brings back every
# PREV that is not activated, then exits with the verified result: 1 no
# PREV, 3 every PREV activated, 4 not, 5 TARGET still listed in any state.
# A TARGET that is not verified gone keeps the PREVs down, so two gateways
# are never brought up together: when the query after its down fails, the
# restore stops there with 8. When TARGET was never brought up and that
# query fails, every PREV is brought up. A failed final query gives 8.
restore() {
  [ -n "$untouched" ] || nm_down "$target"
  if query_active; then
    is_listed "$target" && finish 5
    todo=''
    for x in $prev; do is_up "$x" || todo="$todo $x"; done
  elif [ -n "$untouched" ] && [ -n "$prev" ]; then
    todo=$prev
  else
    finish 8
  fi
  [ -n "$prev" ] || finish 1
  for x in $todo; do nm_up "$x"; done
  query_active || finish 8
  is_listed "$target" && finish 5
  for x in $prev; do is_up "$x" || finish 4; done
  finish 3
}

# gone PGID: up to 1 s for every process of a killed step's group to be
# gone, so nothing of it can still act once the restore starts. A process
# still listed after that has a KILL pending and runs no more code, and a
# longer wait would eat the 3 s before the outer KILL.
gone() {
  i=0
  while kill -0 "-$1" 2>/dev/null && [ "$i" -lt 10 ]; do
    timeout -k 3 1 sleep 0.1 9>&-
    i=$((i + 1))
  done
}

# TERM, INT or HUP during a switch. The supervising `timeout` sends KILL to
# this process group 3 s after its TERM, so the restore runs as a new
# `timeout` (own process group, own deadline) that the KILL does not reach.
# The step's whole group is killed first (`kill -KILL -PGID`: dash refuses
# `--` there), not only its `timeout`, so an activation cannot land after
# the restore has checked the state. The plain PID covers a step killed
# before its `timeout` made its own group. The restore's output goes
# nowhere: the panel's pipe must not outlive this process, and a stopped
# switch gets no result line.
interrupted() {
  trap '' TERM INT HUP
  if [ -n "$step" ]; then
    kill -KILL "-$step" 2>/dev/null || kill -KILL "$step" 2>/dev/null
    wait "$step"
    gone "$step"
  fi
  set -- $prev
  WG_HELPER_LOCKED=1 timeout -k 3 $((40 + 25 * $#)) sh "$0" restore "$target" "$@" >/dev/null 2>&1 &
  wait "$!"
  exit "$?"
}

# --max-others N: 1 to MAX_PROFILES - 1, no leading zero.
valid_count() {
  case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac
  [ "$(bytes "$1")" -le 2 ] && [ "$1" -lt "$MAX_PROFILES" ]
}

cmd_up() {
  bound=''
  if [ "${1:-}" = --exclusive ]; then
    [ $# -eq 4 ] && [ "$2" = --max-others ] || exit 64
    valid_count "$3" || exit 65
    bound=$3
    shift 3
  fi
  [ $# -eq 1 ] || exit 64
  check_uuids "$1"
  target=$1
  take_lock
  open_scratch
  # Exclusive: the others are every WireGuard connection listed now but the
  # target, in any state, read under the lock; the previous tunnels are
  # those of them that are activated. Nothing is changed when that is
  # unknown (6) or more than the panel's deadline was computed for (7).
  prev='' others=''
  if [ -n "$bound" ]; then
    query_active || exit 6
    active_wireguard
    [ "$nothers" -le "$bound" ] || exit 7
  fi
  trap interrupted TERM INT HUP
  for x in $others; do nm_down "$x"; done
  # Every other must be gone before the target goes up, so two gateways are
  # never active at once. A failed check counts as not gone.
  if [ -n "$others" ]; then
    stuck=1
    if query_active; then
      stuck=''
      for x in $others; do is_listed "$x" && stuck=1; done
    fi
    if [ -n "$stuck" ]; then
      untouched=1
      restore
    fi
  fi
  # Success only when one query shows the target activated and every other
  # gone. When that query fails nothing is claimed (8) and nothing more is
  # changed.
  if nm_up "$target"; then
    query_active || finish 8
    ok=1
    is_up "$target" || ok=''
    for x in $others; do is_listed "$x" && ok=''; done
    [ -z "$ok" ] || finish 0
  fi
  # A failed activation goes back down so NetworkManager does not keep
  # retrying it, and the previous tunnels come back so a failed switch does
  # not leave traffic on the ordinary route.
  restore
}

# Started by `interrupted` with WG_HELPER_LOCKED=1: fd 9 is the lock of the
# `up` it restores for, held already (flock on the same open file succeeds).
cmd_restore() {
  check_uuids "$@"
  target=$1; shift
  prev=$*
  if [ "${WG_HELPER_LOCKED:-}" = 1 ]; then
    timeout -k 3 2 flock -n 9 2>/dev/null &
    reap || exit 70
    lock_dir
  else
    take_lock
  fi
  open_scratch
  restore
}

# Exit 0 when the query afterwards lists none of the UUIDs in any state,
# whatever nmcli returned, 1 when it lists one, 8 when it fails.
cmd_down() {
  check_uuids "$@"
  take_lock
  open_scratch
  for x in "$@"; do nm_down "$x"; done
  query_active || exit 8
  for x in "$@"; do is_listed "$x" && exit 1; done
  exit 0
}

cmd_notify() {
  case "$1" in normal|critical) ;; *) exit 65 ;; esac
  exec omarchy-notification-send -u "$1" -g "$GLYPH" WireGuard "$(clip "$2" "$MAX_TEXT_BYTES")"
}

cmd_notify_connect() {
  lead=$(clip "$1" "$MAX_TEXT_BYTES")
  expected=${2:-}
  valid_ipv4 "$expected" || expected=''
  ip=$(cmd_ip) || ip=''
  u=normal
  if [ -z "$ip" ]; then body="$lead · exit IP not verified"
  elif [ -n "$expected" ] && [ "$ip" != "$expected" ]; then body="$lead · exit IP $ip, expected $expected"; u=critical
  else body="$lead · exit IP $ip"
  fi
  exec omarchy-notification-send -u "$u" -g "$GLYPH" WireGuard "$body"
}

[ $# -ge 1 ] || exit 64
cmd=$1; shift
case "$cmd" in
  list)           [ $# -eq 0 ] || exit 64; cmd_list ;;
  stats)          [ $# -eq 1 ] || exit 64; cmd_stats "$1" ;;
  ip)             [ $# -eq 0 ] || exit 64; cmd_ip ;;
  up)             cmd_up "$@" ;;
  down)           cmd_down "$@" ;;
  restore)        cmd_restore "$@" ;;
  notify)         [ $# -eq 2 ] || exit 64; cmd_notify "$1" "$2" ;;
  notify-connect) [ $# -ge 1 ] && [ $# -le 2 ] || exit 64; cmd_notify_connect "$@" ;;
  *)              exit 64 ;;
esac
