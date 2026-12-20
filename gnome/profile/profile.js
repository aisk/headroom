// The Headroom profile `headroom/1` (core/PROFILE.md): host functions, provider modules and results.

import GLib from 'gi://GLib';

import {Cancelled, Engine, ScriptError, ScriptFunction, scalarLength, scalarSlice, time, typeName}
    from '../script/index.js';
import {parseReset} from './resets.js';
import {localZone} from './zones.js';

export const PROFILE = 'headroom/1';
/** Seconds a fetch may take (PROFILE.md §8). */
export const FETCH_DEADLINE = 180;

export const PROBE_NAMES = [
    'grok-version', 'grok-usage', 'agy-version', 'agy-usage',
    'claude-version', 'claude-auth-status', 'claude-usage', 'codex-usage',
];

function parseResetFunction(call) {
    const context = call.context;
    const now = context !== null ? context.now() : Date.now() / 1000;
    const zone = context?.zone ?? localZone();
    const seconds = parseReset(call.string(0), now, zone);
    return seconds === null ? null : time.formatTime(seconds);
}

/**
 * An engine with the profile's host functions and prelude.
 * @param {Uint8Array} prelude the contents of `prelude.xml`
 */
export function createEngine(prelude) {
    const engine = new Engine(PROFILE);
    engine.register('parse-reset', 1, 1, parseResetFunction);
    // Each fetch supplies the probes through its context.
    for (const name of PROBE_NAMES)
        engine.register(name, 0, 0, null, {effectful: true});
    engine.loadPrelude(prelude, 'prelude.xml');
    return engine;
}

// MARK: - Provider modules (PROFILE.md §2)

const PROVIDER_KEYS = new Set(['id', 'name', 'binary', 'override-env', 'pause-when-signed-out']);

/**
 * @typedef {object} Provider
 * @property {string} id
 * @property {string} name
 * @property {string} binary
 * @property {?string} overrideEnv
 * @property {boolean} pauseWhenSignedOut
 * @property {import('../script/index.js').Module} module
 */

/**
 * Loads a provider module and checks what it binds.
 * @returns {Provider}
 */
export function loadProvider(engine, data, file) {
    const module = engine.load(data, file);
    const fail = message => ScriptError.script(`${file}: ${message}`);

    if (!module.has('provider') || !module.has('fetch'))
        throw fail('a provider module binds provider and fetch');
    const metadata = module.get('provider');
    if (!(metadata instanceof Map))
        throw fail('provider must be a map');
    for (const key of metadata.keys()) {
        if (!PROVIDER_KEYS.has(key))
            throw fail(`unknown provider key ${key}`);
    }
    for (const key of ['id', 'name', 'binary']) {
        if (typeof metadata.get(key) !== 'string')
            throw fail(`provider needs a string ${key}`);
    }
    const overrideEnv = metadata.get('override-env') ?? null;
    if (overrideEnv !== null && typeof overrideEnv !== 'string')
        throw fail('override-env must be a string');
    const pause = metadata.get('pause-when-signed-out') ?? null;
    if (pause !== null && typeof pause !== 'boolean')
        throw fail('pause-when-signed-out must be a bool');
    const fetch = module.get('fetch');
    if (!(fetch instanceof ScriptFunction) || fetch.builtin !== null || fetch.params.length > 0)
        throw fail('fetch must be a function without parameters');
    return {
        id: metadata.get('id'),
        name: metadata.get('name'),
        binary: metadata.get('binary'),
        overrideEnv,
        pauseWhenSignedOut: pause === true,
        module,
    };
}

// MARK: - Results (PROFILE.md §3)

export const MAX_TEXT = 500;
const SPACING = /[\t\n\r]/g;
// Other control characters (C0, DEL, C1) and bidirectional overrides could reorder or hide text.
const UNSAFE = /[\u0000-\u001f\u007f-\u009f؜‎‏‪-‮⁦-⁩]/g;

/**
 * Text from a CLI made safe to show: tabs and line breaks become spaces, other control characters
 * become `?`, and it is cut to MAX_TEXT characters (PROFILE.md §3).
 */
export function displayText(text) {
    const safe = text.replace(SPACING, ' ').replace(UNSAFE, '?');
    return scalarLength(safe) <= MAX_TEXT ? safe : `${scalarSlice(safe, 0, MAX_TEXT - 1)}…`;
}

