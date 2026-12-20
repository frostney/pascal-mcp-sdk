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
  printf '[dev-dependencies]\ntesting = { source = "frostney/lwpt", version = "%s" }\n' "$1" > lwpt.toml
}
expect_version() {
  local expected=$1 actual
  shift
  actual=$(bash "$reader" "$@")
  if [[ $actual != "$expected" ]]; then
    printf 'Expected %s for %s, got %s\n' "$expected" "${*:-CLI}" "$actual" >&2
    exit 1
  fi
}
reject_version() {
  local label=$1
  shift
  if bash "$reader" "$@" > /dev/null 2>&1; then
    printf 'Expected the version reader to reject %s\n' "$label" >&2
    exit 1
  fi
}

pin_cli 0.11.0
printf '%s\n' '[dependencies]' 'testing = { source = "frostney/lwpt", version = "0.12.1" }' > lwpt.toml
reject_version 'testing inherited by consumers' --testing
pin_testing 0.9.9
expect_version 0.11.0
expect_version 0.9.9 --testing
expect_version false --bump 0.10.1
expect_version true --bump 0.11.0
reject_version 'different library pin' --verify 0.11.0
pin_testing 0.11.0
bash "$reader" --verify 0.11.0
expect_version false --bump 0.11.0
expect_version true --bump 0.11.1
pin_cli 0.9.9
expect_version 0.11.0 --testing
expect_version false --bump 0.10.1
expect_version true --bump 0.11.0
reject_version 'tap label' --bump latest

pin_testing '^0.11.0'
expect_version 0.9.9
reject_version 'version constraint' --testing
pin_testing 0.10.1
cat lwpt.toml > second
cat second >> lwpt.toml
reject_version 'duplicate library' --testing
pin_testing 0.10.1
printf 'testing = { source = "frostney/lwpt", version = "" }\n' >> lwpt.toml
reject_version 'empty duplicate' --testing
for bad in latest '0.11' '0.11.0-alpha' '0.11.01' '' $'0.11.0\n0.10.1' $'0.11.0\n'; do
  pin_cli "$bad"
  reject_version "CLI pin '$bad'"
done
rm .github/lwpt-version
reject_version 'missing CLI pin'
echo 'Independent CLI and testing version checks passed'
