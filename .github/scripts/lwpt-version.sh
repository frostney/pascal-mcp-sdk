#!/usr/bin/env bash
# CLI installation reads only .github/lwpt-version. The weekly update can
# propose both pins together, but must never downgrade either one.
set -euo pipefail

require_version() {
  if [[ ! $1 =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
    printf 'lwpt-version: expected one exact MAJOR.MINOR.PATCH in %s\n' "$2" >&2
    exit 1
  fi
  printf '%s\n' "$1"
}

cli_version() {
  local version
  version=$(awk 'NR == 1 { sub(/\r$/, ""); print } END { if (NR != 1) exit 1 }' .github/lwpt-version) ||
    { echo 'lwpt-version: expected one line in .github/lwpt-version' >&2; return 1; }
  require_version "$version" .github/lwpt-version
}

testing_version() {
  local versions
  if ! awk '
    /^[[:space:]]*\[/ { dev = ($0 ~ /^[[:space:]]*\[dev-dependencies\][[:space:]]*(#|$)/) }
    /^[[:space:]]*testing[[:space:]]*=/ { count++; if (dev) in_dev++ }
    END { exit !(count == 1 && in_dev == 1) }
  ' lwpt.toml; then
    echo 'lwpt-version: expected one testing entry under [dev-dependencies] in lwpt.toml' >&2
    return 1
  fi
  versions=$(sed -n 's/^testing = { source = "frostney\/lwpt", version = "\([^"]*\)".*/\1/p' lwpt.toml)
  require_version "$versions" lwpt.toml
}

case "${1:-}" in
  '') cli_version ;;
  --testing) testing_version ;;
  --verify)
    expected=$(require_version "${2:-}" 'bump target')
    cli=$(cli_version)
    testing=$(testing_version)
    if [[ $cli != "$expected" || $testing != "$expected" ]]; then
      printf 'Expected both versions to be %s, got CLI %s and testing %s\n' "$expected" "$cli" "$testing" >&2
      exit 1
    fi
    ;;
  --bump)
    latest=$(require_version "${2:-}" 'tap version')
    cli=$(cli_version)
    testing=$(testing_version)
    newest=$(printf '%s\n' "$cli" "$testing" "$latest" | sort -V | tail -n 1)
    if [[ $latest = "$newest" && ( $cli != "$latest" || $testing != "$latest" ) ]]; then
      echo true
    else
      echo false
    fi
    ;;
  *) echo 'usage: lwpt-version.sh [--testing | --bump VERSION | --verify VERSION]' >&2; exit 1 ;;
esac
