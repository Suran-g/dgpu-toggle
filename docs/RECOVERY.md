# 故障恢复

## 登录后黑屏 / 顶栏异常

按 `Ctrl+Alt+F3` 进入 TTY，用你的账号登录：

```bash
# 1. 本次会话禁用所有用户扩展
gsettings set org.gnome.shell disable-user-extensions true

# 2. 重启
sudo systemctl reboot
```

重启后桌面应恢复正常。

## 独显被锁住，但需要立即恢复

```bash
sudo /usr/local/bin/dgpu-ctl on
```

如果 helper 不可用：

```bash
sudo chmod 0666 /dev/nvidia*
sudo chmod 0660 /dev/dri/card2 /dev/dri/renderD129
sudo systemctl disable dgpu-state.service
sudo systemctl reboot
```

## 重新启用扩展

```bash
gsettings set org.gnome.shell disable-user-extensions false
gnome-extensions enable dgpu-toggle@suran-g.github.io
ls ~/.local/share/gnome-shell/extensions/   # 确认没有旧 UUID 目录残留
```

扩展 UUID 为 `dgpu-toggle@suran-g.github.io`。如果仍有历史目录
`dgpu-toggle@local` 或 `dgpu-toggle@suran.local`，重新运行安装或卸载脚本会自动清理。

## 完全卸载

```bash
sudo ./uninstall.sh
```

卸载器会删除新 UUID `dgpu-toggle@suran-g.github.io` 以及历史 UUID
`dgpu-toggle@local`、`dgpu-toggle@suran.local` 的扩展目录，并移除系统组件与睡眠钩子。

## 查看错误

```bash
journalctl -b --no-pager | grep -iE "dgpu-toggle|JS ERROR|gnome-shell.*error" | tail -n 40
journalctl -u dgpu-state.service -b --no-pager
```
