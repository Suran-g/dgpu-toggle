# dgpu-toggle

在 Linux 笔记本上**一键把 NVIDIA 独显切到 `D3cold`**，并阻止普通进程把它唤醒；显示始终由核显承担。

适合“有核显、独显只是加速卡”的 Optimus 机型。切换后独显供电轨被切断，需要时再恢复。

> 已在 **ThinkPad T14p Gen 1**（i9-13900H + Iris Xe + RTX 3050 Laptop）、**Ubuntu 26.04**、**GNOME Shell 50.1**、**NVIDIA 595.99.02** 上验证；TLP 1.10 共存检查通过（`nvidia` 在 denylist 中）。
> 其他机型理论上适用，但请先阅读[适用条件](#适用条件)并用 `dgpu-ctl status` 验证。

---

## 功能

- **CLI**：`dgpu-ctl off` / `on` / `status` / `holders`
- **GNOME 50 Quick Settings 磁贴**：右上角点一下切换，和系统电源模式一样的位置
- **重启保持**：`dgpu-state.service` 在 GDM 之前恢复“关”状态
- **防唤醒**：`/dev/nvidia*` 与对应 DRM 节点权限设为 `0000`，普通进程 `open()` 在 VFS 层被拒绝
- **安全确认**：关闭前列出占用独显的进程，可选择取消或强制关闭
- **可回滚**：安装前自动备份，`uninstall.sh` 恢复节点权限与服务状态

---

## 工作原理

```
nvidia 驱动空闲
  → PCI runtime PM 计数归零
    → ACPI _PR3 电源资源 _OFF
      → 切断 dGPU 供电轨
        → power_state = D3cold
```

关键点：

1. **必须保留 nvidia 驱动**：只有驱动能执行 `_OFF`。用 `prime-select intel` 黑名单驱动反而会停在 `D0`。
2. **停掉常驻占用者**：`nvidia-persistenced`、`nvidia-powerd` 会长期持有 `/dev/nvidia0`，使计数无法归零。
3. **锁节点防唤醒**：把设备节点权限设为 `0000`，`open()` 在 VFS 层就返回 `EACCES`，不会触达驱动。
4. **恢复**：把权限改回基线值；`chmod` 只改 ACL 的 mask，命名用户 ACL 保留，当前用户随即恢复可用。

更细的机制见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 适用条件

- NVIDIA 独显使用官方驱动（`nvidia`，非 nouveau）
- 核显负责所有显示输出（eDP/HDMI/DP 都在 iGPU 上）
- 固件支持 `_PR3` / `D3cold`（大多数 Optimus 笔记本支持）
- GNOME Shell 50（扩展部分；CLI 不依赖桌面）
- 有 `polkit`、`systemd`、`udev`

**不适合**：独显直连屏幕且无 MUX 切换、dGPU 是唯一显示输出、或需要 dGPU 参与开机显示的机器。

---

## 安装

```bash
git clone <repo-url> dgpu-toggle
cd dgpu-toggle
sudo ./install.sh
```

脚本会：

- 备份当前状态到 `/var/backups/dgpu-ctl/<timestamp>/`
- 安装 `/usr/local/bin/dgpu-ctl`
- 安装并启用 `dgpu-state.service`
- 安装 udev 规则与 polkit 规则
- 记录节点基线权限
- 复制 GNOME 扩展（默认；可用 `--no-extension` 跳过）

安装后**注销并重新登录一次**（GNOME Shell 只在登录时扫描扩展），然后：

```bash
gnome-extensions enable dgpu-toggle@local   # 如果未自动启用
```

---

## 使用

```bash
sudo dgpu-ctl status          # 查看模式、电源状态、节点权限、占用者
sudo dgpu-ctl off             # 关闭；有占用时会拒绝
sudo dgpu-ctl off --force     # 强制关闭（占用者可能报错）
sudo dgpu-ctl on              # 恢复可用
sudo dgpu-ctl holders         # 仅列出会阻止 D3cold 的进程
dgpu-ctl pci                  # 打印自动识别到的独显 PCI 地址
```

关闭后：

```bash
cat /sys/bus/pci/devices/$(dgpu-ctl pci)/power_state   # D3cold
nvidia-smi                                             # 普通用户应报权限错误
```

`on` 的语义是“恢复可用”，GPU 仍会保持 `D3cold`，直到有程序真正调用它。

### 首次关闭需要重启？

如果安装前当前会话已经打开了独显节点（`gnome-shell`、`Xwayland`、浏览器等），`chmod` 只能阻止**新的** `open()`，已有的 fd 不会关闭，因此第一次可能到不了 `D3cold`。

推荐流程：

```bash
sudo dgpu-ctl off --force
sudo systemctl reboot
```

重启后 `dgpu-state.service` 会在 GDM 之前锁住节点，登录后独显直接处于 `D3cold`。之后 `on` / `off` 都可以热切换。

---

## GNOME 扩展

- 位置：右上角 Quick Settings 网格，标题“独显”
- 状态：`已关闭` / `可用 · 已休眠` / `可用 · 使用中` / `切换中…`
- 点击“关闭”时若有进程占用，会弹出对话框列出 `PID | 用户 | 命令`，可选择取消或强制关闭
- 扩展通过 `pkexec` 调用 `dgpu-ctl`；polkit 规则允许本机活动会话免密执行

扩展加载需要重新登录一次。更新扩展文件后同样需要注销/重登。

---

## 配置

| 项 | 默认 | 说明 |
|---|---|---|
| 状态目录 | `/var/lib/dgpu-ctl` | `mode`、`pci`、`baseline-perms`、日志 |
| PCI 自动识别 | vendor `0x10de` + class `0x0300/0x0302` | 多卡时用 `DGPU_PCI=0000:xx:xx.x` 指定 |
| 关闭超时 | 20 秒 | `DGPU_TIMEOUT=30 sudo dgpu-ctl off` |
| 服务 | `dgpu-state.service` | 开机在 `display-manager` 之前执行 `apply` |

多显卡示例：

```bash
sudo DGPU_PCI=0000:01:00.0 dgpu-ctl off
```

---

## 验证

```bash
# 1. 节点权限
stat -c '%a %n' /dev/nvidia* /dev/dri/card* /dev/dri/renderD*

# 2. 电源状态
cat /sys/bus/pci/devices/$(dgpu-ctl pci)/power_state
cat /sys/bus/pci/devices/$(dgpu-ctl pci)/power/runtime_status

# 3. 普通用户调用被拒绝
nvidia-smi

# 4. 开机服务
systemctl status dgpu-state.service
```

正常关闭时：节点为 `0000`，`power_state=D3cold`，`runtime_status=suspended`，`nvidia-smi` 报权限错误。

---

## 卸载

```bash
sudo ./uninstall.sh
```

会恢复节点权限、删除 helper/服务/udev/polkit/扩展，并按备份恢复 `nvidia-persistenced`、`nvidia-powerd` 的启用状态。

如果扩展还在 GNOME 列表里，注销重登一次，或：

```bash
gnome-extensions disable dgpu-toggle@local
```

---

## 限制与风险

- **root 可以绕过**：`sudo nvidia-smi` 仍会唤醒 GPU；这是本方案（驱动保留 + 节点锁）的边界。
- **D3hot 不是 D3cold**：如果只到 `D3hot`，供电轨可能仍在；`status` 会显示实际值。
- **休眠/唤醒**：固件可能在 resume 时重新上电；`dgpu-state.service` 会按状态文件重新应用，建议 resume 后复查。
- **节点号变化**：`cardN/renderDN` 可能变化；基线中不存在的节点会按默认权限恢复。
- **GNOME 版本**：扩展按 Shell 50 编写，升级到 51+ 需要回归。
- **驱动更新**：升级 NVIDIA 驱动后建议重新 `sudo dgpu-ctl baseline` 并验证一次。
- **TLP**：`RUNTIME_PM_DRIVER_DENYLIST` 必须保留 `nvidia`，否则 TLP 可能把 `power/control` 改成 `on`，破坏 `D3cold`。
- **多 GPU / MUX**：仅验证过无 MUX 的 Optimus 机型；其他拓扑请先只读检查。

---

## TLP 共存

已验证 TLP 1.10：

```text
RUNTIME_PM_DRIVER_DENYLIST = amdgpu mei_me nouveau nvidia xhci_hcd
0000:02:00.0 power/control = auto
```

TLP 不会碰 NVIDIA 的 runtime PM，也不会改设备节点权限，因此与本项目不冲突。

---

## 目录结构

```text
.
├── dgpu-ctl                  # CLI / 核心逻辑
├── install.sh                # 安装
├── uninstall.sh              # 卸载
├── backup.sh                 # 安装前备份
├── package.sh                # 构建 tar.gz / zip
├── system/
│   ├── dgpu-state.service    # 开机恢复状态
│   ├── 99-dgpu-lock.rules    # udev 补锁
│   └── 49-dgpu-ctl.rules     # polkit 免密
├── extension/                # GNOME 50 Quick Settings 扩展
└── docs/
    ├── ARCHITECTURE.md
    ├── INSTALL.md
    ├── RECOVERY.md
    └── TROUBLESHOOTING.md
```

---

## 打包发布

```bash
./package.sh
# dist/dgpu-toggle-0.1.0.tar.gz
# dist/dgpu-toggle-0.1.0.zip
# dist/SHA256SUMS
```

---

## English summary

`dgpu-toggle` puts an NVIDIA laptop dGPU into `D3cold` by keeping the proprietary
driver loaded, stopping persistent GPU holders, and locking `/dev/nvidia*` and DRM
nodes to mode `0000`. A GNOME 50 Quick Settings tile and a `systemd` boot service
keep the state across reboots. Tested on a ThinkPad T14p Gen 1 / Ubuntu 26.04.

---

## License

MIT
