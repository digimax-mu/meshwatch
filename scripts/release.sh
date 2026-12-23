#!/bin/bash
# Checks, builds, signs and publishes a release that installed copies update to. Usage: scripts/release.sh <version>
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/release.sh <version>}"
REPO="digimax-mu/meshwatch"; TAG="v$VERSION"; ZIP="build/MeshWatch-$VERSION.zip"; NOTES="build/notes-$VERSION.md"
die() { echo "release: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || die "commit your changes first"
git fetch --quiet origin
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || die "HEAD is not origin/main; push or pull first"
[ -z "$(git ls-remote --tags origin "refs/tags/$TAG")" ] || die "$TAG already exists"
[ "$(gh repo view "$REPO" --json visibility --jq .visibility)" = "PUBLIC" ] || die "$REPO is private, so installed copies could not download the update"
KEY="$(sed -n 's/.*static let releaseKey = "\(.*\)".*/\1/p' Sources/MeshWatch/Updates.swift)"
[ -n "$KEY" ] || die "Updates.releaseKey is empty; see Updates in README.md"
mkdir -p build
awk -v want="$VERSION" '/^## / { if (found) exit; if ($2 "" == want "") found = 1; next } found' CHANGELOG.md > "$NOTES"
[ -n "$(tr -d '[:space:]' < "$NOTES")" ] || die "CHANGELOG.md has nothing for $VERSION"

swift build
swift run meshcheck || die "the checks failed"
scripts/make-app.sh "$VERSION"
swift build --package-path .build/checkouts/update-kit --scratch-path .build/update-tools
TOOLS="$(swift build --package-path .build/checkouts/update-kit --scratch-path .build/update-tools --show-bin-path)"
URL="https://github.com/$REPO/releases/download/$TAG/MeshWatch-$VERSION.zip"
"$TOOLS/update-sign" "$ZIP" --app mu.digimax.meshwatch --version "$VERSION" --url "$URL" --notes-file "$NOTES" --minimum-system 14.0 > build/meshwatch.json
"$TOOLS/update-verify" "$ZIP" --feed build/meshwatch.json --key "$KEY" || die "the signature does not match the key built into the app"
(cd build && shasum -a 256 "MeshWatch-$VERSION.zip" > SHA256SUMS)
git tag -a "$TAG" -m "MeshWatch $VERSION"
git push origin "refs/tags/$TAG"
gh release create "$TAG" --repo "$REPO" --verify-tag --title "MeshWatch $VERSION" --notes-file "$NOTES" "$ZIP" build/meshwatch.json build/SHA256SUMS
