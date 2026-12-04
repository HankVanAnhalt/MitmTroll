#!/bin/sh
# Releases a version: tags main, pushes the tag and points the Homebrew formula at it.
# Only a commit that passed CI can be released.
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
command -v jq > /dev/null || fail "Needs jq, which comes with macOS 15 and later, to read the CI result."
[ "$(git branch --show-current)" = main ] || fail "Not on main."
[ -z "$(git status --porcelain)" ] || fail "There are uncommitted changes."
scripts/check-mitmproxy-pin.sh >/dev/null || fail "The scripts and the formula pin different mitmproxy releases. See scripts/check-mitmproxy-pin.sh."
git fetch --quiet origin main --tags

# A run that committed the formula but couldn't push it: push it now.
if [ "$(git log -1 --format=%s)" = "formula: $version" ] &&
   [ "$(git rev-parse HEAD~1)" = "$(git rev-parse origin/main)" ] &&
   [ "$(git rev-parse -q --verify "refs/tags/$tag^{commit}")" = "$(git rev-parse HEAD~1)" ]; then
  git push --quiet origin "$tag" main
  echo "Released $tag."
  echo "Write the release notes: https://github.com/$repo/releases/new?tag=$tag"
  exit 0
fi

[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "main differs from origin/main. Pull or push first."

# The next `brew upgrade` installs the tag right away, so only release a commit that passed CI.
# Not in a pipe: there, a failed download would look like a commit without a CI run.
runs=$(curl -fsS "https://api.github.com/repos/$repo/actions/workflows/ci.yml/runs?head_sha=$(git rev-parse HEAD)&per_page=1") ||
  fail "Couldn't ask GitHub for the CI result. Run the script again."
ci=$(printf '%s' "$runs" | jq -r '.workflow_runs[0] // empty | "\(.status) \(.conclusion)"') ||
  fail "Couldn't read GitHub's answer about CI."
[ "$ci" = "completed success" ] || fail "CI hasn't passed on this commit (${ci:-no run}): https://github.com/$repo/actions"

if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
  # Only a tag on the current commit can be a release this script started and didn't finish.
  [ "$(git rev-parse "$tag^{commit}")" = "$(git rev-parse HEAD)" ] || fail "$tag exists already."
else
  git tag -a "$tag" -m "MitmTroll $version"
fi
git push --quiet origin "$tag"

# GitHub builds this archive on request. Its checksum stays the same for a tag. Downloaded
# to a file first: in a pipe, a failed or cut-off download would give the checksum of
# whatever arrived, and every install would fail on it.
url=https://github.com/$repo/archive/refs/tags/$tag.tar.gz
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
curl -fsSL --retry 3 -o "$archive" "$url" || fail "Couldn't download $url. Run the script again."
tar -tzf "$archive" >/dev/null 2>&1 || fail "The download of $url isn't a complete archive. Run the script again."
sha256=$(shasum -a 256 "$archive" | cut -d' ' -f1)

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
