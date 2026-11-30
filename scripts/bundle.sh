#!/bin/sh
# Builds MitmTroll.app with the official mitmproxy release embedded as an archive.
#
#   scripts/bundle.sh [--output DIR] [--version VERSION] [--mitmproxy-archive PATH]
#
# The archive stays packed inside the app and is unpacked on first launch (see
# MitmproxyRuntime.swift). That keeps mitmproxy's notarized signature out of reach of
# tools that rewrite binaries in place, such as Homebrew's install steps.
#
# Without --mitmproxy-archive, the release pinned in mitmproxy-archive.sh is downloaded once
# into .build/vendor. The Homebrew formula passes its own download of the same file.
set -eu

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
  archive=$(scripts/mitmproxy-archive.sh)
fi

swift build -c release --disable-sandbox --product MitmTroll
bin=$(swift build -c release --disable-sandbox --show-bin-path)

app=$output/MitmTroll.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/MitmTroll" "$app/Contents/MacOS/MitmTroll"
sed "s/__VERSION__/$version/" Support/Info.plist > "$app/Contents/Info.plist"
cp -R Support/Addons "$app/Contents/Resources/Addons"
cp -R Support/Internal "$app/Contents/Resources/Internal"
# The file name identifies the mitmproxy release at runtime. Homebrew's cached download is
# named "<hash>--mitmproxy-…", so drop everything up to the last "--".
cp "$archive" "$app/Contents/Resources/$(basename "$archive" | sed 's/^.*--//')"
codesign --force --sign - "$app"

echo "$app"
