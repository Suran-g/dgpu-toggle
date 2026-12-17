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

- 锁定的节点：`/dev/nvidia*`（含 `/dev/nvidia-caps` 等目录型节点）、`/dev/dri/cardN`、
  `/dev/dri/renderDN`（vendor `0x10de`）。
- `chmod` 会同时把 ACL 的 mask 置 0，命名用户 ACL 仍然保留；恢复时 `chmod`
  回基线值，ACL 自动恢复生效。
- 目录型节点与字符设备一样记录/恢复基线权限；`apply on` 对不在基线中的节点兜底时，
  目录使用 `0755`，不会把 `/dev/nvidia-caps` 一类目录设成 `0666`。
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
| 可用 | `on` | 基线（`0666`/`0660`，目录 `0755`） | 恢复到 `off` 前记录的状态 | `D3cold` 或 `D0`（被使用时） |
| 关闭 | `off` | `0000` | `persistenced=masked`、`powerd=disabled` | `D3cold` |

状态文件（位于 `/var/lib/dgpu-ctl/`）：

- `mode`：当前模式，只在 `off`/`on` 的权限与服务变更成功后写入；D3cold 等待超时仍只告警，不改变退出语义。
- `baseline-perms`：基线权限，每行 `节点|mode|uid|gid`。`baseline --refresh` 显式重建；`off` 模式或节点全为 `0000` 时拒绝刷新，避免把 `0000` 记为基线。
- `service-state`：`off` 首次停用服务前记录，每行 `unit|UnitFileState|ActiveState`；`apply` 不记录也不恢复。`on` 逐项恢复（`masked`↔`unmask`、`enable`/`disable`、按记录 start/stop），全部成功后才删除记录；无记录时保持兼容行为。
- `pci`、`dgpu-ctl.log`：自动识别的 PCI 地址与操作日志。

## 并发锁与失败回滚

- `off`、`on`、`apply`、`lock`（以及 `baseline`）统一使用 `/run/dgpu-ctl.lock` 的
  `flock -n` 非阻塞排他锁；内部函数调用不重复加锁。
- 普通命令遇到锁被占用直接报错退出；udev 触发的 `lock` 遇到锁被占用时输出提示并
  **跳过本轮**、返回 0，避免阻塞 udev 或让正在进行的切换被延迟。
- `apply_off` 逐个 `chmod 0000`；任一节点失败时按逆序恢复本次已改节点的原权限，
  向 stderr 报错并返回非零。`off` 此时不写 `mode`，并尝试恢复刚停用的服务状态。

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
`lock` 与 `off`/`on`/`apply` 共用 `/run/dgpu-ctl.lock`；若锁被占用则跳过本轮并返回 0。

## 休眠/唤醒钩子

安装器会把 `system/dgpu-sleep-hook` 安装到
`/usr/lib/systemd/system-sleep/dgpu-sleep-hook`（卸载器删除）：

```
suspend/resume
  → systemd-sleep 调用钩子 pre|post
    → 仅在 post（resume）阶段、且 /usr/local/bin/dgpu-ctl 存在可执行时：
      timeout 10s dgpu-ctl apply
        → 按当前 mode 重放节点权限（off 时同时 mask/disable 服务）
```

- `pre` 阶段不执行任何操作；调用带 10 秒超时（超时后强制结束），脚本始终返回 0，
  不会阻塞或中断休眠/唤醒流程。
- 它只是按当前 `mode` 重放锁/权限状态，与 mutter/显示栈无关，**不是上游 mutter 50.1
  suspend/resume 崩溃的修复或规避方案**（见 README 已知问题）。

## polkit

`/etc/polkit-1/rules.d/49-dgpu-ctl.rules` 只允许本机活动会话执行
`/usr/local/bin/dgpu-ctl`，不放开其他命令。

## GNOME 扩展国际化与生命周期

- 界面文本使用 gettext：英文为源语言（msgid），简体中文翻译在
  `extension/po/zh_CN.po`，模板为 `extension/po/dgpu-toggle@suran-g.github.io.pot`，
  `metadata.json` 的 `gettext-domain` 等于扩展 UUID `dgpu-toggle@suran-g.github.io`。
- EGO 不翻译 `metadata.json`，因此 `name`/`description` 直接中英双语，并披露扩展
  仅为 GNOME Shell 界面，helper、systemd 服务、sleep hook、udev/polkit 规则需要
  另行从仓库运行 `sudo ./install.sh`（或 `--no-extension`）安装，不在扩展包内。
- 扩展状态轮询使用异步 `Gio.File.load_contents_async` 读取并缓存 PCI 路径，避免
  在 Shell 主线程同步读文件/枚举 sysfs；禁用时清理定时器、信号、确认弹窗，并取消/
  强制结束运行中的 `pkexec` 子进程。

## 为什么不用 `prime-select intel`

`prime-select intel` 会黑名单 `nvidia` 模块。没有驱动就没有 `_OFF`，
GPU 通常停在 `D0`，反而更费电，而且需要重启。

## 为什么需要重启一次

安装前当前会话可能已经打开了 `/dev/nvidia*`。`chmod` 只能阻止新的 `open()`，
已有 fd 不会关闭，因此第一次关闭需要注销/重启释放占用。重启后节点在 GDM
之前就被锁住，之后可以热切换。

## 风险边界

- root 有 `CAP_DAC_OVERRIDE`，`sudo nvidia-smi` 仍能唤醒。
- 固件在 resume 时可能重新上电，取决于机型；resume 钩子只负责按 `mode` 重放节点权限/服务状态。
- 驱动/内核更新后需要重新验证，并用 `sudo dgpu-ctl baseline --refresh` 重建基线（需先 `on` 解锁节点）。
