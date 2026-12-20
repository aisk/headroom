// Headroom for GNOME Shell: a panel button that shows how much quota is left in AI coding CLIs.
//
// The usage of each CLI is read by the shared provider scripts (core/), run by the Headroom Script
// interpreter in script/ with the probes in probes/.

import Gio from 'gi://Gio';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

import {locate, loginShellPath, processEnvironment, searchDirectories} from './probes/locate.js';
import {fetch, loadProviders} from './profile/catalog.js';
import {displayText} from './profile/profile.js';
import {Context} from './script/index.js';
import {Indicator} from './ui/indicator.js';
import {UsageMonitor} from './usage/monitor.js';

// Opening the menu refreshes data older than this many seconds.
const OPEN_MAX_AGE = 120;

export default class HeadroomExtension extends Extension {
    enable() {
        this._settings = this.getSettings();
        this._cancellable = new Gio.Cancellable();
        this._monitor = null;
        this._message = 'Loading…';

        this._indicator = new Indicator({
            onOpen: () => {
                if (this._settings.get_boolean('refresh-on-open'))
                    this._monitor?.refreshAll({maxAge: OPEN_MAX_AGE});
            },
            onRefresh: () => this._monitor?.refreshAll({manual: true}),
            onSettings: () => this.openPreferences(),
        });
        Main.panel.addToStatusArea(this.uuid, this._indicator);
        this._showContent();

        this._settingsChanged = this._settings.connect('changed', (_settings, key) => this._applySetting(key));
        const cancellable = this._cancellable;
        this._start(cancellable).catch(error => {
            if (!cancellable.is_cancelled())
                console.error(`Headroom: ${error}`);
        });
    }

    disable() {
        this._cancellable.cancel();
        this._cancellable = null;
        this._settings.disconnect(this._settingsChanged);
        this._settingsChanged = null;
        this._settings = null;
        this._monitor?.dispose();
        this._monitor = null;
        this._indicator.destroy();
        this._indicator = null;
    }

    /** Loads the provider scripts and starts refreshing. */
    async _start(cancellable) {
        const environment = processEnvironment();
        // Script errors and what scripts log can be read in the journal when this is set for the session.
        const log = environment.get('HEADROOM_DEBUG') === '1'
            ? (provider, message) => console.log(`Headroom [${provider.id}] ${displayText(message)}`)
            : null;

        // Stops the login shell when the extension is disabled meanwhile.
        const starting = new Context();
        const stop = cancellable.connect(() => starting.cancel());
        let providers;
        let shellPath;
        try {
            // The scripts are only ever read from inside the extension (PROFILE.md §1).
            [providers, shellPath] = await Promise.all([
                loadProviders(this.dir.get_child('core'), cancellable),
                loginShellPath(environment, starting),
            ]);
        } catch (error) {
            if (cancellable.is_cancelled())
                return;
            this._message = `Headroom could not load its provider scripts: ${displayText(error.message)}`;
            this._showContent();
            throw error;
        } finally {
            cancellable.disconnect(stop);
        }
        if (cancellable.is_cancelled())
            return;

        const directories = searchDirectories(environment, shellPath === null ? [] : [shellPath]);
        this._monitor = new UsageMonitor(providers, {
            fetch: (provider, context) => fetch(provider, context, {environment, directories}),
            isInstalled: async provider =>
                await locate(provider.binary, provider.overrideEnv, environment, directories) !== null,
            onStateChanged: () => this._showContent(),
            log,
        });
        this._message = null;
        const disabled = this._settings.get_strv('disabled-providers');
        for (const state of this._monitor.providers)
            state.isEnabled = !disabled.includes(state.id);
        this._showContent();
        this._applySetting('refresh-interval-minutes');
        // Without automatic refreshes there is still something to show after logging in.
        if (this._monitor.interval === null)
            this._monitor.refreshAll();
    }

    _applySetting(key) {
        if (key === 'account-display') {
            this._showContent();
        } else if (key === 'refresh-interval-minutes') {
            const minutes = this._settings.get_int('refresh-interval-minutes');
            this._monitor?.setInterval(minutes > 0 ? minutes * 60 : null);
        } else if (key === 'disabled-providers' && this._monitor !== null) {
            const disabled = this._settings.get_strv('disabled-providers');
            for (const state of this._monitor.providers)
                this._monitor.setEnabled(state, !disabled.includes(state.id));
        }
    }

    _showContent() {
        this._indicator?.setContent({
            states: this._monitor?.providers ?? [],
            message: this._message,
            accountDisplay: this._settings.get_string('account-display'),
        });
    }
}
