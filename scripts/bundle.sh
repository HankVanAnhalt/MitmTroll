#!/bin/sh
# Builds MitmTroll.app with the official mitmproxy release embedded as an archive.
#
#   scripts/bundle.sh [--output DIR] [--version VERSION] [--mitmproxy-archive PATH]
#
# The archive stays packed inside the app and is unpacked on first launch (see
# MitmproxyRuntime.swift). That keeps mitmproxy's notarized signature out of reach of
# tools that rewrite binaries in place, such as Homebrew's install steps.
#
# Without --mitmproxy-archive, the release pinned below is downloaded once into
# .build/vendor. The Homebrew formula passes its own download of the same file.
set -eu

# Keep in sync with Formula/mitmtroll.rb.
MITMPROXY_VERSION=12.3.1
MITMPROXY_SHA256_ARM64=9b7f7a8e3fd1b1544089c937c579ef1f0f503f0ea598c25bda9eab077c735b93
MITMPROXY_SHA256_X86_64=f4cf5e563e7068af297a27be97686f58917760d3c0dcc6a997ca83f6f5ffb3db

cd "$(dirname "$0")/.."

output=build
version=dev
archive=
while [ $# -gt 0 ]; do
  case "$1" in
    --output) output=$2; shift 2 ;;
    --version) version=$2; shift 2 ;;
    --mitmproxy-archive) archive=$2; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 64 ;;
  esac
done

if [ -z "$archive" ]; then
  arch=$(uname -m)
  case "$arch" in
    arm64) sha256=$MITMPROXY_SHA256_ARM64 ;;
    x86_64) sha256=$MITMPROXY_SHA256_X86_64 ;;
    *) echo "unsupported architecture: $arch" >&2; exit 1 ;;
  esac
  archive=.build/vendor/mitmproxy-$MITMPROXY_VERSION-macos-$arch.tar.gz
  if [ ! -f "$archive" ]; then
    mkdir -p .build/vendor
    curl -fsSL -o "$archive.part" \
      "https://downloads.mitmproxy.org/$MITMPROXY_VERSION/mitmproxy-$MITMPROXY_VERSION-macos-$arch.tar.gz"
    echo "$sha256  $archive.part" | shasum -a 256 -c - >/dev/null
    mv "$archive.part" "$archive"
  fi
fi

swift build -c release --disable-sandbox --product MitmTroll
bin=$(swift build -c release --disable-sandbox --show-bin-path)

app=$output/MitmTroll.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/MitmTroll" "$app/Contents/MacOS/MitmTroll"
sed "s/__VERSION__/$version/" Support/Info.plist > "$app/Contents/Info.plist"
cp -R Support/Addons "$app/Contents/Resources/Addons"
cp Support/SplitTunnel.py "$app/Contents/Resources/SplitTunnel.py"
# The file name identifies the mitmproxy release at runtime. Homebrew's cached download is
# named "<hash>--mitmproxy-…", so drop everything up to the last "--".
cp "$archive" "$app/Contents/Resources/$(basename "$archive" | sed 's/^.*--//')"
codesign --force --sign - "$app"

echo "$app"