/**
 * @typedef {object} UsageWindow
 * @property {string} label
 * @property {number} used percent, 0–100
 * @property {?string} group
 * @property {?number} resetsAt seconds since the epoch
 * @property {?string} resetText
 */

/**
 * @typedef {object} Snapshot
 * @property {number} fetchedAt seconds since the epoch
 * @property {UsageWindow[]} windows
 * @property {?string} account
 * @property {?string} plan
 * @property {?string} note
 */

/** A provider's failure as the frontend shows it. */
export class UsageError extends Error {
    constructor(message, signIn = false) {
        super(displayText(message));
        this.name = 'UsageError';
        this.signIn = signIn;
    }
}

function checkKeys(entries, allowed, what) {
    for (const key of entries.keys()) {
        if (!allowed.has(key))
            throw ScriptError.script(`unknown ${what} key ${key}`);
    }
}

function optionalString(entries, key) {
    const value = entries.get(key) ?? null;
    if (value === null)
        return null;
    if (typeof value === 'string')
        return displayText(value);
    throw ScriptError.script(`${key} must be a string or null, not ${typeName(value)}`);
}

const WINDOW_KEYS = new Set(['label', 'used', 'group', 'resets-at', 'reset-text']);
const RESULT_KEYS = new Set(['windows', 'account', 'plan', 'note']);

function usageWindow(entries) {
    checkKeys(entries, WINDOW_KEYS, 'window');
    const label = entries.get('label');
    const used = entries.get('used');
    if (typeof label !== 'string')
        throw ScriptError.script('a window needs a string label');
    if (typeof used !== 'number')
        throw ScriptError.script('a window needs a number used');
    let resetsAt = null;
    const text = optionalString(entries, 'resets-at');
    if (text !== null) {
        resetsAt = time.parseTime(text);
        if (resetsAt === null)
            throw ScriptError.script(`resets-at must be YYYY-MM-DDTHH:MM:SSZ, not ${text}`);
    }
    return {
        label: displayText(label),
        used: Math.min(Math.max(used, 0), 100),
        group: optionalString(entries, 'group'),
        resetsAt,
        resetText: optionalString(entries, 'reset-text'),
    };
}

/**
 * Checks and converts the value `fetch` returned.
 * @returns {Snapshot}
 */
export function snapshot(value, fetchedAt) {
    if (!(value instanceof Map))
        throw ScriptError.script(`fetch must return a map, not ${typeName(value)}`);
    checkKeys(value, RESULT_KEYS, 'result');
    const windows = [];
    const items = value.get('windows') ?? null;
    if (Array.isArray(items)) {
        for (const item of items) {
            if (!(item instanceof Map))
                throw ScriptError.script('a window must be a map');
            windows.push(usageWindow(item));
        }
    } else if (items !== null) {
        throw ScriptError.script('windows must be a list');
    }
    return {
        fetchedAt,
        windows,
        account: optionalString(value, 'account'),
        plan: optionalString(value, 'plan'),
        note: optionalString(value, 'note'),
    };
}

/** The failure of a provider whose fetch outlived the deadline (PROFILE.md §8). */
export function deadlineMessage(name) {
    return `${name} did not finish its usage check within ${FETCH_DEADLINE}s.`;
}

/**
 * Calls the provider's fetch with the fetch deadline and converts the result.
 *
 * The promise is rejected with a UsageError when the provider failed or ran into the deadline, and with
 * Cancelled when the context was cancelled from outside.
 * @param {Provider} provider
 * @param {import('../script/index.js').Context} context
 * @param {number} [deadline] seconds
 * @returns {Promise<Snapshot>}
 */
export async function fetchSnapshot(provider, context, deadline = FETCH_DEADLINE) {
    let timedOut = false;
    let timer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, deadline * 1000, () => {
        timer = 0;
        timedOut = true;
        context.cancel();
        return GLib.SOURCE_REMOVE;
    });
    try {
        const value = await provider.module.call('fetch', [], context);
        return snapshot(value, context.now());
    } catch (error) {
        if (error instanceof ScriptError) {
            if (error.kind === 'script')
                context.log?.(error.message);
            throw new UsageError(error.message, error.kind === 'sign-in');
        }
        if (error instanceof Cancelled && timedOut)
            throw new UsageError(deadlineMessage(provider.name));
        throw error;
    } finally {
        if (timer !== 0)
            GLib.Source.remove(timer);
    }
}
