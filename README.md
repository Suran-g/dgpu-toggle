# dgpu-toggle

在 Linux 笔记本上**一键把 NVIDIA 独显切到 `D3cold`**，并阻止普通进程把它唤醒；显示始终由核显承担。

适合“有核显、独显只是加速卡”的 Optimus 机型。切换后独显供电轨被切断，需要时再恢复。

> 已在 **ThinkPad T14p Gen 1**（i9-13900H + Iris Xe + RTX 3050 Laptop）、**Ubuntu 26.04**、**GNOME Shell 50.1**、**NVIDIA 595.99.02** 上验证；TLP 1.10 共存检查通过（`nvidia` 在 denylist 中）。
> 其他机型理论上适用，但请先阅读[适用条件](#适用条件)并用 `dgpu-ctl status` 验证。

---

## 功能

- **CLI**：`dgpu-ctl off` / `on` / `status` / `holders` / `baseline`
- **GNOME 50 Quick Settings 磁贴**：右上角点一下切换，和系统电源模式一样的位置
- **重启保持**：`dgpu-state.service` 在 GDM 之前恢复“关”状态
- **唤醒重放**：系统级 sleep hook 在 resume 后调用 `dgpu-ctl apply`，按当前模式重新应用节点锁与服务状态
- **防唤醒**：`/dev/nvidia*` 与对应 DRM 节点权限设为 `0000`，普通进程 `open()` 在 VFS 层被拒绝
- **安全确认**：关闭前列出占用独显的进程，可选择取消或继续关闭（不会结束占用进程）
- **可回滚**：`on` 恢复 `off` 前记录的服务启用/激活状态；安装前自动备份，`uninstall.sh` 恢复节点权限与服务状态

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
2. **停掉常驻占用者**：`nvidia-persistenced`、`nvidia-powerd` 会长期持有 `/dev/nvidia0`，使计数无法归零。`off` 首次停用前会记录它们的 `UnitFileState`/`ActiveState`，`on` 时恢复到 `off` 之前的状态。
3. **锁节点防唤醒**：把设备节点权限设为 `0000`，`open()` 在 VFS 层就返回 `EACCES`，不会触达驱动。
4. **恢复**：把权限改回基线值；`chmod` 只改 ACL 的 mask，命名用户 ACL 保留，当前用户随即恢复可用。目录型节点（如 `/dev/nvidia-caps`）同样记录/恢复基线权限，未在基线中的目录使用 `0755` 兜底。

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
git clone https://github.com/Suran-g/dgpu-toggle.git dgpu-toggle
cd dgpu-toggle
sudo ./install.sh
```

脚本会：

- 备份当前状态到 `/var/backups/dgpu-ctl/<timestamp>/`
- 安装 `/usr/local/bin/dgpu-ctl`
- 安装并启用 `dgpu-state.service`
- 安装系统级 suspend/resume 钩子 `/usr/lib/systemd/system-sleep/dgpu-sleep-hook`
- 安装 udev 规则与 polkit 规则
- 记录节点基线权限
- 清理历史 UUID 扩展目录（`dgpu-toggle@local`、`dgpu-toggle@suran.local`），并复制新 UUID 扩展 `dgpu-toggle@suran-g.github.io`（默认；可用 `--no-extension` 跳过复制扩展）；复制扩展时用 `msgfmt` 编译 `extension/po/*.po` 并部署到扩展目录的 `locale/<lang>/LC_MESSAGES/<UUID>.mo`（缺少 `gettext` 时明确警告并跳过，界面回退英文，不影响系统组件安装）

### 扩展安装（EGO）与完整系统安装

从 extensions.gnome.org（EGO）安装的扩展包**仅包含 GNOME Shell 界面**（`extension.js`、`metadata.json`、`stylesheet.css` 及翻译），**不包含**任何系统级特权组件，也不会自动安装它们。无论扩展来自 EGO 还是本仓库，都需要从本仓库安装以下外部依赖：

- `/usr/local/bin/dgpu-ctl`（root 所有的特权 helper）
- `dgpu-state.service`（systemd 开机服务）
- `/usr/lib/systemd/system-sleep/dgpu-sleep-hook`（suspend/resume 状态重放钩子）
- `/etc/udev/rules.d/99-dgpu-lock.rules`（udev 规则）
- `/etc/polkit-1/rules.d/49-dgpu-ctl.rules`（polkit 免密规则）

两种安装方式：

- **完整安装（推荐）**：克隆本仓库后运行 `sudo ./install.sh`，同时安装系统组件并复制扩展（UUID `dgpu-toggle@suran-g.github.io`）。
- **通过 EGO 安装扩展**：从 EGO 安装扩展后，仍需克隆本仓库并运行 `sudo ./install.sh --no-extension` 只安装系统级依赖；安装器仍会清理历史 UUID 扩展目录，但不会复制扩展文件。

安装后**注销并重新登录一次**（GNOME Shell 只在登录时扫描扩展），然后：

```bash
gnome-extensions enable dgpu-toggle@suran-g.github.io   # 如果未自动启用
```

---

## 使用

```bash
sudo dgpu-ctl status          # 查看模式、电源状态、节点权限、占用者
sudo dgpu-ctl off             # 关闭；有占用时会拒绝
sudo dgpu-ctl off --force     # 忽略占用检查继续关闭（不会结束占用进程，占用程序可能报错）
sudo dgpu-ctl on              # 恢复可用，并恢复 off 前记录的服务状态
sudo dgpu-ctl baseline --refresh  # 节点未锁定时重建基线（驱动更新后使用，需先 on）
sudo dgpu-ctl holders         # 仅列出会阻止 D3cold 的进程
dgpu-ctl pci                  # 打印自动识别到的独显 PCI 地址
```

`--force` 只跳过占用检查，**不会**结束或通知（kill/signal）占用进程，也不会关闭它们已打开的文件描述符；这些句柄会一直保留到程序自行退出。建议先手动关闭占用程序，再执行 `off`。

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

- 位置：右上角 Quick Settings 网格，英文标题为 `dGPU`，简体中文界面显示“独显”
- 状态：英文 `Off` / `Off (not powered down)` / `Available · suspended` / `Available · in use` / `Switching…`；简体中文 `已关闭` / `已关闭（未断电）` / `可用 · 已休眠` / `可用 · 使用中` / `切换中…`
- 点击“关闭”时若有进程占用，会弹出对话框列出 `PID | 用户 | 命令`，可选择取消或继续关闭（不会结束占用进程，已打开的设备句柄会保留到程序退出，相关程序可能报错）
- 扩展通过 `pkexec` 调用 `dgpu-ctl`；polkit 规则允许本机活动会话免密执行
- helper 失败时通知只显示本地化固定错误文案（开启失败/关闭失败/无法读取占用进程），helper 原始 stdout/stderr 仅写入 GNOME Shell 日志用于诊断
- 界面通过 gettext 国际化：英文为源语言（msgid），简体中文翻译位于 `extension/po/zh_CN.po`，模板为 `extension/po/dgpu-toggle@suran-g.github.io.pot`；界面语言跟随 GNOME Shell 会话语言
- `metadata.json` 不会被 gettext 翻译，因此扩展 `name` 与 `description` 直接写为中英双语，并披露扩展仅为 GNOME Shell 界面、需要另行从项目仓库安装系统级 helper/systemd 服务/udev/polkit 规则及安装方式；`gettext-domain` 等于扩展 UUID `dgpu-toggle@suran-g.github.io`

翻译与 POT 模板的刷新流程（`xgettext`/`msgmerge` 命令）见 [extension/po/README.md](extension/po/README.md)。扩展加载需要重新登录一次。更新扩展文件后同样需要注销/重登。

---

## 配置

| 项 | 默认 | 说明 |
|---|---|---|
| 状态目录 | `/var/lib/dgpu-ctl` | `mode`、`pci`、`baseline-perms`、`service-state`、日志 |
| PCI 自动识别 | vendor `0x10de` + class `0x0300/0x0302` | 多卡时用 `DGPU_PCI=0000:xx:xx.x` 指定 |
| 关闭超时 | 20 秒 | `DGPU_TIMEOUT=30 sudo dgpu-ctl off` |
| 服务 | `dgpu-state.service` | 开机在 `display-manager` 之前执行 `apply` |
| 睡眠钩子 | `/usr/lib/systemd/system-sleep/dgpu-sleep-hook` | resume (`post`) 时以 10 秒超时调用 `dgpu-ctl apply` 重放当前模式；不阻断休眠 |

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

会恢复节点权限（并尝试恢复 `off` 前记录的服务状态）、删除 helper/服务/睡眠钩子/udev/polkit/扩展（包括当前 UUID `dgpu-toggle@suran-g.github.io` 以及历史目录 `dgpu-toggle@local`、`dgpu-toggle@suran.local`），并按备份恢复 `nvidia-persistenced`、`nvidia-powerd` 的启用状态。

如果扩展还在 GNOME 列表里，注销重登一次，或：

```bash
gnome-extensions disable dgpu-toggle@suran-g.github.io
```

---

## 已知问题

### GNOME Shell 在 suspend 恢复后崩溃（上游 mutter 50.1）

Ubuntu 26.04 当前的 GNOME Shell 50.1（`gnome-shell 50.1-0ubuntu1.5`、`libmutter-18-0 50.1-0ubuntu2.6`）在系统从 suspend（s2idle）恢复后 **1–3 秒**内可能崩溃（`gnome-shell` SIGSEGV，产生 core dump），journal 中通常紧跟在 `PM: suspend exit` 之后。

- **根因在上游 mutter**：mutter 50.1 的 `src/wayland/meta-wayland-buffer.c` 存在 use-after-free。重复 direct-scanout 失败时，同一个 onscreen 被重复调用 `g_object_weak_ref`，销毁时触发重复回调并释放已释放对象；崩溃回溯常见 `g_hash_table_remove` ← `on_onscreen_destroyed` ← `cogl_onscreen_swap_buffers_with_damage`。
- **与 dgpu-toggle 无关**：崩溃在 dgpu-ctl `mode=off` 和 `mode=on` 时都会发生（实测日志中 `off` 5 次、`on` 5 次），不需要独显处于关闭或 `D3cold` 状态，也不是 `dgpu-toggle` 引起的。
- **上游修复与 Ubuntu 状态**：上游修复提交 [`55f11d2fb75b0cefdb613837943e02a9d3570d95`](https://gitlab.gnome.org/GNOME/mutter/-/commit/55f11d2fb75b0cefdb613837943e02a9d3570d95)（MR [!5063](https://gitlab.gnome.org/GNOME/mutter/-/merge_requests/5063)）已包含在 mutter 50.2+ 与 51+ 中。当前 Ubuntu 26.04 的软件源尚未包含修复版本，需要等待 Ubuntu 回移更新，或升级到包含 mutter 50.2+ 的版本。
- **可选手动规避**：可以给 GNOME Shell 的 systemd user 服务设置 `MUTTER_DEBUG_PAINT=disable-direct-scanout`，步骤见下方。这只是手动规避方式：本仓库的 `install.sh` 和其他脚本**不会**创建该 drop-in、不提供安装选项，也不检测 mutter 版本；是否启用完全由用户控制。
- **resume 钩子的边界**：安装器会安装 `/usr/lib/systemd/system-sleep/dgpu-sleep-hook`，在唤醒 (`post`) 后调用 `dgpu-ctl apply` 按当前 `mode` 重放节点锁/服务状态。它只做状态重放，不参与显示栈，**不能修复或规避上述 mutter 崩溃**。

#### 手动规避步骤（可选，仅供参考）

```bash
mkdir -p ~/.config/systemd/user/org.gnome.Shell@ubuntu.service.d
cat > ~/.config/systemd/user/org.gnome.Shell@ubuntu.service.d/10-mutter-debug.conf <<'EOF'
[Service]
Environment="MUTTER_DEBUG_PAINT=disable-direct-scanout"
EOF
systemctl --user daemon-reload
# 然后注销并重新登录
```

还原：删除该 drop-in 文件后重新加载并注销/重新登录：

```bash
rm -f ~/.config/systemd/user/org.gnome.Shell@ubuntu.service.d/10-mutter-debug.conf
systemctl --user daemon-reload
```

**代价**：这会关闭 mutter 的 direct scanout，所有全屏内容都改由 iGPU 合成，增加 iGPU 负载与功耗，可能影响帧率和帧节奏。另一个备选环境变量 `CLUTTER_PAINT=disable-triple-buffering` 可靠性较低。

崩溃日志收集与上游上报信息见 [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)。

---

## 限制与风险

- **root 可以绕过**：`sudo nvidia-smi` 仍会唤醒 GPU；这是本方案（驱动保留 + 节点锁）的边界。
- **D3hot 不是 D3cold**：如果只到 `D3hot`，供电轨可能仍在；`status` 会显示实际值。
- **休眠/唤醒**：固件可能在 resume 时重新上电；系统级睡眠钩子 `/usr/lib/systemd/system-sleep/dgpu-sleep-hook` 会在 resume (`post`) 时以 10 秒超时调用 `dgpu-ctl apply`，按当前 `mode` 重放节点锁/服务状态（只重放状态，不修复上游 mutter 崩溃），建议唤醒后复查 `status`。
- **节点号变化**：`cardN/renderDN` 可能变化；基线中不存在的节点会按默认权限恢复（字符设备 `0666`/`0660`，目录型节点如 `/dev/nvidia-caps` 为 `0755`）。
- **GNOME 版本**：扩展按 Shell 50 编写，升级到 51+ 需要回归。
- **驱动更新**：升级 NVIDIA 驱动后先 `sudo dgpu-ctl on`，再执行 `sudo dgpu-ctl baseline --refresh` 并验证一次；`off` 状态下节点已锁定，刷新会被拒绝，避免把 `0000` 记为基线。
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
├── .github/workflows/
│   └── release.yml           # 推送 v* tag 自动构建并创建 GitHub Release
├── dgpu-ctl                  # CLI / 核心逻辑
├── install.sh                # 安装
├── uninstall.sh              # 卸载
├── backup.sh                 # 安装前备份
├── package.sh                # 构建完整仓库包、EGO 扩展 zip 与 SHA256SUMS
├── system/
│   ├── dgpu-state.service    # 开机恢复状态
│   ├── dgpu-sleep-hook       # suspend/resume 后重放状态
│   ├── 99-dgpu-lock.rules    # udev 补锁
│   └── 49-dgpu-ctl.rules     # polkit 免密
├── extension/                # GNOME 50 Quick Settings 扩展
│   └── po/                   # gettext 翻译源（zh_CN.po、.pot 模板与翻译说明）
└── docs/
    ├── ARCHITECTURE.md
    ├── INSTALL.md
    ├── RECOVERY.md
    └── TROUBLESHOOTING.md
```

---

## 打包与发布（维护者）

本地打包需要 `bash`、`tar`、`python3`（读取 metadata 与生成 zip）以及 gettext 的 `msgfmt`（编译翻译）：

```bash
sudo apt-get install -y gettext zip   # zip 用于完整仓库 zip；缺失时可用 python3 代替
./package.sh
```

产物位于 `dist/`（`dist/` 不纳入版本控制）：

- `dgpu-toggle-<version>.tar.gz` 与 `dgpu-toggle-<version>.zip`：**完整仓库发布包**，包含 CLI/系统组件/安装卸载脚本/文档/扩展与翻译源，用于 GitHub Release 与源码分发；**不是 EGO 扩展包，不能上传到 EGO**。
- `dgpu-toggle@suran-g.github.io.shell-extension.zip`（`<uuid>.shell-extension.zip`）：**EGO 兼容扩展包**，zip 根目录直接包含 `extension.js`、`metadata.json`、`stylesheet.css`、`LICENSE`，以及由 `extension/po/*.po` 编译的 `locale/<lang>/LC_MESSAGES/<gettext-domain>.mo`；不包含 helper、安装/打包脚本、`system/`、`docs/`、README 或 `.po`/`.pot` 源文件。
- `SHA256SUMS`：以上三个发布包的 SHA-256 校验和。

`package.sh` 会校验 `VERSION` 与 `extension/metadata.json` 的 `version-name` 一致、`gettext-domain` 与 `uuid` 一致，并检查 EGO 包布局、重复条目与未压缩大小（EGO 上限 5MB）；缺少 `msgfmt` 或必需工具时会明确报错退出，不会静默产出不完整包。临时 staging 目录位于系统临时目录并在退出时清理，不会留在 `dist/`。

### EGO 上传流程

1. 本地运行 `./package.sh`，得到 `dist/dgpu-toggle@suran-g.github.io.shell-extension.zip`。
2. 登录 [extensions.gnome.org](https://extensions.gnome.org)，上传该 `.shell-extension.zip` 供审核/发布（CI 不会自动上传到 EGO，EGO 审核后由其构建并发布）。
3. 扩展包仅含 GNOME Shell 界面；系统级 helper、systemd 服务、睡眠钩子、udev 与 polkit 规则依赖已写入 `metadata.json` 描述供审核者和用户查看。用户从 EGO 安装扩展后，仍需克隆本仓库并运行 `sudo ./install.sh --no-extension` 安装系统级组件（不要再次复制扩展）。

### Tag 自动发布流程

1. 更新 `VERSION`、`extension/metadata.json` 的 `version-name`（两者必须一致）与 `CHANGELOG.md` 并提交。
2. 创建并推送版本 tag：

```bash
git tag v0.1.0
git push origin v0.1.0
```

3. `.github/workflows/release.yml` 在推送 `v*` tag 时触发：校验 tag 等于 `v$(cat VERSION)`、metadata `version-name` 与 `VERSION` 一致且 `gettext-domain` 等于 `uuid`；安装 `gettext` 与 `zip`；运行 `./package.sh`；校验三个产物与 `SHA256SUMS`；使用 `gh release create` 创建附带完整仓库 `.tar.gz`/`.zip`、EGO `.shell-extension.zip` 与 `SHA256SUMS` 的 GitHub Release（若同名 Release 已存在则失败，不覆盖）。工作流只发布 GitHub Release，不自动上传到 EGO；扩展仍需按上面的 EGO 上传流程手动提交。

---

## English summary

`dgpu-toggle` puts an NVIDIA laptop dGPU into `D3cold` by keeping the proprietary
driver loaded, stopping persistent GPU holders, and locking `/dev/nvidia*` and DRM
nodes to mode `0000`. A GNOME 50 Quick Settings tile, a `systemd` boot service,
and a suspend/resume hook keep the state across reboots and resume. Tested on a
ThinkPad T14p Gen 1 / Ubuntu 26.04.

The extension UI is localized with gettext (English source strings, Simplified
Chinese in `extension/po/zh_CN.po`); `metadata.json` is bilingual because EGO
does not translate metadata. The extension package only provides the GNOME Shell
UI: the privileged `dgpu-ctl` helper, `systemd` service, sleep hook, udev rule,
and polkit rule must be installed separately from this repository with
`sudo ./install.sh` (or `sudo ./install.sh --no-extension` when the extension was
installed from EGO).

---

## License

MIT
