#!/bin/sh
# Prints the path of the pinned mitmproxy release for this Mac, downloading and checking it
# into .build/vendor the first time.
#
#   scripts/mitmproxy-archive.sh
#
# Used by bundle.sh and test-addons.sh. The Homebrew formula pins the same release itself;
# scripts/check-mitmproxy-pin.sh makes sure the two agree.
set -eu

# Keep in sync with Formula/mitmtroll.rb.
MITMPROXY_VERSION=12.3.1
MITMPROXY_SHA256_ARM64=9b7f7a8e3fd1b1544089c937c579ef1f0f503f0ea598c25bda9eab077c735b93
MITMPROXY_SHA256_X86_64=f4cf5e563e7068af297a27be97686f58917760d3c0dcc6a997ca83f6f5ffb3db

cd "$(dirname "$0")/.."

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
echo "$archive"
