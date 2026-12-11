#!/bin/zsh
# ci.sh — the pre-commit / pre-install gate.
#
# One command that builds and checks everything this repo ships:
#   * go vet + go test on the Go sources (unit tests only; tests that need a
#     phone are behind the `mtpdevice` build tag)
#   * clang -Wall -Wextra syntax check of the watcher shim
#   * zsh -n on every script
#   * plutil -lint on the plist templates
#   * shasum -c on vendor/SHA256SUMS
#   * the go-fuse drift check
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

fail=0
step() { print "==> $*"; }
run() {
	"$@" || {
		print -u2 "    ^ failed: $*"
		fail=1
	}
}

step "go vet"
run zsh -c 'cd src/go-mtpfs && go vet -mod=vendor ./...'

step "go test (unit)"
run zsh -c 'cd src/go-mtpfs && go test -mod=vendor ./...'

step "clang -Wall (watcher)"
run clang -fblocks -Wall -Wextra -Wno-unused-command-line-argument -O2 -fsyntax-only \
	-framework IOKit -framework CoreFoundation src/android-mtp-watch.c

step "zsh -n (scripts)"
for f in install.sh uninstall.sh scripts/*(.); do
	run zsh -n "$f"
done

step "plutil -lint (plists)"
for f in launchd/*.plist.in; do
	run plutil -lint "$f"
done

step "vendor checksums"
run zsh -c 'cd vendor && shasum -a 256 -c SHA256SUMS'

step "go-fuse drift"
run scripts/check-go-fuse-drift.sh

if (( fail )); then
	print -u2 "ci: FAILED"
	exit 1
fi
print "ci: all checks passed"
