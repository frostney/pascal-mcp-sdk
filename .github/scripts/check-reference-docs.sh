#!/usr/bin/env bash
# Reference pages are hand-written. Keep public entry points in sync
# without turning private storage or transport hooks into a public API.
set -euo pipefail
cd "$(dirname "$0")/../.."

# MCP.* units follow the layout in docs/internals/code-style.md. A free
# routine starts in column one. Extension and test-client classes and
# record helpers declare their own public methods and properties.
symbols() {
  awk -v unit="$1" '
    /^interface$/ { inside = 1; next }
    /^implementation$/ { exit }
    !inside { next }
    /^  ((strict )?(private|protected)|end;)/ { exposed = 0 }
    /^  (public|published)/ || / = record helper for / { exposed = 1 }
    /^[[:space:]]*(class +)?(function|procedure|property) +/ {
      if (/^[[:space:]]/ && !exposed) next
      name = ($1 == "class" ? $3 : $2)
      sub(/[^A-Za-z0-9_].*/, "", name)
      if (unit == "Server" || unit == "Content") {
        if (name ~ /^(MCP[A-Z]|Register)/) print name
      } else print name
    }
  ' "source/units/MCP.$1.pas" | sort -u
}

# An incidental mention in a different extension is no substitute for
# the reference itself. Each extension starts with “From `MCP.<unit>`”.
extension_reference() {
  awk -v start="From \`MCP.$1\`" '
    /^From `MCP\./ || /^#/ { printing = index($0, start) == 1 }
    printing
  ' docs/reference/server.md
}

missing=0
count=0
for unit in Server Content Apps Events Skills Subscriptions Tasks Testing RecordSchema; do
  names=$(symbols "$unit")
  if [[ -z "$names" ]]; then
    echo "no public symbols found in MCP.$unit" >&2
    exit 1
  fi
  case "$unit" in
    Server|Content) reference=$(cat docs/reference/*.md) ;;
    RecordSchema) reference=$(cat docs/reference/record-tools.md) ;;
    Testing) reference=$(cat docs/reference/test-client.md) ;;
    *) reference=$(extension_reference "$unit") ;;
  esac
  for name in $names; do
    count=$((count + 1))
    if ! grep -qw "$name" <<< "$reference"; then
      echo "undocumented public symbol: $name (declared in MCP.$unit)"
      missing=1
    fi
  done
done

if [ "$missing" -ne 0 ]; then
  echo "Add the symbol(s) to the appropriate page under docs/reference/."
  exit 1
fi
echo "reference docs cover all $count checked public symbols"
