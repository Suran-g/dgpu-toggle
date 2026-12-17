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
UUID="dgpu-toggle@suran-g.github.io"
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

TARGET_USER=${SUDO_USER:-}
if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
	if [ -n "${PKEXEC_UID:-}" ]; then
		TARGET_USER=$(id -un "$PKEXEC_UID" 2>/dev/null || true)
	fi
fi

# 判断指定用户是否有本机活动的登录会话（排除 SSH 等远程会话）
has_local_active_session() {
	local user="$1"
	local sessions session state remote type
	sessions=$(loginctl list-sessions --no-legend 2>/dev/null | awk -v u="$user" '$3 == u { print $1 }' || true)
	for session in $sessions; do
		state=$(loginctl show-session "$session" -p State --value 2>/dev/null || true)
		remote=$(loginctl show-session "$session" -p Remote --value 2>/dev/null || true)
		type=$(loginctl show-session "$session" -p Type --value 2>/dev/null || true)
		if [ "$state" = "active" ] && [ "$remote" = "no" ]; then
			case "$type" in
				wayland | x11 | tty) return 0 ;;
			esac
		fi
	done
	return 1
}

polkit_rule_journal_errors() {
	local since="$1"
	journalctl -b -u polkit.service --since "$since" --no-pager -o cat 2>/dev/null |
		grep -Ei '(error|syntax|fail).*49-dgpu-ctl\.rules|49-dgpu-ctl\.rules.*(error|syntax|fail)' || true
}

