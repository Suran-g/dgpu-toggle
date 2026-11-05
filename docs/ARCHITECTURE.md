# 架构与实现

## 目标

让 NVIDIA 独显在空闲时进入 `D3cold`（供电轨切断），并阻止普通进程把它唤醒；
显示始终由核显承担。

## 三层结构

### 1. 断电层：runtime PM + ACPI `_PR3`

```
nvidia 驱动空闲
  → pm_runtime 引用计数归零
    → PCI 核心 runtime suspend
      → ACPI _PR3 电源资源 _OFF
        → EC/GPIO 切断 dGPU 供电轨
          → power_state = D3cold
```

- 必须保留 `nvidia` 驱动；没有驱动就不会执行 `_OFF`。
- `nvidia-persistenced`、`nvidia-powerd` 会长期持有 `/dev/nvidia0`，必须停用。
- 驱动侧要求 `NVreg_DynamicPowerManagement=0x02`（Ubuntu 的 `nvidia-prime`
  通常在 `on-demand` 模式下自动写入）。

### 2. 防唤醒层：VFS 权限

```
open(/dev/nvidia0)
  → VFS 检查权限
    → mode=0000：EACCES（到不了驱动）
    → 放行：pm_runtime_get → _ON → D0
```

- 锁定的节点：`/dev/nvidia*`、`/dev/dri/cardN`、`/dev/dri/renderDN`（vendor `0x10de`）。
- `chmod` 会同时把 ACL 的 mask 置 0，命名用户 ACL 仍然保留；恢复时 `chmod`
  回基线值，ACL 自动恢复生效。
- `/dev/dri/*` 的占用不影响 `D3cold`（实测 `gnome-shell` 持有 `card2` 时仍可睡）；
  真正阻止休眠的是 `/dev/nvidia*`。

### 3. 交互层：GNOME 扩展 + root helper

```
QuickToggle（GNOME Shell 50）
  → pkexec /usr/local/bin/dgpu-ctl ...
    → polkit 规则允许本机活动会话免密
      → helper 修改权限 / 服务 / 状态文件
```

## 状态机

| 状态 | `mode` | 节点权限 | 服务 | 期望 `power_state` |
|---|---|---|---|---|
| 可用 | `on` | 基线（`0666`/`0660`） | 可选 | `D3cold` 或 `D0`（被使用时） |
| 关闭 | `off` | `0000` | `persistenced=masked`、`powerd=disabled` | `D3cold` |

状态文件：`/var/lib/dgpu-ctl/mode`。

## 开机流程

```
systemd-udev-settle
  → dgpu-state.service（Before=display-manager.service）
    → dgpu-ctl apply
      → 读 mode
        → off：chmod 0000 + 停服务
        → on ：恢复基线权限
  → GDM / 用户会话
```

因此“关闭”状态在登录前就已生效，新会话的 `gnome-shell`/`Xwayland` 无法打开独显。

## udev 规则

`/etc/udev/rules.d/99-dgpu-lock.rules`：

```udev
ACTION=="add|change", SUBSYSTEM=="drm", ATTRS{vendor}=="0x10de", RUN+="/usr/local/bin/dgpu-ctl lock"
ACTION=="bind", SUBSYSTEM=="pci", DRIVERS=="nvidia", RUN+="/usr/local/bin/dgpu-ctl lock"
```

`lock` 只改权限，不调用 `systemctl`，避免 udev 早期与 systemd 交互。

## polkit

`/etc/polkit-1/rules.d/49-dgpu-ctl.rules` 只允许本机活动会话执行
`/usr/local/bin/dgpu-ctl`，不放开其他命令。

## 为什么不用 `prime-select intel`

`prime-select intel` 会黑名单 `nvidia` 模块。没有驱动就没有 `_OFF`，
GPU 通常停在 `D0`，反而更费电，而且需要重启。

## 为什么需要重启一次

安装前当前会话可能已经打开了 `/dev/nvidia*`。`chmod` 只能阻止新的 `open()`，
已有 fd 不会关闭，因此第一次关闭需要注销/重启释放占用。重启后节点在 GDM
之前就被锁住，之后可以热切换。

## 风险边界

- root 有 `CAP_DAC_OVERRIDE`，`sudo nvidia-smi` 仍能唤醒。
- 固件在 resume 时可能重新上电，取决于机型。
- 驱动/内核更新后需要重新验证。
