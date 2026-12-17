#!/usr/bin/env bash
# 卸载 dgpu-toggle：恢复节点权限、删除 helper/服务/规则/扩展（需要 root）
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
	echo "请用 root 运行：sudo $0" >&2
	exit 1
fi

SRC=$(cd "$(dirname "$0")" && pwd)
UUID="dgpu-toggle@suran-g.github.io"
DEST=$(cat /var/backups/dgpu-ctl/LATEST 2>/dev/null || true)

# 先恢复节点权限，再删 helper
if [ -x /usr/local/bin/dgpu-ctl ]; then
	/usr/local/bin/dgpu-ctl on || true
else
	for n in /dev/nvidia*; do
		if [ -d "$n" ]; then
			chmod 0755 "$n" 2>/dev/null || true
		elif [ -e "$n" ]; then
			chmod 0666 "$n" 2>/dev/null || true
		fi
	done
	for n in /dev/dri/card* /dev/dri/renderD*; do
		if [ -e "$n" ]; then
			chmod 0660 "$n" 2>/dev/null || true
		fi
	done
fi

systemctl disable --now dgpu-state.service 2>/dev/null || true
rm -f /etc/systemd/system/dgpu-state.service
rm -f /usr/lib/systemd/system-sleep/dgpu-sleep-hook
rm -f /etc/systemd/system-sleep/dgpu-sleep-hook
rm -f /etc/udev/rules.d/99-dgpu-lock.rules
rm -f /etc/polkit-1/rules.d/49-dgpu-ctl.rules
systemctl daemon-reload
udevadm control --reload-rules

rm -f /usr/local/bin/dgpu-ctl
rm -rf /var/lib/dgpu-ctl

TARGET_USER=${SUDO_USER:-}
if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
	if [ -n "${PKEXEC_UID:-}" ]; then
		TARGET_USER=$(id -un "$PKEXEC_UID" 2>/dev/null || true)
	fi
fi
if [ -n "$TARGET_USER" ]; then
	HOME_DIR=$(getent passwd "$TARGET_USER" | cut -d: -f6)
	if [ -n "$HOME_DIR" ] && [ -d "$HOME_DIR" ]; then
		EXT_ROOT="$HOME_DIR/.local/share/gnome-shell/extensions"
		for ext_uuid in "$UUID" "dgpu-toggle@local" "dgpu-toggle@suran.local"; do
			EXT_DIR="$EXT_ROOT/$ext_uuid"
			if [ -e "$EXT_DIR" ] || [ -L "$EXT_DIR" ]; then
				rm -rf -- "$EXT_DIR"
			fi
		done
	fi
fi

if [ -n "$DEST" ] && [ -d "$DEST" ] && [ -x "$DEST/restore-units.sh" ]; then
	"$DEST/restore-units.sh" || true
fi

udevadm trigger --subsystem-match=drm 2>/dev/null || true

echo "已卸载。备份保留在: ${DEST:-<无>}"
echo "如扩展仍在列表中，注销重登一次，或执行：gnome-extensions disable $UUID"
