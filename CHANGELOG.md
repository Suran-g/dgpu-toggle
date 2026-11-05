# Changelog

## 0.1.0

- 初始版本。
- `dgpu-ctl`：自动识别 NVIDIA 独显，支持 `status` / `off` / `on` / `apply` / `lock` / `holders` / `pci` / `baseline`。
- 通过停用 `nvidia-persistenced`、`nvidia-powerd`，锁死 `/dev/nvidia*` 与 DRM 节点，使独显进入 `D3cold`。
- `dgpu-state.service` 在 GDM 之前恢复状态，重启后保持关闭。
- udev 规则在节点出现/驱动 bind 时补锁。
- polkit 规则允许本机活动会话免密调用 `dgpu-ctl`。
- GNOME 50 Quick Settings 磁贴：一键切换，显示占用进程并提供强制关闭确认。
- 安装、卸载、备份、打包脚本与文档。
