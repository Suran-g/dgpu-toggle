import Clutter from 'gi://Clutter';
import GObject from 'gi://GObject';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as ModalDialog from 'resource:///org/gnome/shell/ui/modalDialog.js';
import {Extension, gettext as _} from 'resource:///org/gnome/shell/extensions/extension.js';
import {QuickToggle, SystemIndicator} from 'resource:///org/gnome/shell/ui/quickSettings.js';

const CTL = '/usr/local/bin/dgpu-ctl';
const MODE_FILE = '/var/lib/dgpu-ctl/mode';
const PCI_FILE = '/var/lib/dgpu-ctl/pci';
const PCI_DEVICES_DIR = '/sys/bus/pci/devices';

function loadTextFile(path, cancellable) {
    return new Promise(resolve => {
        if (cancellable?.is_cancelled()) {
            resolve('');
            return;
        }

        const file = Gio.File.new_for_path(path);
        file.load_contents_async(cancellable, (source, res) => {
            try {
                const [, contents] = source.load_contents_finish(res);
                resolve(new TextDecoder().decode(contents).trim());
            } catch (e) {
                resolve('');
            }
        });
    });
}

const DgpuToggle = GObject.registerClass(
class DgpuToggle extends QuickToggle {
    _init() {
        super._init({
            title: _('dGPU'),
            iconName: 'video-display-symbolic',
        });

        this.toggle_mode = true;
        this.checked = false;
        this._busy = false;
        this._destroyed = false;
        this._timeoutId = 0;
        this._clickedId = 0;

        this._pciPath = '';
        this._syncInFlight = false;
        this._syncCancellable = null;

        this._cancellable = null;
        this._proc = null;

        this._dialog = null;
        this._dialogDestroyId = 0;
        this._dialogResolve = null;

        this._clickedId = this.connect('clicked', () => this._onClicked());
        this._sync();

        this._timeoutId = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 2, () => {
            this._sync();
            return GLib.SOURCE_CONTINUE;
        });
    }

    destroy() {
        if (this._destroyed)
            return;
        this._destroyed = true;

        if (this._timeoutId) {
            GLib.Source.remove(this._timeoutId);
            this._timeoutId = 0;
        }

        if (this._clickedId) {
            this.disconnect(this._clickedId);
            this._clickedId = 0;
        }

        this._finishDialog(false, true);

        if (this._syncCancellable) {
            this._syncCancellable.cancel();
            this._syncCancellable = null;
        }

        if (this._cancellable) {
            this._cancellable.cancel();
            this._cancellable = null;
        }

        if (this._proc) {
            const proc = this._proc;
            this._proc = null;
            try {
                if (!proc.get_if_exited())
                    proc.force_exit();
            } catch (e) {
                // The process may have already exited.
            }
        }

        super.destroy();
    }

    _sync() {
        if (this._destroyed || this._busy || this._syncInFlight)
            return;

        this._syncInFlight = true;
        const cancellable = new Gio.Cancellable();
        this._syncCancellable = cancellable;

        this._readStatus(cancellable)
            .catch(e => {
                if (!this._destroyed)
                    console.debug(`dgpu-toggle: failed to read status: ${e}`);
            })
            .finally(() => {
                if (this._syncCancellable === cancellable)
                    this._syncCancellable = null;
                this._syncInFlight = false;
            });
    }

    async _readStatus(cancellable) {
        const mode = (await loadTextFile(MODE_FILE, cancellable)) || 'on';
        if (this._destroyed || this._busy)
            return;
        const pci = await this._resolvePci(cancellable);
        if (this._destroyed || this._busy)
            return;

        if (!pci) {
            this.checked = false;
            this.subtitle = _('No discrete GPU found');
            return;
        }

        const power = await loadTextFile(`${PCI_DEVICES_DIR}/${pci}/power_state`, cancellable);
        if (this._destroyed || this._busy)
            return;

        const on = mode !== 'off';
        this.checked = on;

        if (!on)
            this.subtitle = power === 'D3cold' ? _('Off') : _('Off (not powered down)');
        else
            this.subtitle = power === 'D3cold' ? _('Available · suspended') : _('Available · in use');
    }

    async _resolvePci(cancellable) {
        if (this._pciPath)
            return this._pciPath;

        const fromFile = await loadTextFile(PCI_FILE, cancellable);
        if (this._destroyed || cancellable.is_cancelled())
            return '';
        if (fromFile) {
            this._pciPath = fromFile;
            return fromFile;
        }

        let enumerator = null;
        try {
            const dir = Gio.File.new_for_path(PCI_DEVICES_DIR);
            enumerator = await new Promise((resolve, reject) => {
                dir.enumerate_children_async(
                    'standard::name', Gio.FileQueryInfoFlags.NONE,
                    GLib.PRIORITY_DEFAULT, cancellable, (source, res) => {
                        try {
                            resolve(source.enumerate_children_finish(res));
                        } catch (e) {
                            reject(e);
                        }
                    });
            });

            while (true) {
                if (this._destroyed || cancellable.is_cancelled())
                    return '';

                const info = await new Promise((resolve, reject) => {
                    enumerator.next_files_async(
                        1, GLib.PRIORITY_DEFAULT, cancellable, (source, res) => {
                            try {
                                const infos = source.next_files_finish(res);
                                resolve(infos?.length ? infos[0] : null);
                            } catch (e) {
                                reject(e);
                            }
                        });
                });
                if (!info)
                    break;

                const name = info.get_name();
                const vendor = await loadTextFile(
                    `${PCI_DEVICES_DIR}/${name}/vendor`, cancellable);
                const cls = await loadTextFile(
                    `${PCI_DEVICES_DIR}/${name}/class`, cancellable);
                if (this._destroyed || cancellable.is_cancelled())
                    return '';
                if (vendor === '0x10de' &&
                    (cls.startsWith('0x0300') || cls.startsWith('0x0302'))) {
                    this._pciPath = name;
                    return name;
                }
            }
        } catch (e) {
            // Missing or unreadable sysfs entries are handled as "no dGPU".
        } finally {
            if (enumerator) {
                try {
                    await new Promise(resolve => {
                        enumerator.close_async(
                            GLib.PRIORITY_DEFAULT, cancellable, (source, res) => {
                                try {
                                    source.close_finish(res);
                                } catch (e) {
                                    // Ignore close errors on cancellation.
                                }
                                resolve();
                            });
                    });
                } catch (e) {
                    // Ignore close errors.
                }
            }
        }

        return '';
    }

    async _onClicked() {
        if (this._busy || this._destroyed)
            return;

        const wantOn = this.checked;
        this.checked = !wantOn;
        this._busy = true;
        this.subtitle = _('Switching…');

        try {
            if (wantOn) {
                const res = await this._run(['on']);
                if (this._destroyed)
                    return;
                if (res.code !== 0) {
                    this._logFailure('enable', res);
                    Main.notify(_('dGPU Toggle'), _('Failed to enable'));
                }
                return;
            }

            const list = await this._run(['holders']);
            if (this._destroyed)
                return;
            if (list.code !== 0) {
                this._logFailure('holders', list);
                Main.notify(_('dGPU Toggle'), _('Could not read processes using the GPU'));
                return;
            }

            const lines = (list.stdout || '').trim().split('\n').filter(l => l.length > 0);
            if (lines.length > 0) {
                const force = await this._confirm(lines);
                if (this._destroyed || !force)
                    return;
                const res = await this._run(['off', '--force']);
                if (this._destroyed)
                    return;
                if (res.code !== 0) {
                    this._logFailure('disable', res);
                    Main.notify(_('dGPU Toggle'), _('Failed to disable'));
                }
            } else {
                const res = await this._run(['off']);
                if (this._destroyed)
                    return;
                if (res.code !== 0) {
                    this._logFailure('disable', res);
                    Main.notify(_('dGPU Toggle'), _('Failed to disable'));
                }
            }
        } finally {
            if (!this._destroyed) {
                this._busy = false;
                this._sync();
            }
        }
    }

    _logFailure(operation, res) {
        const raw = (res.stderr || res.stdout || '').trim();
        if (raw)
            console.debug(`dgpu-toggle: ${operation} failed (code ${res.code}): ${raw}`);
        else
            console.debug(`dgpu-toggle: ${operation} failed (code ${res.code})`);
    }

    _run(args) {
        return new Promise(resolve => {
            if (this._destroyed) {
                resolve({code: -1, stdout: '', stderr: ''});
                return;
            }

            let settled = false;
            const cancellable = new Gio.Cancellable();

            const finish = (code, stdout, stderr) => {
                if (settled)
                    return;
                settled = true;
                if (!this._destroyed && this._cancellable === cancellable)
                    this._cancellable = null;
                resolve({code, stdout: stdout ?? '', stderr: stderr ?? ''});
            };

            let proc;
            try {
                proc = Gio.Subprocess.new(
                    ['/usr/bin/pkexec', CTL, ...args],
                    Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
            } catch (e) {
                finish(-1, '', String(e));
                return;
            }

            this._cancellable = cancellable;
            this._proc = proc;

            try {
                proc.communicate_utf8_async(null, cancellable, (p, res) => {
                    if (!this._destroyed && this._proc === proc)
                        this._proc = null;

                    let stdout = '';
                    let stderr = '';
                    let code = -1;
                    try {
                        [, stdout, stderr] = p.communicate_utf8_finish(res);
                    } catch (e) {
                        stderr = String(e);
                    }
                    try {
                        if (p.get_if_exited())
                            code = p.get_successful() ? 0 : p.get_exit_status();
                    } catch (e) {
                        code = -1;
                    }
                    if (cancellable.is_cancelled())
                        code = -1;

                    finish(code, stdout, stderr);
                });
            } catch (e) {
                if (!this._destroyed && this._proc === proc)
                    this._proc = null;
                try {
                    if (!proc.get_if_exited())
                        proc.force_exit();
                } catch (exitError) {
                    // Ignore errors when terminating the process.
                }
                finish(-1, '', String(e));
            }
        });
    }

    _confirm(lines) {
        return new Promise(resolve => {
            if (this._destroyed) {
                resolve(false);
                return;
            }

            const dialog = new ModalDialog.ModalDialog({styleClass: 'dgpu-confirm-dialog'});
            const box = new St.BoxLayout({
                orientation: Clutter.Orientation.VERTICAL,
                style_class: 'dgpu-confirm-box',
            });

            box.add_child(new St.Label({
                text: _('The following processes are using the discrete GPU:'),
                style_class: 'dgpu-confirm-title',
            }));

            const list = new St.Label({
                text: lines.join('\n'),
                style_class: 'dgpu-confirm-list',
            });
            list.clutter_text.line_wrap = true;
            box.add_child(list);

            box.add_child(new St.Label({
                text: _('Continuing to disable will not terminate these processes; their open device handles will remain until the programs exit, and the affected programs may report errors. Closing them manually first is recommended.'),
            }));
            dialog.contentLayout.add_child(box);

            this._dialog = dialog;
            this._dialogResolve = resolve;

            dialog.addButton({
                label: _('Cancel'),
                action: () => this._finishDialog(false, true),
            });
            dialog.addButton({
                label: _('Continue disabling'),
                action: () => this._finishDialog(true, true),
            });

            this._dialogDestroyId = dialog.connect('destroy', () => {
                this._dialogDestroyId = 0;
                if (this._dialog === dialog)
                    this._finishDialog(false, false);
            });

            dialog.open();
        });
    }

    _finishDialog(result, closeDialog) {
        const dialog = this._dialog;
        const resolve = this._dialogResolve;
        if (!dialog || !resolve)
            return;

        this._dialog = null;
        this._dialogResolve = null;

        if (this._dialogDestroyId) {
            const id = this._dialogDestroyId;
            this._dialogDestroyId = 0;
            try {
                dialog.disconnect(id);
            } catch (e) {
                // The dialog may already be destroyed.
            }
        }

        if (closeDialog) {
            try {
                dialog.close();
            } catch (e) {
                // Ignore errors from an already closing dialog.
            }
        }

        resolve(result);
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
        this._indicator = new DgpuIndicator();
        Main.panel.statusArea.quickSettings.addExternalIndicator(this._indicator);
    }

    disable() {
        this._indicator?.destroy();
        this._indicator = null;
    }
}
