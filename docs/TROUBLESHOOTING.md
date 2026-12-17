# 排错清单

## `power_state` 不是 `D3cold`

按顺序检查：

```bash
# 1. 当前模式
cat /var/lib/dgpu-ctl/mode

# 2. 节点权限
stat -c '%a %n' /dev/nvidia* /dev/dri/card* /dev/dri/renderD*

# 3. 谁在占用（只有 /dev/nvidia* 会阻止 D3cold）
sudo dgpu-ctl holders

# 4. 守护进程
systemctl is-enabled nvidia-persistenced nvidia-powerd
systemctl is-active nvidia-persistenced nvidia-powerd

# 5. runtime PM
cat /sys/bus/pci/devices/$(dgpu-ctl pci)/power/control
cat /sys/bus/pci/devices/$(dgpu-ctl pci)/power/runtime_status
cat /sys/bus/pci/devices/$(dgpu-ctl pci)/power_state
```

常见原因：

| 现象 | 原因 | 处理 |
|---|---|---|
| `runtime_status=active` | 有进程持有 `/dev/nvidia*` | 关闭对应程序，或重启 |
| `power_state=D3hot` | 只进了 D3hot，未切断供电 | 检查 `_PR3` / ACPI，机型可能不支持 D3cold |
| `power/control=on` | TLP / 其他工具强制开启 | 保留 TLP denylist 中的 `nvidia` |
| 刚 `off` 就 `active` | 某程序立即重新打开节点 | 先锁节点再启动程序 |

## 普通用户 `nvidia-smi` 没有报错

说明节点权限没有生效：

```bash
ls -l /dev/nvidia*
sudo systemctl status dgpu-state.service
sudo dgpu-ctl apply
```

## GNOME 扩展不出现

- 安装后必须**注销重登**；
- 扩展 UUID 为 `dgpu-toggle@suran-g.github.io`；安装器/卸载器会清理历史目录
  `dgpu-toggle@local` 与 `dgpu-toggle@suran.local`，可用
  `ls ~/.local/share/gnome-shell/extensions/` 确认没有旧 UUID 残留；
- `gnome-extensions list` 看是否扫描到；
- `gnome-extensions enable dgpu-toggle@suran-g.github.io`；
- 查看日志：

```bash
journalctl -b --no-pager | grep -iE "dgpu-toggle|JS ERROR" | tail -n 40
```

## 扩展界面语言/文案问题

- 扩展界面通过 gettext 国际化，英文是源语言（msgid），简体中文翻译在
  `extension/po/zh_CN.po`；界面语言跟随 GNOME Shell 会话语言，切换语言后需重新登录。
- `metadata.json` 的 `name` 与 `description` 不由 gettext 翻译，因此直接写成中英双语，
  并包含“扩展仅为 GNOME Shell 界面、需要另行安装系统 helper/服务/udev/polkit 规则”的说明。
- helper 失败时通知显示本地化固定文案，原始 helper 输出只在 GNOME Shell 日志中
  （`console.debug`）供诊断，可用上一条 `journalctl` 命令查看。

## 点击磁贴没反应

- 检查 polkit 规则：`pkexec /usr/local/bin/dgpu-ctl status` 是否免密；
- 若 `pkexec` 要求密码或失败，查看 polkit 规则是否编译失败：
  `journalctl -u polkit.service -b --no-pager | grep -iE "polkitd|49-dgpu-ctl" | tail -n 20`；
- 检查 `pkexec` 是否在 PATH：扩展使用 `/usr/bin/pkexec`；
- 查看 helper 日志：`/var/lib/dgpu-ctl/dgpu-ctl.log`。

## GNOME Shell 在 suspend 恢复后崩溃

如果系统从 suspend（s2idle）恢复后 1–3 秒内桌面消失或回到登录界面，且 journal 在 `PM: suspend exit` 之后紧接着出现 `gnome-shell` 崩溃，这通常是上游 mutter 50.1 的已知问题，不是 dgpu-toggle 造成的：

