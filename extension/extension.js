import GObject from 'gi://GObject';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as ModalDialog from 'resource:///org/gnome/shell/ui/modalDialog.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import {QuickToggle, SystemIndicator} from 'resource:///org/gnome/shell/ui/quickSettings.js';

const CTL = '/usr/local/bin/dgpu-ctl';
const MODE_FILE = '/var/lib/dgpu-ctl/mode';
const PCI_FILE = '/var/lib/dgpu-ctl/pci';

function readFile(path) {
    try {
        const [ok, data] = GLib.file_get_contents(path);
        if (!ok)
            return '';
        return new TextDecoder().decode(data).trim();
    } catch (e) {
        return '';
    }
}

function readPci() {
    const fromFile = readFile(PCI_FILE);
    if (fromFile)
        return fromFile;

    let enumerator = null;
    try {
        const dir = Gio.File.new_for_path('/sys/bus/pci/devices');
        enumerator = dir.enumerate_children(
            'standard::name', Gio.FileQueryInfoFlags.NONE, null);
        let info;
        while ((info = enumerator.next_file(null)) !== null) {
            const name = info.get_name();
            const vendor = readFile(`/sys/bus/pci/devices/${name}/vendor`);
            const cls = readFile(`/sys/bus/pci/devices/${name}/class`);
            if (vendor === '0x10de' &&
                (cls.startsWith('0x0300') || cls.startsWith('0x0302'))) {
                enumerator.close(null);
                return name;
            }
        }
    } catch (e) {
        // ignore
    }

    if (enumerator) {
        try {
            enumerator.close(null);
        } catch (e) {
            // ignore
        }
    }

    return '';
}

const DgpuToggle = GObject.registerClass(
class DgpuToggle extends QuickToggle {
    _init() {
        super._init({
            title: '独显',
            iconName: 'video-display-symbolic',
        });

        this.toggle_mode = true;
        this.checked = false;
        this._busy = false;
        this._timeoutId = 0;

        this.connect('clicked', () => this._onClicked());
        this._sync();

        this._timeoutId = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 2, () => {
            this._sync();
            return GLib.SOURCE_CONTINUE;
        });
    }

    destroy() {
        if (this._timeoutId) {
            GLib.source_remove(this._timeoutId);
            this._timeoutId = 0;
        }
        super.destroy();
    }

    _sync() {
        if (this._busy)
            return;

        const mode = readFile(MODE_FILE) || 'on';
        const pci = readPci();
        const power = pci ? readFile(`/sys/bus/pci/devices/${pci}/power_state`) : '';

        if (!pci) {
            this.checked = false;
            this.subtitle = '未找到独显';
            return;
        }

        const on = mode !== 'off';

        this.checked = on;

        if (!on)
            this.subtitle = power === 'D3cold' ? '已关闭' : '已关闭（未断电）';
        else
            this.subtitle = power === 'D3cold' ? '可用 · 已休眠' : '可用 · 使用中';
    }

    async _onClicked() {
        if (this._busy)
            return;

        const wantOn = this.checked;
        this.checked = !wantOn;
        this._busy = true;
        this.subtitle = '切换中…';

        try {
            if (wantOn) {
                const res = await this._run(['on']);
                if (res.code !== 0)
                    Main.notify('独显开关', res.stderr || res.stdout || '开启失败');
                return;
            }

            const list = await this._run(['holders']);
            if (list.code !== 0) {
                Main.notify('独显开关', list.stderr || '无法读取占用进程');
                return;
            }

            const lines = (list.stdout || '').trim().split('\n').filter(l => l.length > 0);
            if (lines.length > 0) {
                const force = await this._confirm(lines);
                if (!force)
                    return;
                const res = await this._run(['off', '--force']);
                if (res.code !== 0)
                    Main.notify('独显开关', res.stderr || '关闭失败');
            } else {
                const res = await this._run(['off']);
                if (res.code !== 0)
                    Main.notify('独显开关', res.stderr || '关闭失败');
            }
        } finally {
            this._busy = false;
            this._sync();
        }
    }

    _run(args) {
        return new Promise(resolve => {
            let proc;
            try {
                proc = Gio.Subprocess.new(
                    ['/usr/bin/pkexec', CTL, ...args],
                    Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
            } catch (e) {
                resolve({code: -1, stdout: '', stderr: String(e)});
                return;
            }

            proc.communicate_utf8_async(null, null, (p, res) => {
                let stdout = '';
                let stderr = '';
                try {
                    [, stdout, stderr] = p.communicate_utf8_finish(res);
                } catch (e) {
                    stderr = String(e);
                }

                let code;
                try {
                    code = p.get_successful() ? 0 : p.get_exit_status();
                } catch (e) {
                    code = -1;
                }

                resolve({code, stdout: stdout ?? '', stderr: stderr ?? ''});
            });
        });
    }

    _confirm(lines) {
        return new Promise(resolve => {
            let decided = false;
            const dialog = new ModalDialog.ModalDialog({styleClass: 'dgpu-confirm-dialog'});
            const box = new St.BoxLayout({vertical: true, style_class: 'dgpu-confirm-box'});

            box.add_child(new St.Label({
                text: '以下进程正在使用独显：',
                style_class: 'dgpu-confirm-title',
            }));

            const list = new St.Label({
                text: lines.join('\n'),
                style_class: 'dgpu-confirm-list',
            });
            list.clutter_text.line_wrap = true;
            box.add_child(list);

            box.add_child(new St.Label({text: '强制关闭可能让它们报错或崩溃。'}));
            dialog.contentLayout.add_child(box);

            dialog.addButton({
                label: '取消',
                action: () => {
                    decided = true;
                    dialog.close();
                    resolve(false);
                },
            });
            dialog.addButton({
                label: '强制关闭',
                action: () => {
                    decided = true;
                    dialog.close();
                    resolve(true);
                },
            });

            dialog.connect('destroy', () => {
                if (!decided)
                    resolve(false);
            });

            dialog.open();
        });
    }
});

const DgpuIndicator = GObject.registerClass(
class DgpuIndicator extends SystemIndicator {
    _init() {
        super._init();
        this._toggle = new DgpuToggle();
        this.quickSettingsItems.push(this._toggle);
    }

    destroy() {
        this._toggle?.destroy();
        this._toggle = null;
        super.destroy();
    }
});

export default class DgpuExtension extends Extension {
    enable() {
        console.log('dgpu-toggle: enabling');
        this._indicator = new DgpuIndicator();
        Main.panel.statusArea.quickSettings.addExternalIndicator(this._indicator);
    }

    disable() {
        console.log('dgpu-toggle: disabling');
        this._indicator?.destroy();
        this._indicator = null;
    }
}
