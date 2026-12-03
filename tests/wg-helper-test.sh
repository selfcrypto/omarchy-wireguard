#!/bin/sh
# Tests for `wg-helper.sh up`. A fake nmcli goes first on PATH: it logs its
# argv (each argument in <>) and fails `connection up` / `connection down` for
# the names listed in FAIL_UP / FAIL_DOWN ("|a|b|"). The real nmcli is never
# called, so nothing touches this machine's network.
#
#   sh tests/wg-helper-test.sh      exit 0 when every case passes, 1 otherwise

set -u

here=$(cd "$(dirname "$0")" && pwd)
helper="$here/../wg-helper.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir "$tmp/bin"
cat > "$tmp/bin/nmcli" <<'EOF'
#!/bin/sh
for a in "$@"; do printf '<%s>' "$a"; done >> "$NMCLI_LOG"
printf '\n' >> "$NMCLI_LOG"
eval "name=\${$#}"
case "$4" in
  up)   case "${FAIL_UP:-}" in *"|$name|"*) exit 4 ;; esac ;;
  down) case "${FAIL_DOWN:-}" in *"|$name|"*) exit 10 ;; esac ;;
esac
exit 0
EOF
chmod +x "$tmp/bin/nmcli"
PATH="$tmp/bin:$PATH"
export PATH
NMCLI_LOG="$tmp/log"
export NMCLI_LOG

if [ "$(command -v nmcli)" != "$tmp/bin/nmcli" ]; then
  echo "FAIL - fake nmcli is not first on PATH"
  exit 1
fi

up() { printf '<-w><20><connection><up><%s>\n' "$1"; }
dn() { printf '<-w><10><connection><down><%s>\n' "$1"; }

failed=0

# check NAME WANT_EXIT EXPECTED_LOG FAIL_UP FAIL_DOWN -- HELPER_ARGS...
check() {
  name=$1 want=$2 expected=$3
  FAIL_UP=$4 FAIL_DOWN=$5
  export FAIL_UP FAIL_DOWN
  shift 6
  : > "$NMCLI_LOG"
  sh "$helper" up "$@" >/dev/null 2>&1
  got=$?
  log=$(cat "$NMCLI_LOG")
  if [ "$got" -eq "$want" ] && [ "$log" = "$expected" ]; then
    echo "ok   - $name"
  else
    echo "FAIL - $name: exit $got (want $want)"
    echo "       nmcli calls:"
    printf '%s\n' "$log" | sed 's/^/         /'
    echo "       wanted:"
    printf '%s\n' "$expected" | sed 's/^/         /'
    failed=1
  fi
}

check "plain connect ok" 0 "$(up A)" "" "" -- A

check "plain connect fails, target taken down" 1 \
  "$(up A; dn A)" "|A|" "" -- A

check "switch ok" 0 \
  "$(dn B; dn C; up A)" "" "" -- A B C

check "switch fails, restore works" 3 \
  "$(dn B; up A; dn A; up B)" "|A|" "" -- A B

check "switch fails, two others restored in order" 3 \
  "$(dn B; dn C; up A; dn A; up B; up C)" "|A|" "" -- A B C

check "switch fails, restore fails" 4 \
  "$(dn B; up A; dn A; up B)" "|A|B|" "" -- A B

check "switch fails, one of two restores fails, both tried" 4 \
  "$(dn B; dn C; up A; dn A; up B; up C)" "|A|C|" "" -- A B C

check "other whose down failed is not brought up again" 3 \
  "$(dn B; dn C; up A; dn A; up C)" "|A|" "|B|" -- A B C

check "every other's down failed, plain failure" 1 \
  "$(dn B; up A; dn A)" "|A|" "|B|" -- A B

check "names with spaces and glob characters stay one argument" 3 \
  "$(dn 'wg *'; up 'wg one'; dn 'wg one'; up 'wg *')" "|wg one|" "" -- "wg one" "wg *"

exit "$failed"
