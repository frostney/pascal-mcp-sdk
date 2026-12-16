#!/usr/bin/env bash
# Build the Quick Start with the local SDK and run Troubleshooting's requests.
set -euo pipefail
source tools/casts/lib.sh

project=$(mktemp -d)
trap 'rm -rf "$project"' EXIT
mkdir "$project"/{build,sdk,source}
cp lwpt.cfg "$project/sdk/"
ln -s "$PWD/source" "$project/sdk/source"

awk '/^```pascal$/ { code = 1; next } code && /^```$/ { exit } code' \
  docs/guides/quick-start.md > "$project/source/greeting.pas"
awk '/^\.\/build\/greeting <</ { input = 1; next } input && /^EOF$/ { exit } input' \
  docs/guides/troubleshooting.md > "$project/requests.jsonl"
cd "$project"

say 'Build the Quick Start server with Free Pascal'
run '(cd sdk && fpc @lwpt.cfg -FU../build -FE../build ../source/greeting.pas) 2>&1 | grep -E "^Linking|Error:|Fatal:"'
say 'Discover the server and call greet with name Ada'
run "./build/greeting < requests.jsonl | jq -r '.result.content[]?.text'"
expect 'length == 2 and .[0].result.serverInfo.name == "greeting" and
  .[1].result.isError == false and .[1].result.content[0].text == "Hello, Ada!"'
sleep 1
