# Changelog

## Unreleased

- GNOME 扩展界面通过 gettext 国际化（英文源语言 + 简体中文 `zh_CN.po` / POT 模板），helper 失败通知改为本地化固定文案，原始输出仅写日志。
- 扩展 metadata 迁移到 UUID `dgpu-toggle@suran-g.github.io`，删除废弃 `version`，补充 `url`、`gettext-domain`、`version-name`，名称与描述直接双语并披露外部系统组件依赖。
- 扩展生命周期加固：禁用时清理确认弹窗/未决 Promise/信号与 `pkexec` 子进程，状态轮询改为异步读取并缓存 PCI 信息，弹窗布局兼容 GNOME 51。
- 安装/卸载脚本与文档统一使用新 UUID，并清理历史目录 `dgpu-toggle@local`、`dgpu-toggle@suran.local`；文档补充 EGO 与完整系统安装区别及翻译工作流。
- 打包脚本新增 EGO 兼容扩展 zip 目标（含编译后的 `locale/` 与 LICENSE，校验布局/大小），并保留完整仓库发布包；本地安装脚本部署编译后的翻译。
- 新增 GitHub Actions `Release` 工作流：推送 `v*` tag 时校验 tag/VERSION/metadata `version-name` 一致性，构建完整仓库包与 EGO 扩展 zip、生成 `SHA256SUMS` 并创建 GitHub Release。

## 0.1.0

- 初始版本。
- `dgpu-ctl`：自动识别 NVIDIA 独显，支持 `status` / `off` / `on` / `apply` / `lock` / `holders` / `pci` / `baseline`。
- 通过停用 `nvidia-persistenced`、`nvidia-powerd`，锁死 `/dev/nvidia*` 与 DRM 节点，使独显进入 `D3cold`。
- `dgpu-state.service` 在 GDM 之前恢复状态，重启后保持关闭。
- udev 规则在节点出现/驱动 bind 时补锁。
- polkit 规则允许本机活动会话免密调用 `dgpu-ctl`。
- GNOME 50 Quick Settings 磁贴：一键切换，显示占用进程并提供继续关闭确认（不会结束占用进程）。
- 安装、卸载、备份、打包脚本与文档。
