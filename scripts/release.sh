#!/usr/bin/env bash
#
# Build and publish a GitHub release. Intended for unattended use on a build
# host that has `gh` logged in (or GH_TOKEN in the environment).
#
#   ./scripts/release.sh v7.4.0-rc5-hinas-2
#
set -euo pipefail

TAG="${1:?usage: release.sh <tag>   e.g. v7.4.0-rc5-hinas-2}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${WORK:-$HERE/build}"
OUT="$WORK/out"
REPO="${REPO:-pandabalckpink/mv100-mainline-kernel}"

msg() { printf '\033[1;32m==> %s\033[0m\n' "$*"; }

msg "building"
WORK="$WORK" "$HERE/scripts/build.sh"

[ -s "$OUT/uImage" ] || { echo "no image produced" >&2; exit 1; }
SIZE=$(stat -c %s "$OUT/uImage")
[ "$SIZE" -le 20971520 ] || { echo "image too big for p6: $SIZE" >&2; exit 1; }

# Assets are named to match what users expect to download.
ASSETS="$OUT/assets"
rm -rf "$ASSETS"; mkdir -p "$ASSETS"
cp "$OUT/uImage" "$ASSETS/uImage-7.4.0-rc5-hinas"
cp "$OUT/modules-7.4.0-rc5.tar.gz" "$ASSETS/modules-7.4.0-rc5.tar.gz"
cp "$HERE/config/config-7.4.0-rc5-hinas" "$ASSETS/config-7.4.0-rc5-hinas"
(cd "$ASSETS" && sha256sum uImage-7.4.0-rc5-hinas modules-7.4.0-rc5.tar.gz \
	config-7.4.0-rc5-hinas > sha256sums.txt)

msg "publishing $TAG to $REPO"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
	gh release upload "$TAG" "$ASSETS"/* --repo "$REPO" --clobber
else
	gh release create "$TAG" --repo "$REPO" \
		--title "Linux 7.4.0-rc5 for Hi3798MV100 (HiNas)" \
		--notes "Built by scripts/release.sh from $(git -C "$HERE" rev-parse --short HEAD)." \
		"$ASSETS"/*
fi

msg "done: https://github.com/$REPO/releases/tag/$TAG"