- **根因在上游 mutter**：mutter 50.1 的 `src/wayland/meta-wayland-buffer.c` 存在 use-after-free。重复 direct-scanout 失败时，同一个 onscreen 被重复调用 `g_object_weak_ref`，销毁时触发重复回调并释放已释放对象；常见回溯包含 `g_hash_table_remove` ← `on_onscreen_destroyed` ← `cogl_onscreen_swap_buffers_with_damage`。
- **与 dgpu-ctl 模式无关**：崩溃发生在 `PM: suspend exit`（s2idle）后 1–3 秒；dgpu-ctl `mode=off`（5 次）和 `mode=on`（5 次）时都发生过，不需要独显关闭或进入 `D3cold`，也不是 `dgpu-toggle` 引起的。
- **受影响与修复版本**：目前 Ubuntu 26.04 为 `gnome-shell 50.1-0ubuntu1.5`、`libmutter-18-0 50.1-0ubuntu2.6`；上游修复提交 `55f11d2fb75b0cefdb613837943e02a9d3570d95`（<https://gitlab.gnome.org/GNOME/mutter/-/merge_requests/5063>）已包含在 mutter 50.2+ 与 51+ 中。Ubuntu 26.04 软件源当前没有包含修复的新版包，需要等待 Ubuntu 回移更新或升级系统。
- **可选手动规避**：可通过 `~/.config/systemd/user/org.gnome.Shell@ubuntu.service.d/10-mutter-debug.conf` 设置 `MUTTER_DEBUG_PAINT=disable-direct-scanout`，执行 `systemctl --user daemon-reload` 后注销重登；删除该文件并重新加载即可还原。完整步骤和代价见 [README 已知问题](../README.md#已知问题)：关闭 direct scanout 会让所有全屏内容由 iGPU 合成，增加 iGPU 负载/功耗，并可能影响帧节奏；备选 `CLUTTER_PAINT=disable-triple-buffering` 可靠性较低。
- 仓库和 `install.sh` **不会**自动创建该 drop-in、不提供安装选项、不检测 mutter 版本。
- **resume 钩子的边界**：安装器安装的 `/usr/lib/systemd/system-sleep/dgpu-sleep-hook` 只在 `post`（resume）阶段以 10 秒超时调用 `dgpu-ctl apply` 按当前 `mode` 重放节点锁/服务状态；它不参与显示栈，只做状态重放，**不能修复或规避上述 mutter 崩溃**。

确认与收集崩溃信息：

```bash
# 查看本次启动中 suspend 恢复与 gnome-shell 崩溃相关日志
journalctl -b --no-pager | grep -E "PM: suspend exit|gnome-shell.*(segfault|SIGSEGV|crash)|mutter" | tail -n 40

# 崩溃报告与 core dump
ls -lt /var/crash/ | head
coredumpctl info gnome-shell 2>/dev/null | head -n 60 || true

# 崩溃时的 dgpu-ctl 模式（on/off 均可能发生）
cat /var/lib/dgpu-ctl/mode 2>/dev/null || echo on

# 相关软件包版本
dpkg-query -W gnome-shell libmutter-18-0
```

向社区或上游报告时，附上上述软件包版本、`PM: suspend exit` 到崩溃的时间差、`/var/crash/` 报告或 core 回溯，以及崩溃时的 `mode` 值；相关上游修复为 [mutter MR !5063](https://gitlab.gnome.org/GNOME/mutter/-/merge_requests/5063)。

## 关闭时提示“有进程占用”

这是预期行为。列出的是 `/dev/nvidia*` 的持有者：

```bash
sudo dgpu-ctl holders
```

建议先关闭这些程序。也可以选择“继续关闭”/加 `--force` 忽略占用检查继续执行，但这**不会**结束（kill/信号）占用进程，也不会关闭它们已打开的文件描述符；这些句柄会保留到程序自行退出，相关程序可能报错，请手动关闭它们。

## 多显卡机器选错设备

```bash
dgpu-ctl pci
sudo DGPU_PCI=0000:01:00.0 dgpu-ctl off
```

## 驱动更新后失效

先切回 `on` 解锁节点，再显式刷新基线：

```bash
sudo dgpu-ctl on
sudo dgpu-ctl baseline --refresh
sudo dgpu-ctl apply
```

`off` 模式下节点权限为 `0000`，`baseline --refresh` 会拒绝执行（同样不会把 `0000` 记为基线）。
目录型节点（如 `/dev/nvidia-caps`）会与字符设备一样记录基线；不在基线中的目录按 `0755` 兜底恢复。

## 休眠/唤醒后锁状态未保持

安装器安装的 `/usr/lib/systemd/system-sleep/dgpu-sleep-hook` 会在 resume (`post`) 阶段调用
`dgpu-ctl apply` 按当前 `mode` 重放节点锁/服务状态，带 10 秒超时且总是返回 0，不会阻断休眠。
如果唤醒后状态不符合预期：

```bash
ls -l /usr/lib/systemd/system-sleep/dgpu-sleep-hook
sudo dgpu-ctl apply
sudo dgpu-ctl status
cat /var/lib/dgpu-ctl/dgpu-ctl.log
```

注意该钩子只重放状态，不修复上游 mutter 的 suspend/resume 崩溃（见上文已知问题）。
如果 `dgpu-ctl` 正在执行其他操作，钩子调用的 `apply` 会因并发锁被占用而失败退出（钩子忽略失败并返回 0），udev 的 `lock` 则输出提示并跳过本轮后返回 0。

## TLP 冲突

确认：

```bash
tlp-stat -e | grep -E "nvidia|power/control"
```

`nvidia` 必须在 `RUNTIME_PM_DRIVER_DENYLIST` 中，且 `power/control=auto`。

## 仍无法解决

收集：

```bash
sudo dgpu-ctl status
sudo journalctl -u dgpu-state.service -b --no-pager
cat /var/lib/dgpu-ctl/dgpu-ctl.log
lspci -nnk | grep -A3 -i nvidia
```
