#!/bin/sh
# Installs MitmTroll through Homebrew from this working tree, uncommitted changes included.
#
#   scripts/brew-local.sh           install or reinstall; restarts the service if it's running
#   scripts/brew-local.sh --remove  uninstall and remove the local tap
#
# It runs Formula/mitmtroll.rb from a local tap, with the source pointing at a tarball of
# the working tree instead of GitHub. Use it to test packaging changes, or to install on a
# Mac that can't reach the GitHub repo.
set -eu
cd "$(dirname "$0")/.."

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_FROM_API=1
formula=local/mitmtroll/mitmtroll
tap=$(brew --repository)/Library/Taps/local/homebrew-mitmtroll

if [ "${1:-}" = --remove ]; then
  brew services stop "$formula" 2>/dev/null || true
  brew uninstall "$formula" 2>/dev/null || true
  brew untrust --formula "$formula" >/dev/null 2>&1 || true
  rm -rf "$tap"
  rmdir "$(dirname "$tap")" 2>/dev/null || true
  exit
fi

# Source tarball of all tracked and untracked, non-ignored files.
work=.build/brew-local
rm -rf "$work"
mkdir -p "$work/mitmtroll"
git ls-files -co --exclude-standard -z | tar --null -T - -cf - | tar -xf - -C "$work/mitmtroll"
tar -czf "$work/mitmtroll.tar.gz" -C "$work" mitmtroll
rm -rf "$work/mitmtroll"
sha256=$(shasum -a 256 "$work/mitmtroll.tar.gz" | cut -d' ' -f1)

# A plain directory is enough for a tap; `brew tap-new` would turn on developer mode.
# The formula's own url and sha256 (two spaces deep, unlike the resources') and its head
# give way to the local tarball.
mkdir -p "$tap/Formula"
sed -e '/^  url /d' -e '/^  sha256 /d' -e "s|^  head .*|  url \"file://$PWD/$work/mitmtroll.tar.gz\"\\
  sha256 \"$sha256\"\\
  version \"local\"|" Formula/mitmtroll.rb > "$tap/Formula/mitmtroll.rb"

# Homebrew only loads formulae from other taps once they're trusted. Older versions don't
# have `brew trust` and don't need it.
brew trust --formula "$formula" >/dev/null 2>&1 || true

if brew list "$formula" >/dev/null 2>&1; then
  brew reinstall "$formula"
else
  brew install "$formula"
fi

if brew services info "$formula" 2>/dev/null | grep -q "Running: true"; then
  brew services restart "$formula"
fi
