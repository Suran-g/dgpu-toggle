#!/usr/bin/env bash
# 构建发布产物：
#   dist/dgpu-toggle-<version>.tar.gz / .zip                完整仓库发布包（GitHub Release 用，不是 EGO 扩展包）
#   dist/<uuid>.shell-extension.zip                         EGO 兼容扩展包（上传 extensions.gnome.org 用）
#   dist/SHA256SUMS                                         以上三个包的校验和
# 依赖：bash、tar、python3（读取 metadata.json 与生成 zip）、gettext 的 msgfmt（编译翻译）
set -euo pipefail

SRC=$(cd "$(dirname "$0")" && pwd)
NAME="dgpu-toggle"
OUT="$SRC/dist"
META="$SRC/extension/metadata.json"

die() {
	echo "错误: $*" >&2
	exit 1
}

for cmd in tar python3; do
	command -v "$cmd" >/dev/null 2>&1 || die "缺少必需工具: $cmd（python3 用于读取 metadata.json 与生成 zip，请先安装）"
done
if ! command -v msgfmt >/dev/null 2>&1; then
	die "缺少 gettext 的 msgfmt，无法编译扩展翻译。请先安装 gettext 后重试（例如：sudo apt-get install -y gettext）。"
fi

[ -f "$SRC/VERSION" ] || die "缺少 VERSION 文件"
VERSION=$(tr -d '[:space:]' <"$SRC/VERSION")
[ -n "$VERSION" ] || die "VERSION 文件为空"

META_INFO=$(python3 - "$META" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        meta = json.load(fh)
except Exception as exc:
    sys.exit(f"无法解析 {sys.argv[1]}: {exc}")

for key in ("uuid", "gettext-domain", "version-name"):
    value = meta.get(key)
    if not isinstance(value, str) or not value:
        sys.exit(f"metadata.json 缺少必填字段: {key}")
    print(value)
PY
) || die "无法解析 extension/metadata.json（需要合法 JSON 与 uuid/gettext-domain/version-name）"

mapfile -t meta_lines <<<"$META_INFO"
[ "${#meta_lines[@]}" -eq 3 ] || die "无法解析 extension/metadata.json 的 uuid/gettext-domain/version-name"
UUID=${meta_lines[0]}
DOMAIN=${meta_lines[1]}
META_VERSION=${meta_lines[2]}

[ "$DOMAIN" = "$UUID" ] || die "metadata.json 的 gettext-domain ($DOMAIN) 必须等于 uuid ($UUID)"
[[ "$UUID" =~ ^[A-Za-z0-9._@-]+$ ]] || die "metadata.json 的 uuid 含非法字符: $UUID"
[ "$META_VERSION" = "$VERSION" ] || die "VERSION ($VERSION) 与 metadata.json 的 version-name ($META_VERSION) 不一致"

for required in \
	"$SRC/extension/extension.js" \
	"$SRC/extension/metadata.json" \
	"$SRC/extension/stylesheet.css" \
	"$SRC/LICENSE"; do
	[ -f "$required" ] || die "缺少 EGO 扩展包必需文件: ${required#"$SRC/"}"
done

