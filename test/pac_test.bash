#!/usr/bin/env bash
# Tests for pac's package-manager selection and dependency checks.
# Runs pac against stub pacman/yay/paru commands that only record how they were called,
# so it is safe to run anywhere (no Arch, no root, nothing gets installed).
# Usage: bash test/pac_test.bash

PAC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/pac"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Only the tools pac itself needs, so a real pacman/yay/paru on this machine can't leak in.
TOOLS="$WORK/tools"
mkdir -p "$TOOLS"
for tool in awk basename cat find grep egrep rm sed sort xargs; do
  path=$(command -v "$tool") && ln -s "$path" "$TOOLS/$tool"
done

failures=0
passes=0

# setup <stub>... : fresh stub dir containing only the named commands, and an empty call log
setup() {
  STUBS="$WORK/stubs.$RANDOM$RANDOM"
  LOG="$WORK/calls.$RANDOM$RANDOM"
  mkdir -p "$STUBS"
  : > "$LOG"
  local stub
  for stub in "$@"; do
    printf '#!%s\necho "%s $*" >> "%s"\n' "$BASH" "$stub" "$LOG" > "$STUBS/$stub"
    chmod +x "$STUBS/$stub"
  done
}

# run_pac [VAR=value...] -- <pac args>: runs pac with a clean environment, sets OUT, ERR, STATUS
run_pac() {
  local env_vars=()
  while [ "$1" != "--" ]; do env_vars+=("$1"); shift; done
  shift
  env -i HOME="$WORK" PATH="$STUBS:$TOOLS" PAC_MUTE_CMD_ECHO=1 "${env_vars[@]}" \
    "$BASH" "$PAC" "$@" > "$WORK/out" 2> "$WORK/err"
  STATUS=$?
  OUT=$(cat "$WORK/out")
  ERR=$(cat "$WORK/err")
}

pass() { passes=$((passes + 1)); echo "ok - $1"; }
fail() {
  failures=$((failures + 1))
  echo "not ok - $1"
  echo "  status: $STATUS"
  echo "  stdout: $OUT"
  echo "  stderr: $ERR"
  echo "  calls:  $(cat "$LOG")"
}

expect_calls() { # <description> <expected call log>
  if [ "$STATUS" -eq 0 ] && [ "$(cat "$LOG")" = "$2" ]; then pass "$1"; else fail "$1 (expected calls: $2)"; fi
}

expect_refusal() { # <description> <text stderr must contain>
  if [ "$STATUS" -ne 0 ] && [ ! -s "$LOG" ] && [[ "$ERR" == *"$2"* ]] && [[ "$ERR" != *"command not found"* ]]; then
    pass "$1"
  else
    fail "$1 (expected a refusal mentioning: $2)"
  fi
}

# --- without the AUR ---

setup pacman yay paru
run_pac -- install foo
expect_calls "install uses pacman when PAC_USE_AUR is unset" "pacman -Syuu --needed foo"

setup pacman
run_pac -- remove foo
expect_calls "remove uses pacman" "pacman -Russ foo"

setup
run_pac -- install foo
expect_refusal "missing pacman stops pac before it runs anything" "I require pacman"

setup
run_pac -- --help
if [ "$STATUS" -eq 0 ] && [[ "$OUT" == *"PAC_AUR_HELPER"* ]]; then pass "--help works without any package manager"; else fail "--help works without any package manager"; fi

setup
run_pac --
if [ "$STATUS" -eq 0 ] && [[ "$OUT" == *"pac install"* ]]; then pass "option list works without any package manager"; else fail "option list works without any package manager"; fi

# --- with the AUR ---

setup pacman yay
run_pac PAC_USE_AUR=1 -- install foo
expect_calls "PAC_USE_AUR uses yay when it is installed" "yay -Syuu --needed foo"

setup pacman paru
run_pac PAC_USE_AUR=1 -- install foo
expect_calls "PAC_USE_AUR falls back to paru when yay is missing" "paru -Syuu --needed foo"

setup pacman yay paru
run_pac PAC_USE_AUR=1 -- search foo
expect_calls "yay is preferred when both helpers are installed" "yay -Ss foo"

setup pacman yay paru
run_pac PAC_USE_AUR=1 PAC_AUR_HELPER=paru -- search foo
expect_calls "PAC_AUR_HELPER picks the helper" "paru -Ss foo"

setup pacman yay paru
run_pac PAC_USE_AUR=1 PACMAN_COMMAND=pacman -- list
expect_calls "PACMAN_COMMAND still overrides everything" "pacman -Qe"

setup pacman
run_pac PAC_USE_AUR=1 -- install paru
expect_refusal "missing AUR helper stops pac before it runs anything" "https://aur.archlinux.org/yay.git"
if [[ "$ERR" == *"makepkg -si"* ]] && [[ "$ERR" == *"https://github.com/Jguer/yay#installation"* ]] && [[ "$ERR" != *"pacman -S --needed git base-devel yay"* ]]; then
  pass "missing yay explains how to build it from the AUR"
else
  fail "missing yay explains how to build it from the AUR"
fi

setup pacman yay
run_pac PAC_USE_AUR=1 PAC_AUR_HELPER=paru -- install foo
expect_refusal "missing PAC_AUR_HELPER is reported, not swapped for another helper" "https://aur.archlinux.org/paru.git"

setup pacman yay paru
run_pac PAC_USE_AUR=1 PAC_AUR_HELPER=trizen -- install foo
expect_refusal "unsupported PAC_AUR_HELPER is rejected" 'Unsupported PAC_AUR_HELPER "trizen"'

# --- other dependencies ---

setup pacman
run_pac -- deptree foo
expect_refusal "missing pactree stops deptree" "I require pactree"

setup pacman pactree
run_pac -- deptree foo
if [ "$STATUS" -eq 0 ] && [ "$(cat "$LOG")" = $'pactree foo\npactree -r foo' ]; then pass "deptree runs pactree both ways"; else fail "deptree runs pactree both ways"; fi

setup pacman pactree
run_pac PAC_USE_AUR=1 -- needed_by --flat foo
expect_calls "pactree-only commands don't need the AUR helper" "pactree -u foo"

# outdated needs /etc/pacman.conf for its ignore list, but works without it.
setup pacman checkupdates
run_pac -- outdated
expect_calls "outdated runs checkupdates" "checkupdates "

setup pacman mychecker
run_pac PAC_USE_AUR=1 CHECKUPDATES_COMMAND=mychecker -- outdated
expect_calls "outdated honors CHECKUPDATES_COMMAND without yay or checkupdates+aur" "mychecker "

setup pacman
run_pac -- outdated
expect_refusal "missing checkupdates stops outdated" "I require checkupdates"

echo
echo "$passes passed, $failures failed"
[ "$failures" -eq 0 ]
