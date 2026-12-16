#!/usr/bin/env bash
# Exercise CI's two independent inputs, including a deliberately skewed pair.
set -euo pipefail
reader="$(cd "$(dirname "$0")" && pwd)/lwpt-version.sh"
# Exercise the real input that the weekly updater will edit, too.
bash "$reader" --testing >/dev/null
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
mkdir .github
pin_cli() { printf '%s\n' "$1" > .github/lwpt-version; }
pin_testing() {
  printf 'testing = { source = "frostney/lwpt", version = "%s" }\n' "$1" > lwpt.toml
}
reject_version() {
  if bash "$reader" "$@" > /dev/null 2>&1; then
    echo 'Expected the version reader to reject this fixture' >&2
    exit 1
  fi
}

pin_cli 0.11.0
pin_testing 0.9.9
test "$(bash "$reader")" = 0.11.0
test "$(bash "$reader" --testing)" = 0.9.9
test "$(bash "$reader" --bump 0.10.1)" = false
test "$(bash "$reader" --bump 0.11.0)" = true
pin_testing 0.11.0
test "$(bash "$reader" --bump 0.11.0)" = false
test "$(bash "$reader" --bump 0.11.1)" = true
pin_cli 0.9.9
test "$(bash "$reader" --testing)" = 0.11.0
test "$(bash "$reader" --bump 0.10.1)" = false
test "$(bash "$reader" --bump 0.11.0)" = true
reject_version --bump latest

pin_testing '^0.11.0'
test "$(bash "$reader")" = 0.9.9
reject_version --testing
pin_testing 0.10.1
cat lwpt.toml > second
cat second >> lwpt.toml
reject_version --testing
pin_testing 0.10.1
printf 'testing = { source = "frostney/lwpt", version = "" }\n' >> lwpt.toml
reject_version --testing
for bad in latest '0.11' '0.11.0-alpha' '0.11.01' '' $'0.11.0\n0.10.1' $'0.11.0\n'; do
  pin_cli "$bad"
  reject_version
done
rm .github/lwpt-version
reject_version
echo 'Independent CLI and testing version checks passed'
