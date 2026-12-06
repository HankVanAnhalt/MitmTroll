#!/bin/sh
# Prints the path of the mitmproxy release that Formula/mitmtroll.rb pins, for this Mac or
# the given architecture, downloading and checking it into .build/vendor the first time.
#
#   scripts/mitmproxy-archive.sh [arm64|x86_64]
#
# Used by bundle.sh and test-addons.sh. To update mitmproxy, change the formula.
set -eu
cd "$(dirname "$0")/.."

arch=${1:-$(uname -m)}
case "$arch" in
  arm64 | x86_64) ;;
  *) echo "unsupported architecture: $arch" >&2; exit 1 ;;
esac

# The formula's resource url for this architecture and the sha256 that follows it.
read -r url sha256 <<EOF
$(awk -v file="-macos-$arch.tar.gz\"" '
  index($0, "url ") && index($0, file) { gsub(/.*url "|".*/, ""); url = $0; next }
  url && /sha256/ { gsub(/.*sha256 "|".*/, ""); print url, $0; exit }
' Formula/mitmtroll.rb)
EOF
[ -n "${sha256:-}" ] || { echo "Formula/mitmtroll.rb has no mitmproxy for $arch" >&2; exit 1; }

archive=.build/vendor/$(basename "$url")
if [ ! -f "$archive" ]; then
  mkdir -p .build/vendor
  curl -fsSL -o "$archive.part" "$url"
  echo "$sha256  $archive.part" | shasum -a 256 -c - >/dev/null
  mv "$archive.part" "$archive"
fi
echo "$archive"
