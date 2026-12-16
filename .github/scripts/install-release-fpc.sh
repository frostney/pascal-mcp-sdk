#!/usr/bin/env bash
# Pin both Linux x64 releases. On Intel macOS, use the binary instead
# of Homebrew's failing source bootstrap (issue #152).
set -euo pipefail

version=${1:?expected the FPC release}
case "$(uname -s):$version" in
  Linux:3.2.2)
    target=x86_64-linux
    digest=5adac308a5534b6a76446d8311fc340747cbb7edeaacfe6b651493ff3fe31e83 ;;
  Linux:3.2.4)
    target=x86_64-linux
    digest=7f46704ed33f53e087a3ed8dcbfeb62281059b6c17fdee385cbd39b0dc8fae3e ;;
  Darwin:3.2.2)
    target=x86_64-darwin
    digest=b3220cf4cda9a69ff804a61365a1d8cde255520c262ff8e1c02f5c22e6d1b09c ;;
  *) echo "Unsupported FPC release: $version on $(uname -s)" >&2; exit 1 ;;
esac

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
if [ "$target" = x86_64-darwin ]; then
  sdk=$(xcrun --sdk macosx --show-sdk-path)
  test -d "$sdk"
  echo "-XR$sdk" >> "$prefix/fpc.cfg"
fi

# -iV also reports 3.2.4 for a release candidate. Check the full version.
actual=$(fpc -iW)
platform="$(fpc -iTP)-$(fpc -iTO)"
echo "Free Pascal $actual ($platform)"
if [[ "$actual" != "$version" || "$platform" != "$target" ]]; then
  echo "Expected FPC $version final ($target)" >&2
  exit 1
fi
echo "$prefix/bin" >> "$GITHUB_PATH"
echo "PPC_CONFIG_PATH=$prefix" >> "$GITHUB_ENV"
