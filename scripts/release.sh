#!/bin/sh
# Releases a version: tags main, pushes the tag and points the Homebrew formula at it.
#
#   scripts/release.sh 0.1.0
#
# The formula can only name the tag's archive and checksum once the tag exists, so they're
# committed right after it. Running the script again after a failure picks up from there.
# Afterwards, write the release notes on GitHub (the script prints the link).
set -eu
cd "$(dirname "$0")/.."

version=${1:?usage: scripts/release.sh VERSION, e.g. 0.1.0}
tag=v$version
repo=HankVanAnhalt/MitmTroll
formula=Formula/mitmtroll.rb

fail() { echo "$*" >&2; exit 1; }

echo "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || fail "The version must look like 1.2.3."
[ "$(git branch --show-current)" = main ] || fail "Not on main."
[ -z "$(git status --porcelain)" ] || fail "There are uncommitted changes."
scripts/check-mitmproxy-pin.sh >/dev/null || fail "The scripts and the formula pin different mitmproxy releases. See scripts/check-mitmproxy-pin.sh."
git fetch --quiet origin main --tags
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "main differs from origin/main. Pull or push first."

if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
  # Only a tag on the current commit can be a release this script started and didn't finish.
  [ "$(git rev-parse "$tag^{commit}")" = "$(git rev-parse HEAD)" ] || fail "$tag exists already."
else
  git tag -a "$tag" -m "MitmTroll $version"
fi
git push --quiet origin "$tag"

# GitHub builds this archive on request. Its checksum stays the same for a tag.
url=https://github.com/$repo/archive/refs/tags/$tag.tar.gz
sha256=$(curl -fsSL "$url" | shasum -a 256 | cut -d' ' -f1)

# Replace the formula's own url and sha256 (two spaces deep, unlike the resources'), or add
# them above `license` on the first release, where Homebrew expects them.
awk -v url="$url" -v sha256="$sha256" '
  /^  url / || /^  sha256 / { next }
  /^  license / { print "  url \"" url "\""; print "  sha256 \"" sha256 "\"" }
  { print }
' "$formula" > "$formula.tmp"
mv "$formula.tmp" "$formula"

git add "$formula"
git commit --quiet -m "formula: $version"
git push --quiet origin main

echo "Released $tag."
echo "Write the release notes: https://github.com/$repo/releases/new?tag=$tag"