# 检查 polkit 规则能否编译并对目标用户的本机活动会话放行 pkexec
check_polkit_rule() {
	local target_user="$1"
	local since="$2"
	local errors probe_file probe_runner probe_pid probe_start probe_uid
	local i pk_out pk_rc pkexec_out pkexec_rc

	# 等 polkitd 监听到规则文件变化并重新加载
	sleep 1

	errors=$(polkit_rule_journal_errors "$since")
	if [ -n "$errors" ]; then
		echo "polkit 规则自检失败：polkitd 报告规则编译/加载错误：" >&2
		printf '%s\n' "$errors" >&2
		echo "请检查 /etc/polkit-1/rules.d/49-dgpu-ctl.rules，并查看：journalctl -u polkit.service -b --no-pager" >&2
		return 1
	fi

	if [ -z "$target_user" ] || ! id -u "$target_user" >/dev/null 2>&1; then
		echo "提示：无法确定安装用户，跳过 polkit 免密自检。"
		echo "      请在桌面会话中执行：pkexec /usr/local/bin/dgpu-ctl status"
		echo "      （应无需密码并输出独显状态）"
		return 0
	fi

	if ! has_local_active_session "$target_user"; then
		echo "提示：未检测到用户 $target_user 的活动本地会话，跳过 polkit 免密自检。"
		echo "      请以 $target_user 登录桌面会话后执行：pkexec /usr/local/bin/dgpu-ctl status"
		echo "      （应无需密码并输出独显状态）"
		return 0
	fi

	if [ -n "${SSH_CONNECTION:-}" ] || [ -n "${SSH_CLIENT:-}" ] || [ -n "${SSH_TTY:-}" ]; then
		echo "提示：当前是远程 SSH 会话，跳过本机活动会话的 pkexec 免密自检。"
		echo "      请在本地桌面会话中执行：pkexec /usr/local/bin/dgpu-ctl status"
		echo "      （应无需密码并输出独显状态）"
		return 0
	fi

	if ! command -v pkcheck >/dev/null 2>&1 || ! command -v runuser >/dev/null 2>&1; then
		echo "提示：缺少 pkcheck 或 runuser，无法自动验证 polkit 规则。"
		echo "      请在该用户的桌面会话中执行：pkexec /usr/local/bin/dgpu-ctl status"
		return 0
	fi

	probe_uid=$(id -u "$target_user")
	probe_file=$(mktemp)
	chown "$probe_uid" "$probe_file"
	runuser -u "$target_user" -- sh -c 'echo $$ > "$1"; exec sleep 30' sh "$probe_file" </dev/null >/dev/null 2>&1 &
	probe_runner=$!
	probe_pid=""
	i=0
	while [ "$i" -lt 30 ] && [ ! -s "$probe_file" ]; do
		sleep 0.1
		i=$((i + 1))
	done
	if [ -s "$probe_file" ]; then
		probe_pid=$(cat "$probe_file")
	fi
	if [ -z "$probe_pid" ]; then
		kill "$probe_runner" 2>/dev/null || true
		wait "$probe_runner" 2>/dev/null || true
		rm -f "$probe_file"
		echo "polkit 规则自检失败：无法以用户 $target_user 启动探活进程。" >&2
		return 1
	fi

	probe_start=$(sed 's/^.*) //' "/proc/$probe_pid/stat" 2>/dev/null | awk '{print $20}' || true)
	if [ -z "$probe_start" ]; then
		kill "$probe_pid" 2>/dev/null || true
		wait "$probe_runner" 2>/dev/null || true
		rm -f "$probe_file"
		echo "polkit 规则自检失败：无法读取探活进程状态。" >&2
		return 1
	fi

	# 不带 --allow-user-interaction 的 pkcheck 只查询规则结果，不会弹出密码框
	pk_rc=0
	pk_out=$(timeout --kill-after=2s 5s pkcheck \
		--action-id org.freedesktop.policykit.exec \
		--process "$probe_pid,$probe_start,$probe_uid" \
		--detail program /usr/local/bin/dgpu-ctl \
		</dev/null 2>&1) || pk_rc=$?
	kill "$probe_pid" 2>/dev/null || true
	wait "$probe_runner" 2>/dev/null || true
	rm -f "$probe_file"

	if [ "$pk_rc" -ne 0 ]; then
		if [ "$pk_rc" -eq 124 ] || [ "$pk_rc" -eq 137 ]; then
			echo "polkit 规则自检失败：polkit 授权检查超时（退出码 $pk_rc）。" >&2
		else
			echo "polkit 规则自检失败：用户 $target_user 未通过免密授权检查（pkcheck 退出码 $pk_rc）。" >&2
		fi
		if [ -n "$pk_out" ]; then
			printf '%s\n' "$pk_out" >&2
		fi
		echo "请检查 /etc/polkit-1/rules.d/49-dgpu-ctl.rules，并查看：journalctl -u polkit.service -b --no-pager" >&2
		return 1
	fi

	# 授权检查已通过，再实际用 pkexec 只读执行一次 status 验证端到端可用
	pkexec_rc=0
	pkexec_out=$(runuser -u "$target_user" -- timeout --kill-after=2s 8s \
		pkexec --disable-internal-agent /usr/local/bin/dgpu-ctl status \
		</dev/null 2>&1) || pkexec_rc=$?
	if [ "$pkexec_rc" -ne 0 ]; then
		if [ "$pkexec_rc" -eq 124 ] || [ "$pkexec_rc" -eq 137 ]; then
			echo "polkit 规则自检失败：pkexec /usr/local/bin/dgpu-ctl status 执行超时（退出码 $pkexec_rc）。" >&2
		else
			echo "polkit 规则自检失败：用户 $target_user 执行 pkexec /usr/local/bin/dgpu-ctl status 失败（退出码 $pkexec_rc）。" >&2
		fi
		if [ -n "$pkexec_out" ]; then
			printf '%s\n' "$pkexec_out" >&2
		fi
		echo "请检查 /etc/polkit-1/rules.d/49-dgpu-ctl.rules，并查看：journalctl -u polkit.service -b --no-pager" >&2
		return 1
	fi
	echo "polkit 规则自检通过：用户 $target_user 可通过 pkexec 免密执行 dgpu-ctl status。"
	return 0
}

if [ "$WITH_BACKUP" -eq 1 ]; then
	"$SRC/backup.sh"
fi

install -m 0755 "$SRC/dgpu-ctl" /usr/local/bin/dgpu-ctl
install -d -m 0755 /var/lib/dgpu-ctl
install -m 0644 "$SRC/system/dgpu-state.service" /etc/systemd/system/dgpu-state.service
install -m 0644 "$SRC/system/99-dgpu-lock.rules" /etc/udev/rules.d/99-dgpu-lock.rules
install -d -m 0755 /usr/lib/systemd/system-sleep
install -m 0755 "$SRC/system/dgpu-sleep-hook" /usr/lib/systemd/system-sleep/dgpu-sleep-hook
# 清理旧版本曾安装到 /etc/systemd/system-sleep 的钩子（systemd 259 只扫描 /usr/lib/systemd/system-sleep）
rm -f /etc/systemd/system-sleep/dgpu-sleep-hook
rmdir /etc/systemd/system-sleep 2>/dev/null || true
POLKIT_RULE_SINCE=$(date '+%Y-%m-%d %H:%M:%S.%N')
install -m 0644 "$SRC/system/49-dgpu-ctl.rules" /etc/polkit-1/rules.d/49-dgpu-ctl.rules

