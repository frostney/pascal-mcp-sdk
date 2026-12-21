#!/usr/bin/env bash
# Launch from the directory made by stage.py.
set -euo pipefail
umask 077
cd -P "$(dirname "$0")"
base="$PWD"
export PYTHONDONTWRITEBYTECODE=1
unset PYTHONOPTIMIZE
fail() {
  printf '%s\n' "$*" >&2
  exit 2
}

mode="${1:-}"
case "$mode" in
  provision|build|smoke|verify|standard|stream|all) ;;
  *) fail "Usage: bash run.sh provision|build|verify|smoke|standard|stream|all" ;;
esac
[ "$#" = 1 ] || fail "Choose one mode per invocation."
[ -f inputs.json ] || fail "Run stage.py first, then run this command from the staged directory."
host=$(uname -sm)
case "$host" in
  'Linux x86_64'|'Darwin arm64') ;;
  *) fail "Use native Linux x86-64 or macOS arm64 for the six-build comparison." ;;
esac

python3 inputs.py
cd compare
if [ "$mode" = provision ]; then
  [ "$host" = 'Linux x86_64' ] || fail "On macOS, set FPC324 and FPC331 and run bash run.sh build."
  [ ! -e toolchains ] || fail "Toolchains already exist. Use a fresh staging directory to provision again."
  bash setup-linux
  exit
fi

if [ "$mode" = build ]; then
  [ ! -e "$base/build.json" ] || fail "Build already exists. Run a suite or stage a fresh build."
  if [ "$host" = 'Darwin arm64' ]; then
    for name in FPC324 FPC331; do
      path=${!name:-}
      [[ "$path" = /* && -f "$path" && -x "$path" ]] || fail "Set $name to the absolute path of an FPC launcher."
    done
  else
    [ -x toolchains/fpc-3.2.4/bin/fpc ] && [ -x b18/bin/fpc-3.3.1 ] || fail "Run bash run.sh provision first."
  fi
  bash peers
  bash compile
  bash ../stream/build
  . ./profile
  export NODE_BIN="$(command -v node)"
  python3 ../stream/matrix.py built
  exit
fi

[ -f "$base/build.json" ] || fail "Run bash run.sh build before measuring."
# Check both halves of a combined run before the first server starts.
case "$mode" in
  verify|smoke) folders=("$mode" "stream-$mode") ;;
  standard) folders=(standard) ;;
  stream) folders=(stream-full) ;;
  all) folders=(standard stream-full) ;;
esac
for folder in "${folders[@]}"; do
  [ ! -e "$base/results/$folder" ] || fail "Found results/$folder. Stage a fresh directory to repeat the suite."
done
. ./profile
export NODE_BIN="$(command -v node)" NODE_ENV=production HOME="$BENCH/home"
python3 ../stream/matrix.py check
if [ "$mode" = verify ]; then
  bash run verify verify
  python3 ../stream/matrix.py verify
  exit
fi
if [ "$mode" = smoke ]; then
  bash run smoke verify
  python3 commands/run_matrix.py --bench-dir "$BENCH" --out-dir "$base/results/smoke" --smoke
  python3 ../stream/matrix.py smoke
  exit
fi
if [ "$mode" = standard ] || [ "$mode" = all ]; then
  bash run standard verify
  bash run standard cold
  bash run standard warm
  for block in 1 2 3 4 5 6; do
    if [ "$(uname -s)" = Darwin ]; then
      python3 ../wait-ports.py --bench-dir "$BENCH" --out-dir "$base/results/standard" --block "http-$block"
    else
      bash run standard "http-$block"
    fi
  done
fi
if [ "$mode" = stream ] || [ "$mode" = all ]; then
  python3 ../stream/matrix.py full
fi
