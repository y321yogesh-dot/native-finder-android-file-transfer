#!/bin/zsh
# check-go-fuse-drift.sh — fail if the two copies of go-fuse disagree.
#
# The build uses the vendored copy under src/go-mtpfs/vendor (go build
# -mod=vendor), while third_party/go-fuse is the source of the `replace`
# directive in go.mod and what `-mod=mod`/gopls compile. Both must carry the
# same patches. Go's vendoring legitimately *prunes* packages and test files,
# so the vendored set is treated as the reference: every non-test .go file it
# contains must be byte-identical to third_party/go-fuse.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
third="$REPO/third_party/go-fuse"
vend="$REPO/src/go-mtpfs/vendor/github.com/hanwen/go-fuse/v3"

if [ ! -d "$third" ] || [ ! -d "$vend" ]; then
	echo "drift: expected both $third and $vend" >&2
	exit 1
fi

rc=0
while IFS= read -r rel; do
	if [ ! -f "$third/$rel" ]; then
		echo "drift: $rel is vendored but missing from third_party/go-fuse" >&2
		rc=1
	elif ! cmp -s "$vend/$rel" "$third/$rel"; then
		echo "drift: $rel differs between the two go-fuse copies:" >&2
		diff -u "$third/$rel" "$vend/$rel" >&2 || true
		rc=1
	fi
done < <(cd "$vend" && find . -name '*.go' ! -name '*_test.go' | sed 's|^\./||')

# An explicit assertion that the quiet patch itself is present in both copies.
for f in "$third/fskit/fskit_darwin.go" "$vend/fskit/fskit_darwin.go"; do
	if ! grep -q 'optsStr, false)' "$f"; then
		echo "drift: $f is missing the FSKit quiet patch" >&2
		rc=1
	fi
done

if (( rc == 0 )); then
	echo "go-fuse copies agree (v3.0.0-rc1 + quiet patch)"
fi
exit $rc