systemctl daemon-reload
udevadm control --reload-rules
systemctl enable dgpu-state.service >/dev/null

/usr/local/bin/dgpu-ctl baseline

HOME_DIR=""
if [ -n "$TARGET_USER" ]; then
	HOME_DIR=$(getent passwd "$TARGET_USER" | cut -d: -f6 || true)
fi

if [ -n "$HOME_DIR" ] && [ -d "$HOME_DIR" ]; then
	EXT_ROOT="$HOME_DIR/.local/share/gnome-shell/extensions"
	for legacy_uuid in dgpu-toggle@local dgpu-toggle@suran.local; do
		LEGACY_DIR="$EXT_ROOT/$legacy_uuid"
		if [ -e "$LEGACY_DIR" ] || [ -L "$LEGACY_DIR" ]; then
			rm -rf -- "$LEGACY_DIR"
			echo "已清理旧版扩展目录: $LEGACY_DIR"
		fi
	done
fi

if [ "$WITH_EXTENSION" -eq 1 ]; then
	if [ -n "$TARGET_USER" ] && [ -n "$HOME_DIR" ]; then
		GROUP=$(id -gn "$TARGET_USER" 2>/dev/null || echo "$TARGET_USER")
		EXT_DIR="$HOME_DIR/.local/share/gnome-shell/extensions/$UUID"

		install -d -m 0755 -o "$TARGET_USER" -g "$GROUP" "$EXT_DIR"
		install -m 0644 -o "$TARGET_USER" -g "$GROUP" \
			"$SRC/extension/metadata.json" \
			"$SRC/extension/extension.js" \
			"$SRC/extension/stylesheet.css" \
			"$EXT_DIR/"

		# 编译并部署扩展翻译（metadata.json 的 gettext-domain 等于 UUID）
		if command -v msgfmt >/dev/null 2>&1; then
			shopt -s nullglob
			po_files=("$SRC"/extension/po/*.po)
			shopt -u nullglob
			if [ "${#po_files[@]}" -eq 0 ]; then
				echo "警告: 未找到翻译源文件 extension/po/*.po，跳过翻译部署。" >&2
			else
				for po in "${po_files[@]}"; do
					lang=$(basename "$po" .po)
					if [ -z "$lang" ]; then
						echo "警告: 无法从翻译文件名解析语言代码: $po，已跳过。" >&2
						continue
					fi
					LOCALE_DIR="$EXT_DIR/locale/$lang/LC_MESSAGES"
					install -d -m 0755 -o "$TARGET_USER" -g "$GROUP" "$LOCALE_DIR"
					if msgfmt --check -o "$LOCALE_DIR/$UUID.mo" "$po"; then
						chown "$TARGET_USER:$GROUP" "$LOCALE_DIR/$UUID.mo" 2>/dev/null || true
						chmod 0644 "$LOCALE_DIR/$UUID.mo"
					else
						rm -f "$LOCALE_DIR/$UUID.mo"
						echo "警告: 编译翻译失败: $po，已跳过该语言（对应界面将回退英文）。" >&2
					fi
				done
				echo "扩展翻译已部署到: $EXT_DIR/locale"
			fi
		else
			echo "警告: 未找到 gettext 的 msgfmt，已跳过编译翻译部署；扩展将回退为英文界面。" >&2
			echo "      安装 gettext 后重新运行 sudo ./install.sh 可部署中文等翻译。" >&2
		fi

		echo "扩展已安装到: $EXT_DIR"
	else
		echo "警告: 无法确定目标用户，跳过 GNOME 扩展" >&2
	fi
fi

check_polkit_rule "$TARGET_USER" "$POLKIT_RULE_SINCE"

echo
echo "安装完成 (v$VERSION)。"
echo "1. 注销并重新登录一次（GNOME Shell 只在登录时扫描扩展）。"
echo "2. 登录后如未自动启用，执行：gnome-extensions enable $UUID"
echo "3. 检查状态：dgpu-ctl status"
echo "4. 关闭独显：sudo dgpu-ctl off（有占用时会拒绝；--force 仅忽略占用检查继续，不会结束占用进程）"
