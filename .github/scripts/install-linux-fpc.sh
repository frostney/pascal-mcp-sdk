#!/usr/bin/env bash
# Pin both Linux x64 releases independently of the runner's package manager.
# -iV also reports 3.2.4 for an RC. Only the full version proves the pin.
set -euo pipefail

version=${1:?expected the FPC release}
case "$version" in
  3.2.2) digest=5adac308a5534b6a76446d8311fc340747cbb7edeaacfe6b651493ff3fe31e83 ;;
  3.2.4) digest=7f46704ed33f53e087a3ed8dcbfeb62281059b6c17fdee385cbd39b0dc8fae3e ;;
  *) echo "Unsupported FPC release: $version" >&2; exit 1 ;;
esac

prefix=$(mktemp -d "$RUNNER_TEMP/fpc-$version.XXXXXXXX")
cd "$prefix"
archive="fpc-$version.x86_64-linux"
curl --retry 3 -fsSLO "https://downloads.freepascal.org/fpc/dist/$version/x86_64-linux/$archive.tar"
printf '%s  %s\n' "$digest" "$archive.tar" | sha256sum -c -

# The binary distribution nests the compiler, units and utilities in
# separate archives. Install them privately without changing /etc/fpc.cfg.
tar xf "$archive.tar" "$archive/binary.x86_64-linux.tar"
tar xf "$archive/binary.x86_64-linux.tar" -C "$archive"
for package in "$archive"/*.tar.gz; do
  tar xzf "$package"
done
ln -s "$prefix/lib/fpc/$version/ppcx64" bin/ppcx64
export PATH="$prefix/bin:$PATH"
export PPC_CONFIG_PATH="$prefix"
fpcmkcfg -d "basepath=$prefix/lib/fpc/$version" -o "$prefix/fpc.cfg"

actual=$(fpc -iW)
echo "Free Pascal $actual"
if [[ "$actual" != "$version" ]]; then
  echo "Expected FPC $version final, found $actual" >&2
  exit 1
fi
echo "$prefix/bin" >> "$GITHUB_PATH"
echo "PPC_CONFIG_PATH=$prefix" >> "$GITHUB_ENV"
