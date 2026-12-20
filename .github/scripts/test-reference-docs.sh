#!/usr/bin/env bash
# Each removal must fail for the missing name, and restoring it must pass.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/.github/scripts" "$root/source" "$root/docs"
cp .github/scripts/check-reference-docs.sh "$root/.github/scripts/"
cp -R source/units "$root/source/"
cp -R docs/reference "$root/docs/"

check="$root/.github/scripts/check-reference-docs.sh"
"$check"
for symbol in MCPTextContent MCPEventOccurrence AppResource FilterKey AwaitTask MCPRecordResult RegisterText; do
  for page in docs/reference/*.md; do
    perl -pe "s/\b$symbol\b/REMOVED/g" "$page" > "$root/$page"
  done
  if "$check" > "$root/log"; then
    echo "reference check passed without $symbol" >&2
    exit 1
  fi
  grep -F "undocumented public symbol: $symbol " "$root/log"
  cp docs/reference/*.md "$root/docs/reference/"
  "$check" > /dev/null
done

# Keep the mention of EnableTasks in Subscriptions.
sed '/^#### Tasks$/,/^### /s/EnableTasks/REMOVED/g' docs/reference/server.md > "$root/docs/reference/server.md"
grep -qw EnableTasks "$root/docs/reference/server.md"
if "$check" > "$root/log"; then
  echo "a cross-reference satisfied the Tasks reference check" >&2
  exit 1
fi
grep -F 'undocumented public symbol: EnableTasks ' "$root/log"
cp docs/reference/server.md "$root/docs/reference/"

# Private members must stay out, including prefixed ones in MCP.Server.
for unit in Server Testing; do
  file="source/units/MCP.$unit.pas"
  awk '/^implementation$/ {
    print "  TProbe = class"
    print "  private"
    print "    procedure MCPPrivateProbe;"
    print "  public"
    print "    class function RegisterPublicProbe: Boolean; static;"
    print "  strict protected"
    print "    procedure MCPProtectedProbe;"
    print "  strict private"
    print "    procedure MCPHiddenProbe;"
    print "  end;"
  } {print}' "$file" > "$root/$file"
  if "$check" > "$root/log"; then
    echo "reference check missed a public class function in MCP.$unit" >&2
    exit 1
  fi
  grep -F 'undocumented public symbol: RegisterPublicProbe ' "$root/log"
  echo 'RegisterPublicProbe' >> "$root/docs/reference/test-client.md"
  "$check" > /dev/null
  cp "$file" "$root/$file"
  cp docs/reference/test-client.md "$root/docs/reference/"
done
