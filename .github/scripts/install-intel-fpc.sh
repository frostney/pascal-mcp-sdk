#!/usr/bin/env bash
# Homebrew builds FPC from source on Intel macOS. Its bootstrap fails
# assembling the RTL with the runner's current assembler (issue #152).
set -euo pipefail

version=3.2.2
digest=b3220cf4cda9a69ff804a61365a1d8cde255520c262ff8e1c02f5c22e6d1b09c
target=x86_64-darwin
prefix=$(mktemp -d "$RUNNER_TEMP/fpc-$version.XXXXXXXX")
cd "$prefix"
archive="fpc-$version.$target"
curl --retry 3 -fsSLO "https://downloads.freepascal.org/fpc/dist/$version/$target/$archive.tar"
printf '%s  %s\n' "$digest" "$archive.tar" | shasum -a 256 -c -
tar xf "$archive.tar" "$archive/binary.$target.tar"
tar xf "$archive/binary.$target.tar" -C "$archive"
for package in "$archive"/*.tar.gz; do
  tar xzf "$package"
done
ln -s "$prefix/lib/fpc/$version/ppcx64" bin/ppcx64
export PATH="$prefix/bin:$PATH"
export PPC_CONFIG_PATH="$prefix"
fpcmkcfg -d "basepath=$prefix/lib/fpc/$version" -o "$prefix/fpc.cfg"
sdk=$(xcrun --sdk macosx --show-sdk-path)
test -d "$sdk"
echo "-XR$sdk" >> "$prefix/fpc.cfg"

actual=$(fpc -iW)
platform="$(fpc -iTP)-$(fpc -iTO)"
echo "Free Pascal $actual ($platform)"
test "$actual" = "$version"
test "$platform" = "$target"
echo "$prefix/bin" >> "$GITHUB_PATH"
echo "PPC_CONFIG_PATH=$prefix" >> "$GITHUB_ENV"
