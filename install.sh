#!/usr/bin/env bash
# 安装 dgpu-toggle（需要 root）
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
	echo "请用 root 运行：sudo $0" >&2
	exit 1
fi

SRC=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
VERSION=$(cat "$SRC/VERSION" 2>/dev/null || echo unknown)
UUID="dgpu-toggle@local"
WITH_EXTENSION=1
WITH_BACKUP=1

for arg in "$@"; do
	case "$arg" in
		--no-extension) WITH_EXTENSION=0 ;;
		--no-backup) WITH_BACKUP=0 ;;
		-h | --help)
			cat <<EOF
用法: sudo $0 [--no-extension] [--no-backup]

  --no-extension  只安装系统部分，不复制 GNOME 扩展
  --no-backup     跳过安装前备份
EOF
			exit 0
			;;
		*)
			echo "未知参数: $arg" >&2
			exit 1
			;;
	esac
done

if [ "$WITH_BACKUP" -eq 1 ]; then
	"$SRC/backup.sh"
fi

install -m 0755 "$SRC/dgpu-ctl" /usr/local/bin/dgpu-ctl
install -d -m 0755 /var/lib/dgpu-ctl
install -m 0644 "$SRC/system/dgpu-state.service" /etc/systemd/system/dgpu-state.service
install -m 0644 "$SRC/system/99-dgpu-lock.rules" /etc/udev/rules.d/99-dgpu-lock.rules
install -m 0644 "$SRC/system/49-dgpu-ctl.rules" /etc/polkit-1/rules.d/49-dgpu-ctl.rules

systemctl daemon-reload
udevadm control --reload-rules
systemctl enable dgpu-state.service >/dev/null

/usr/local/bin/dgpu-ctl baseline

if [ "$WITH_EXTENSION" -eq 1 ]; then
	TARGET_USER=${SUDO_USER:-}
	if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
		if [ -n "${PKEXEC_UID:-}" ]; then
			TARGET_USER=$(id -un "$PKEXEC_UID" 2>/dev/null || true)
		fi
	fi

	if [ -n "$TARGET_USER" ]; then
		HOME_DIR=$(getent passwd "$TARGET_USER" | cut -d: -f6)
		GROUP=$(id -gn "$TARGET_USER" 2>/dev/null || echo "$TARGET_USER")
		EXT_DIR="$HOME_DIR/.local/share/gnome-shell/extensions/$UUID"

		install -d -m 0755 -o "$TARGET_USER" -g "$GROUP" "$EXT_DIR"
		install -m 0644 -o "$TARGET_USER" -g "$GROUP" \
			"$SRC/extension/metadata.json" \
			"$SRC/extension/extension.js" \
			"$SRC/extension/stylesheet.css" \
			"$EXT_DIR/"
		echo "扩展已安装到: $EXT_DIR"
	else
		echo "警告: 无法确定目标用户，跳过 GNOME 扩展" >&2
	fi
fi

echo
echo "安装完成 (v$VERSION)。"
echo "1. 注销并重新登录一次（GNOME Shell 只在登录时扫描扩展）。"
echo "2. 登录后如未自动启用，执行：gnome-extensions enable $UUID"
echo "3. 检查状态：dgpu-ctl status"
echo "4. 关闭独显：sudo dgpu-ctl off（有占用时会拒绝，可加 --force）"
