#!/usr/bin/env bash
# 安装前定向备份，供 uninstall.sh 恢复（需要 root）
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
	echo "请用 root 运行：sudo $0" >&2
	exit 1
fi

SRC=$(cd "$(dirname "$0")" && pwd)
TS=$(date +%Y%m%d-%H%M%S)
DEST="/var/backups/dgpu-ctl/$TS"
mkdir -p "$DEST"

PCI=$("$SRC/dgpu-ctl" pci 2>/dev/null || true)
if [ -z "$PCI" ]; then
	PCI=$(lspci -D 2>/dev/null | awk '/NVIDIA/ {print $1; exit}')
fi

{
	echo "== date =="
	date -Is
	echo
	echo "== units =="
	for u in nvidia-persistenced nvidia-powerd; do
		echo "$u: $(systemctl show "$u" -p UnitFileState --value 2>/dev/null) / $(systemctl show "$u" -p ActiveState --value 2>/dev/null)"
	done
	echo
	echo "== nodes =="
	for n in /dev/nvidia* /dev/dri/card* /dev/dri/renderD*; do
		if [ -e "$n" ]; then
			stat -c '%a %U:%G %n' "$n"
		fi
	done 2>&1 || true
	echo
	echo "== acl =="
	for n in /dev/dri/card* /dev/dri/renderD*; do
		if [ -e "$n" ]; then
			getfacl -p "$n"
		fi
	done 2>&1 || true
	echo
	echo "== nvidia power proc =="
	[ -n "$PCI" ] && cat "/proc/driver/nvidia/gpus/$PCI/power" 2>&1 || true
	echo
	echo "== pci power_state =="
	[ -n "$PCI" ] && cat "/sys/bus/pci/devices/$PCI/power_state" 2>&1 || true
	echo
	echo "== nvidia packages =="
	dpkg -l 2>/dev/null | grep -i nvidia || true
	echo
	echo "== existing helper =="
	ls -l /usr/local/bin/dgpu-ctl 2>&1 || true
} >"$DEST/state.txt" 2>&1

{
	echo '#!/bin/sh'
	for u in nvidia-persistenced nvidia-powerd; do
		en=$(systemctl show "$u" -p UnitFileState --value 2>/dev/null || true)
		case "$en" in
			masked) echo "systemctl mask $u 2>/dev/null || true" ;;
			enabled) echo "systemctl enable $u 2>/dev/null || true" ;;
			disabled) echo "systemctl disable $u 2>/dev/null || true" ;;
		esac
	done
} >"$DEST/restore-units.sh"
chmod +x "$DEST/restore-units.sh"

echo "$DEST" >/var/backups/dgpu-ctl/LATEST
echo "备份完成: $DEST"
