// The settings window: which tools to show, how often to refresh, and how the account is shown.

import Adw from 'gi://Adw';
import Gio from 'gi://Gio';
import Gtk from 'gi://Gtk';

import {ExtensionPreferences} from 'resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js';

import {locate, loginShellPath, processEnvironment, searchDirectories} from './probes/locate.js';
import {loadProviders} from './profile/catalog.js';
import {Context} from './script/index.js';
import {ACCOUNT_DISPLAYS, REFRESH_INTERVALS, intervalText} from './usage/formatting.js';

const ACCOUNT_DISPLAY_TEXTS = ['Show in full', 'Hide most characters', 'Do not show'];

function comboRow(title, subtitle, texts, selected, onSelected) {
    const row = new Adw.ComboRow({title, subtitle, model: Gtk.StringList.new(texts), selected});
    row.connect('notify::selected', () => onSelected(row.selected));
    return row;
}

export default class HeadroomPreferences extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const settings = this.getSettings();
        const page = new Adw.PreferencesPage();
        window.add(page);

        const tools = new Adw.PreferencesGroup({
            title: 'Tools',
            description: 'Tools that are turned off are hidden and never asked for their usage.',
        });
        page.add(tools);
        const cancellable = new Gio.Cancellable();
        window.connect('close-request', () => {
            cancellable.cancel();
            return false;
        });
        this._addTools(tools, settings, cancellable).catch(error => {
            if (!cancellable.is_cancelled())
                tools.add(new Adw.ActionRow({title: 'The provider scripts could not be loaded', subtitle: `${error.message}`}));
        });

        const refresh = new Adw.PreferencesGroup({title: 'Refresh'});
        page.add(refresh);
        // A value set by hand that is not among the choices shows as the default.
        const interval = REFRESH_INTERVALS.indexOf(settings.get_int('refresh-interval-minutes'));
        refresh.add(comboRow(
            'Refresh automatically', '',
            REFRESH_INTERVALS.map(intervalText), interval < 0 ? REFRESH_INTERVALS.indexOf(5) : interval,
            selected => settings.set_int('refresh-interval-minutes', REFRESH_INTERVALS[selected])));
        const onOpen = new Adw.SwitchRow({
            title: 'Refresh when opened',
            subtitle: 'Refresh data older than two minutes when the panel is opened.',
        });
        settings.bind('refresh-on-open', onOpen, 'active', Gio.SettingsBindFlags.DEFAULT);
        refresh.add(onOpen);

        const privacy = new Adw.PreferencesGroup({title: 'Privacy'});
        page.add(privacy);
        privacy.add(comboRow(
            'Account', 'How the signed-in account, usually an email address, is shown in the panel.',
            ACCOUNT_DISPLAY_TEXTS, Math.max(ACCOUNT_DISPLAYS.indexOf(settings.get_string('account-display')), 0),
            selected => settings.set_string('account-display', ACCOUNT_DISPLAYS[selected])));
    }

    /** One switch per provider script; a tool whose CLI is not installed says so. */
    async _addTools(group, settings, cancellable) {
        const environment = processEnvironment();
        const context = new Context();
        cancellable.connect(() => context.cancel());
        const [providers, shellPath] = await Promise.all([
            loadProviders(this.dir.get_child('core'), cancellable),
            loginShellPath(environment, context),
        ]);
        const directories = searchDirectories(environment, shellPath === null ? [] : [shellPath]);
        for (const provider of providers) {
            const installed = await locate(provider.binary, provider.overrideEnv, environment, directories) !== null;
            if (cancellable.is_cancelled())
                return;
            const row = new Adw.SwitchRow({
                title: provider.name,
                subtitle: installed ? '' : `The ${provider.binary} command was not found, so this tool is hidden.`,
                active: !settings.get_strv('disabled-providers').includes(provider.id),
            });
            row.connect('notify::active', () => {
                const disabled = settings.get_strv('disabled-providers').filter(id => id !== provider.id);
                if (!row.active)
                    disabled.push(provider.id);
                settings.set_strv('disabled-providers', disabled);
            });
            group.add(row);
        }
    }
}