shopt -s nullglob
po_files=("$SRC"/extension/po/*.po)
shopt -u nullglob
[ "${#po_files[@]}" -gt 0 ] || die "未找到翻译源文件: extension/po/*.po"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/dgpu-toggle-package.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

FULL_STAGE="$WORK/$NAME-$VERSION"
EGO_STAGE="$WORK/ego"
OUT_TMP="$WORK/out"
mkdir -p "$FULL_STAGE" "$EGO_STAGE" "$OUT_TMP"

# 1) 完整仓库发布包（保留用于 GitHub Release，不得上传到 EGO）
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
	"$FULL_STAGE/"

chmod +x "$FULL_STAGE/install.sh" "$FULL_STAGE/uninstall.sh" "$FULL_STAGE/backup.sh" "$FULL_STAGE/dgpu-ctl"
chmod 0644 "$FULL_STAGE/README.md" "$FULL_STAGE/LICENSE" "$FULL_STAGE/CHANGELOG.md" "$FULL_STAGE/VERSION"
find "$FULL_STAGE/system" "$FULL_STAGE/extension" "$FULL_STAGE/docs" -type f -exec chmod 0644 {} +

TARBALL="$OUT_TMP/$NAME-$VERSION.tar.gz"
FULL_ZIP="$OUT_TMP/$NAME-$VERSION.zip"
tar -C "$WORK" -czf "$TARBALL" "$NAME-$VERSION"
if command -v zip >/dev/null 2>&1; then
	(cd "$WORK" && zip -qr "$FULL_ZIP" "$NAME-$VERSION")
else
	(cd "$WORK" && python3 -m zipfile -c "$FULL_ZIP" "$NAME-$VERSION")
fi

# 2) EGO 兼容扩展包：根目录仅含扩展文件 + LICENSE + 编译后的 locale/<lang>/LC_MESSAGES/<domain>.mo
cp "$SRC/extension/extension.js" "$SRC/extension/metadata.json" "$SRC/extension/stylesheet.css" "$SRC/LICENSE" "$EGO_STAGE/"
chmod 0644 "$EGO_STAGE/extension.js" "$EGO_STAGE/metadata.json" "$EGO_STAGE/stylesheet.css" "$EGO_STAGE/LICENSE"

for po in "${po_files[@]}"; do
	lang=$(basename "$po" .po)
	[ -n "$lang" ] || die "无法从翻译文件名解析语言代码: $po"
	mkdir -p "$EGO_STAGE/locale/$lang/LC_MESSAGES"
	mo="$EGO_STAGE/locale/$lang/LC_MESSAGES/$DOMAIN.mo"
	if ! msgfmt --check --output-file="$mo" "$po"; then
		die "msgfmt 编译翻译失败: ${po#"$SRC/"}"
	fi
	chmod 0644 "$mo"
done

EGO_ZIP_NAME="$UUID.shell-extension.zip"
EGO_ZIP="$OUT_TMP/$EGO_ZIP_NAME"

python3 - "$EGO_STAGE" "$EGO_ZIP" "$DOMAIN" <<'PY'
import os
import sys
import zipfile

stage, out, domain = sys.argv[1:4]
required = {"extension.js", "metadata.json", "stylesheet.css", "LICENSE"}

entries = []
seen = set()
for root, dirs, files in os.walk(stage):
    dirs.sort()
    for name in sorted(files):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, stage).replace(os.sep, "/")
        if rel in seen:
            raise SystemExit(f"EGO 包存在重复条目: {rel}")
        seen.add(rel)
        if rel in required:
            entries.append((rel, full))
            continue
        parts = rel.split("/")
        if (
            len(parts) == 4
            and parts[0] == "locale"
            and parts[2] == "LC_MESSAGES"
            and parts[3] == f"{domain}.mo"
        ):
            entries.append((rel, full))
            continue
        raise SystemExit(f"EGO 包包含不允许的文件: {rel}")

missing = sorted(required - seen)
if missing:
    raise SystemExit(f"EGO 包缺少必需文件: {', '.join(missing)}")
if not any(rel.startswith("locale/") for rel in seen):
    raise SystemExit("EGO 包缺少编译后的翻译（locale/<lang>/LC_MESSAGES/<domain>.mo）")

entries.sort(key=lambda item: item[0])
if len(entries) != len({rel for rel, _ in entries}):
    raise SystemExit("EGO 包条目列表存在重复")

limit = 5 * 1024 * 1024
total = sum(os.path.getsize(full) for _, full in entries)
if total > limit:
    raise SystemExit(f"EGO 包未压缩大小超过 5MB 限制: {total} 字节")

with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for rel, full in entries:
        with open(full, "rb") as fh:
            data = fh.read()
        info = zipfile.ZipInfo(rel, date_time=(1980, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o100644 << 16
        zf.writestr(info, data)

with zipfile.ZipFile(out, "r") as zf:
    bad = zf.testzip()
    if bad is not None:
        raise SystemExit(f"EGO 包校验失败: {bad}")
    names = zf.namelist()
    if len(names) != len(set(names)):
        raise SystemExit("EGO 包存在重复条目")
PY

mkdir -p "$OUT"
rm -f "$OUT/$NAME-$VERSION.tar.gz" "$OUT/$NAME-$VERSION.zip" "$OUT/$EGO_ZIP_NAME" "$OUT/SHA256SUMS"
mv -f "$TARBALL" "$FULL_ZIP" "$EGO_ZIP" "$OUT/"
chmod 0644 "$OUT/$NAME-$VERSION.tar.gz" "$OUT/$NAME-$VERSION.zip" "$OUT/$EGO_ZIP_NAME"
(cd "$OUT" && sha256sum "$NAME-$VERSION.tar.gz" "$NAME-$VERSION.zip" "$EGO_ZIP_NAME" >SHA256SUMS)

echo "构建完成："
ls -lh "$OUT/$NAME-$VERSION.tar.gz" "$OUT/$NAME-$VERSION.zip" "$OUT/$EGO_ZIP_NAME" "$OUT/SHA256SUMS"
