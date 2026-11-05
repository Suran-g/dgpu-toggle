#!/usr/bin/env bash
# 构建发布包：dist/dgpu-toggle-<version>.tar.gz / .zip / SHA256SUMS
set -euo pipefail

SRC=$(cd "$(dirname "$0")" && pwd)
NAME="dgpu-toggle"
VERSION=$(cat "$SRC/VERSION")
OUT="$SRC/dist"
STAGE="$OUT/$NAME-$VERSION"

rm -rf "$STAGE"
mkdir -p "$STAGE"

cp -a \
	"$SRC/README.md" \
	"$SRC/LICENSE" \
	"$SRC/CHANGELOG.md" \
	"$SRC/VERSION" \
	"$SRC/install.sh" \
	"$SRC/uninstall.sh" \
	"$SRC/backup.sh" \
	"$SRC/dgpu-ctl" \
	"$SRC/system" \
	"$SRC/extension" \
	"$SRC/docs" \
	"$STAGE/"

chmod +x "$STAGE/install.sh" "$STAGE/uninstall.sh" "$STAGE/backup.sh" "$STAGE/dgpu-ctl"
chmod 0644 "$STAGE/README.md" "$STAGE/LICENSE" "$STAGE/CHANGELOG.md" "$STAGE/VERSION"
find "$STAGE/system" "$STAGE/extension" "$STAGE/docs" -type f -exec chmod 0644 {} +

rm -f "$OUT/$NAME-$VERSION.tar.gz" "$OUT/$NAME-$VERSION.zip"
tar -C "$OUT" -czf "$OUT/$NAME-$VERSION.tar.gz" "$NAME-$VERSION"

if command -v zip >/dev/null 2>&1; then
	(cd "$OUT" && zip -qr "$NAME-$VERSION.zip" "$NAME-$VERSION")
else
	(cd "$OUT" && python3 -m zipfile -c "$NAME-$VERSION.zip" "$NAME-$VERSION")
fi

(cd "$OUT" && sha256sum "$NAME-$VERSION.tar.gz" "$NAME-$VERSION.zip" >SHA256SUMS)

echo "构建完成："
ls -lh "$OUT/$NAME-$VERSION.tar.gz" "$OUT/$NAME-$VERSION.zip" "$OUT/SHA256SUMS"
