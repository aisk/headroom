// The panel button: the status icon, and the menu with the usage panel.

import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';

import * as formatting from '../usage/formatting.js';
import {StatusIcon} from './icon.js';
import {UsagePanel} from './panel.js';

// Seconds between updates of relative texts ("Resets in 2h") while the menu is open.
const TEXT_INTERVAL = 30;
// Room kept for the top bar, the header and the menu's own padding, in logical pixels.
const RESERVED_HEIGHT = 140;

export const Indicator = GObject.registerClass(
class HeadroomIndicator extends PanelMenu.Button {
    /**
     * @param {object} actions
     * @param {() => void} actions.onOpen the menu was opened
     * @param {() => void} actions.onRefresh Refresh was clicked
     * @param {() => void} actions.onSettings Settings was clicked
     */
    _init({onOpen, onRefresh, onSettings}) {
        super._init(0.5, 'Headroom');
        this._content = {states: [], message: 'Loading…', accountDisplay: 'full'};
        this._textTimer = 0;

        this._icon = new StatusIcon({y_align: Clutter.ActorAlign.CENTER});
        this.add_child(this._icon);

        this._panel = new UsagePanel({
            onRefresh,
            onSettings: () => {
                this.menu.close();
                onSettings();
            },
        });
        // Not a menu item: nothing here is one thing to activate.
        this.menu.box.add_child(this._panel);

        this.menu.connect('open-state-changed', (_menu, isOpen) => {
            this._stopTextTimer();
            if (!isOpen)
                return;
            this._fitToScreen();
            this._panel.setContent(this._content);
            this._textTimer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, TEXT_INTERVAL, () => {
                this._panel.setContent(this._content);
                return GLib.SOURCE_CONTINUE;
            });
            onOpen();
        });
        this.connect('destroy', () => this._stopTextTimer());
        this._update();
    }

    /**
     * @param {object} content
     * @param {import('../usage/monitor.js').ProviderState[]} content.states
     * @param {?string} content.message shown when there are no states, e.g. while the scripts load
     * @param {string} content.accountDisplay
     */
    setContent(content) {
        this._content = content;
        this._update();
    }

    _update() {
        const {states} = this._content;
        this._icon.setBars(formatting.statusBars(states));
        this.accessible_name = formatting.statusSummary(states);
        // The cards are only kept up to date while someone can see them.
        if (this.menu.isOpen)
            this._panel.setContent(this._content);
    }

    _fitToScreen() {
        const workArea = Main.layoutManager.getWorkAreaForMonitor(Main.layoutManager.findIndexForActor(this));
        const scale = St.ThemeContext.get_for_stage(global.stage).scale_factor;
        this._panel.setMaxHeight(workArea.height / scale - RESERVED_HEIGHT);
    }

    _stopTextTimer() {
        if (this._textTimer !== 0)
            GLib.Source.remove(this._textTimer);
        this._textTimer = 0;
    }
});
