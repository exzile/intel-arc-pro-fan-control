#!/usr/bin/env bash
# Runs the tuning scripts against a fake sysfs tree in a temp folder - no GPU
# needed, and nothing outside that folder is written.
# Usage: sudo bash tests/test-xe-gpu-oc.sh [scripts-dir]   (the scripts need uid 0)
set -uo pipefail
SCRIPTS="${1:-$(cd "$(dirname "$0")/.." && pwd)/scripts}"
fails=0

curve(){ local i; for ((i=0; i<$1; i++)); do echo "$i $((600 + i*5))"; done; }
setup(){ # $1 live points, $2 saved stock points (0 = none)
  T="$(mktemp -d)" || exit 1
  OC="$T/dev/tile0/gt0/oc/vf_curve"; STOCK="$T/state/stock-curve"
  mkdir -p "$(dirname "$OC")" "$T/dev/power" "$T/state"
  curve "$1" > "$OC"; [ "$2" -eq 0 ] || curve "$2" > "$STOCK"
  sed -e "s|^DEV=.*|DEV=$T/dev|" -e "s|^STOCKDIR=.*|STOCKDIR=$T/state|" \
      -e "s|^CONF=.*|CONF=$T/conf|" "$SCRIPTS/xe-gpu-oc.sh" > "$T/oc.sh"
}
oc(){ bash "$T/oc.sh" "$@" > "$T/out" 2>&1; }
oc_fails(){ ! oc "$@"; }
check(){ local d="$1"; shift; if "$@"; then echo "ok   $d"; else echo "FAIL $d"; cat "$T/out"; fails=1; fi; }
last_is(){ [ "$(tail -1 "$OC")" = "$1" ]; }
stock_is(){ diff -q <(curve "$1") "$STOCK" >/dev/null 2>&1; }

for n in 85 86; do
  setup $n 0
  check "$n points: offset on a fresh install" oc offset 30
  check "$n points: last point moved" last_is "$((n-1)) $((600 + (n-1)*5 + 30))"
  check "$n points: stock saved intact" stock_is $n
  check "$n points: reset" oc reset
  check "$n points: reset restores stock" last_is "$((n-1)) $((600 + (n-1)*5))"
done

setup 86 85
check "85-point stock file: offset" oc offset 30
check "85-point stock file: extended" stock_is 86
check "85-point stock file: point 85 moved" last_is "85 1055"

setup 86 0; check "curve accepts index 85" oc curve 0:700 85:1035
setup 86 0; check "curve rejects index 86" oc_fails curve 86:1035
setup 86 0; check "set accepts index 85" oc set 85 1035
check "set moved point 85" last_is "85 1035"
check "set saved stock first" stock_is 86
setup 86 0; check "set rejects index 86" oc_fails set 86 1035
check "set rejects out-of-range voltage" oc_fails set 60 1300
setup 86 0; : > "$STOCK"; oc offset 30; check "empty stock file is replaced" stock_is 86
setup 86 0; : > "$OC"; check "empty live curve is refused" oc_fails offset 30
check "refusal leaves no stock file" [ ! -e "$STOCK" ]

# power cap: a shadowed rd() plays a driver that clamps to 190 W
pw(){ (
  source <(sed -n '/^set_power_w()/,/}$/p' "$SCRIPTS/xe-gpu-tune.sh" | sed -n '1,/^}/p')
  HW="$T"; echo 0 > "$T/power1_cap"
  rd(){ local v; v=$(cat "$1"); echo $(( v > 190000000 ? 190000000 : v )); }
  set_power_w "$1" ) > "$T/out" 2>&1; }
pw 220
check "220 W clamped: reports 190 W" grep -q 'cap -> 190 W' "$T/out"
check "220 W clamped: explains why" grep -q 'requested 220 W' "$T/out"
pw 180
check "180 W: applied as asked" grep -q 'cap -> 180 W' "$T/out"
exit $fails
