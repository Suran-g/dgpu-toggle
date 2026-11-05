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

## 启用扩展

注销并重新登录，然后：

```bash
gnome-extensions enable dgpu-toggle@local
gnome-extensions info dgpu-toggle@local
```

## 首次关闭

```bash
sudo dgpu-ctl off --force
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
sudo dgpu-ctl on
nvidia-smi          # 应正常工作
```

## 卸载

```bash
sudo ./uninstall.sh
```

## 备份位置

```bash
cat /var/backups/dgpu-ctl/LATEST
```
