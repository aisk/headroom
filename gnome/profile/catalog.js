// Loading the provider scripts and running fetches.
//
// The scripts come from one folder laid out like the repository's `core` (`prelude.xml`,
// `providers/*.xml`): the copy inside the extension (PROFILE.md §1).

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {ProbeSession} from '../probes/session.js';
import {createEngine, fetchSnapshot, loadProvider} from './profile.js';

Gio._promisify(Gio.File.prototype, 'load_contents_async');
Gio._promisify(Gio.File.prototype, 'enumerate_children_async');
Gio._promisify(Gio.FileEnumerator.prototype, 'next_files_async');
Gio._promisify(Gio.FileEnumerator.prototype, 'close_async');

async function read(file, cancellable) {
    const [contents] = await file.load_contents_async(cancellable);
    return contents;
}

/**
 * Loads the profile and every provider script of a core folder, in alphabetical order of their ids.
 * The promise is rejected with a ScriptError when a script is broken, or with the error of reading it.
 * @param {Gio.File} core
 * @param {?Gio.Cancellable} cancellable
 * @returns {Promise<import('./profile.js').Provider[]>}
 */
export async function loadProviders(core, cancellable = null) {
    const engine = createEngine(await read(core.get_child('prelude.xml'), cancellable));
    const folder = core.get_child('providers');
    const names = [];
    const entries = await folder.enumerate_children_async(
        'standard::name', Gio.FileQueryInfoFlags.NONE, GLib.PRIORITY_DEFAULT, cancellable);
    for (;;) {
        const infos = await entries.next_files_async(64, GLib.PRIORITY_DEFAULT, cancellable);
        if (infos.length === 0)
            break;
        names.push(...infos.map(info => info.get_name()).filter(name => name.endsWith('.xml')));
    }
    await entries.close_async(GLib.PRIORITY_DEFAULT, null);

    const providers = [];
    for (const name of names.sort())
        providers.push(loadProvider(engine, await read(folder.get_child(name), cancellable), name));
    return providers;
}

/**
 * Runs one provider's fetch with a probe session for that context.
 * @param {import('./profile.js').Provider} provider
 * @param {import('../script/index.js').Context} context
 * @param {object} [options] what the probes see, as ProbeSession takes it
 * @returns {Promise<import('./profile.js').Snapshot>}
 */
export async function fetch(provider, context, options = {}) {
    const session = new ProbeSession(context, options);
    for (const [name, probe] of session.functions())
        context.functions.set(name, probe);
    try {
        return await fetchSnapshot(provider, context);
    } finally {
        await session.close();
    }
}
