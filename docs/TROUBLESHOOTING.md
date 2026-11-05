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
- `gnome-extensions list` 看是否扫描到；
- `gnome-extensions enable dgpu-toggle@local`；
- 查看日志：

```bash
journalctl -b --no-pager | grep -iE "dgpu-toggle|JS ERROR" | tail -n 40
```

## 点击磁贴没反应

- 检查 polkit 规则：`pkexec /usr/local/bin/dgpu-ctl status` 是否免密；
- 检查 `pkexec` 是否在 PATH：扩展使用 `/usr/bin/pkexec`；
- 查看 helper 日志：`/var/lib/dgpu-ctl/dgpu-ctl.log`。

## 关闭时提示“有进程占用”

这是预期行为。列出的是 `/dev/nvidia*` 的持有者：

```bash
sudo dgpu-ctl holders
```

关闭这些程序，或选择“强制关闭”。强制关闭会让正在使用 GPU 的程序报错。

## 多显卡机器选错设备

```bash
dgpu-ctl pci
sudo DGPU_PCI=0000:01:00.0 dgpu-ctl off
```

## 驱动更新后失效

```bash
sudo dgpu-ctl baseline
sudo dgpu-ctl apply
```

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
