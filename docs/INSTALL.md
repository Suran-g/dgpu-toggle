# 安装与验证

## 前置检查

```bash
# 1. 确认 NVIDIA 独显与驱动
lspci -nnk | grep -A3 -i "3D controller\|VGA compatible"
lsmod | grep nvidia

# 2. 确认显示输出在核显上
for c in /sys/class/drm/card*-*; do
  [ -e "$c/status" ] && echo "$(basename "$c"): $(cat "$c/status")"
done

# 3. 确认 D3cold 能力
cat /sys/bus/pci/devices/$(./dgpu-ctl pci)/d3cold_allowed
```

## 安装

```bash
sudo ./install.sh
```

可选参数：

```bash
sudo ./install.sh --no-extension   # 只装系统部分
sudo ./install.sh --no-backup      # 跳过备份（不推荐）
```

安装器还会把系统级睡眠钩子安装为 `/usr/lib/systemd/system-sleep/dgpu-sleep-hook`
（可执行，resume 时调用 `dgpu-ctl apply` 重放当前模式；卸载时删除）。
安装器会清理历史扩展目录 `dgpu-toggle@local` 与 `dgpu-toggle@suran.local`。

## 扩展安装（EGO）与完整系统安装

扩展（无论来自 extensions.gnome.org 还是本仓库）**仅为 GNOME Shell 界面**，
不包含系统级特权组件。以下外部依赖必须另行从本仓库安装：

- `/usr/local/bin/dgpu-ctl`（helper）
- `dgpu-state.service`（systemd 开机服务）
- `/usr/lib/systemd/system-sleep/dgpu-sleep-hook`（suspend/resume 重放钩子）
- `/etc/udev/rules.d/99-dgpu-lock.rules`（udev 规则）
- `/etc/polkit-1/rules.d/49-dgpu-ctl.rules`（polkit 规则）

安装方式：

- **完整安装（推荐）**：`sudo ./install.sh`，安装系统组件并把扩展复制到新 UUID
  `dgpu-toggle@suran-g.github.io` 对应的扩展目录。
- **通过 EGO 安装扩展**：先从 extensions.gnome.org 安装扩展，再克隆本仓库并运行
  `sudo ./install.sh --no-extension` 只安装系统组件；安装器仍会清理历史 UUID
  扩展目录，但不会复制扩展文件。

## 启用扩展

注销并重新登录，然后：

```bash
gnome-extensions enable dgpu-toggle@suran-g.github.io
gnome-extensions info dgpu-toggle@suran-g.github.io
```

扩展界面通过 gettext 国际化（英文为源语言，简体中文翻译在
`extension/po/zh_CN.po`），界面语言跟随 GNOME Shell 会话语言；
`metadata.json` 不参与 gettext 翻译，其名称与描述直接为中英双语，并披露
外部系统依赖与安装方式。翻译源、POT 模板刷新与 `xgettext`/`msgmerge`
命令见 [extension/po/README.md](../extension/po/README.md)。

## 首次关闭

```bash
sudo dgpu-ctl off --force   # 仅忽略占用检查继续，不结束占用进程
sudo systemctl reboot
```

重启后验证：

```bash
cat /sys/bus/pci/devices/$(dgpu-ctl pci)/power_state
# D3cold

stat -c '%a %n' /dev/nvidia* /dev/dri/card* /dev/dri/renderD*
# 0000

nvidia-smi
# Failed to initialize NVML: Insufficient Permissions

systemctl status dgpu-state.service
# active (exited)
```

## 恢复可用

```bash
sudo dgpu-ctl on    # 恢复节点权限，并把服务恢复到 off 之前记录的状态
nvidia-smi          # 应正常工作
```

## 驱动更新后刷新基线

```bash
sudo dgpu-ctl on                    # 刷新前必须处于 on（节点未锁定）
sudo dgpu-ctl baseline --refresh
sudo dgpu-ctl apply
```

`off` 状态下节点权限为 `0000`，`baseline --refresh` 会拒绝执行，避免把 `0000`
记录为基线。

## 休眠/唤醒验证

```bash
ls -l /usr/lib/systemd/system-sleep/dgpu-sleep-hook   # 应可执行
# suspend/resume 后：
sudo dgpu-ctl status
```

钩子只在 resume (`post`) 阶段带 10 秒超时调用 `dgpu-ctl apply` 重放当前模式，
不阻断休眠流程；它只重放锁状态，不修复上游 mutter 崩溃（见
[README 已知问题](../README.md#已知问题)）。

## 卸载

```bash
sudo ./uninstall.sh
```

卸载器会移除新 UUID `dgpu-toggle@suran-g.github.io` 以及历史 UUID
`dgpu-toggle@local`、`dgpu-toggle@suran.local` 的扩展目录。

## 备份位置

```bash
cat /var/backups/dgpu-ctl/LATEST
```
