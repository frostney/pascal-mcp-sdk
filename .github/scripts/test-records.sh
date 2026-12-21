#!/usr/bin/env bash
# Verify the compiler and target before running real record callbacks.
set -euo pipefail
cd "$(dirname "$0")/../.."

target=(-B)
exe=''
case "$1" in
  linux-x64) expected=x86_64-linux ;;
  linux-arm64) expected=aarch64-linux ;;
  macos-x64) expected=x86_64-darwin ;;
  macos-arm64) expected=aarch64-darwin ;;
  win64) expected=x86_64-win64; exe=.exe ;;
  win32) expected=i386-win32; exe=.exe; target+=(-Pi386 -Twin32) ;;
  *) echo "Unknown platform $1" >&2; exit 1 ;;
esac

# Windows reports CRLF even in a Git Bash runner.
compiler() {
  fpc @lwpt.cfg "${target[@]}" "$@"
}

version=$(compiler -iW | tr -d '\r')
cpu=$(compiler -iTP | tr -d '\r')
os=$(compiler -iTO | tr -d '\r')
echo "Free Pascal $version on $cpu-$os"
test "$version" = '3.3.1+18'
test "$cpu-$os" = "$expected"

for mode in checked optimized; do
  out="build/record-tests/$mode"
  mkdir -p "$out"
  if [[ "$mode" == checked ]]; then
    flags=(-Cr -Co -Ct -Ci -Sa -gl)
  else
    flags=(-O4 -dPRODUCTION -CX -XX)
  fi
  compiler "${flags[@]}" -FU"$out" -o"$out/records$exe" \
    source/units/MCP.RecordSchema.Test.pas
  "$out/records$exe"
  if [[ "$os" == linux ]]; then
    echo "Record suite under LC_ALL=C ($mode)"
    LC_ALL=C "$out/records$exe"
  fi

  compiler "${flags[@]}" -FU"$out" -o"$out/mcprecords$exe" \
    source/apps/mcprecords.pas
  "$out/mcprecords$exe" > "$out/replies.jsonl" <<'EOF'
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"rich_search","arguments":{"query":"Pascal","filter":{"minScore":90}},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"rich_search","arguments":{"query":"Pascal","filter":{"minScroe":90}},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
EOF
  test "$(wc -l < "$out/replies.jsonl")" -eq 2
  sed -n '1p' "$out/replies.jsonl" | grep -F 'Learning Pascal' | grep -F 'Showing 1 of 1'
  sed -n '2p' "$out/replies.jsonl" | grep -F 'filter.minScroe'
done
