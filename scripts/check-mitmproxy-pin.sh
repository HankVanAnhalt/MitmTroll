#!/bin/sh
# Checks that scripts/mitmproxy-archive.sh and Formula/mitmtroll.rb pin the same mitmproxy
# release, with the same checksums. Run by CI and release.sh.
#
#   scripts/check-mitmproxy-pin.sh
set -eu
cd "$(dirname "$0")/.."

script=scripts/mitmproxy-archive.sh
formula=Formula/mitmtroll.rb

value() { sed -n "s/^$1=//p" "$script"; }
version=$(value MITMPROXY_VERSION)
arm64=$(value MITMPROXY_SHA256_ARM64)
x86_64=$(value MITMPROXY_SHA256_X86_64)

# The sha256 line that follows a resource url ending in the given file name.
formula_sha256() {
  awk -v file="$1" '
    index($0, "url ") && index($0, file "\"") { found = 1; next }
    found && /sha256/ { gsub(/.*sha256 "|".*/, ""); print; exit }
  ' "$formula"
}

failures=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok    $1"
  else
    echo "FAIL  $1: $script has '$2', $formula has '$3'"
    failures=$((failures + 1))
  fi
}

for arch in arm64 x86_64; do
  file=mitmproxy-$version-macos-$arch.tar.gz
  expected=$arm64; [ "$arch" = x86_64 ] && expected=$x86_64
  if grep -q "downloads.mitmproxy.org/$version/$file\"" "$formula"; then
    echo "ok    $arch: $formula downloads $version"
  else
    echo "FAIL  $arch: $formula doesn't download $file"
    failures=$((failures + 1))
  fi
  check "$arch checksum" "$expected" "$(formula_sha256 "$file")"
done

[ "$failures" -eq 0 ]
