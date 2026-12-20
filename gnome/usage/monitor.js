// Periodically refreshes every enabled provider. Refreshes of the same provider never overlap.

import GLib from 'gi://GLib';

import {UsageError} from '../profile/profile.js';
import {Cancelled, Context} from '../script/index.js';

/** What is known about one provider. */
export class ProviderState {
    /** @param {import('../profile/profile.js').Provider} provider */
    constructor(provider) {
        this.provider = provider;
        /** @type {?import('../profile/profile.js').Snapshot} */
        this.snapshot = null;
        /** @type {?string} */
        this.error = null;
        // The last refresh found the CLI signed out or its credentials expired.
        this.needsSignIn = false;
        this.isRefreshing = false;
        this.isInstalled = true;
        // Turned off by the user: never polled and not shown.
        this.isEnabled = true;
        /** @type {?number} seconds on the monotonic clock */
        this.lastAttempt = null;
    }

    get id() {
        return this.provider.id;
    }

    /** Automatic refreshes are suspended until the user refreshes manually. */
    get isAutoRefreshPaused() {
        return this.needsSignIn && this.provider.pauseWhenSignedOut;
    }
}

// A script runs in slices of this many seconds, so a long one never holds up the main loop.
const SLICE = 0.004;

function monotonic() {
    return GLib.get_monotonic_time() / 1_000_000;
}

/** A `pause` for a Context: lets the main loop run when the current slice is used up. */
function slicer() {
    let started = monotonic();
    return () => {
        if (monotonic() - started < SLICE)
            return undefined;
        return new Promise(resolve => {
            GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
                started = monotonic();
                resolve();
                return GLib.SOURCE_REMOVE;
            });
        });
    };
}

export class UsageMonitor {
    /**
     * @param {import('../profile/profile.js').Provider[]} providers
     * @param {object} host
     * @param {(provider, context: Context) => Promise<import('../profile/profile.js').Snapshot>} host.fetch
     *   rejects with a UsageError when the provider fails
     * @param {(provider) => Promise<boolean>} host.isInstalled
     * @param {(state: ProviderState) => void} [host.onStateChanged] called whenever a provider state changes
     * @param {(provider, message: string) => void} [host.log] the debug log
     */
    constructor(providers, {fetch, isInstalled, onStateChanged = () => {}, log = null}) {
        this.providers = providers.map(provider => new ProviderState(provider));
        this.onStateChanged = onStateChanged;
        /** Seconds between automatic refreshes, or null when only manual refreshes run. */
        this.interval = null;
        this._fetch = fetch;
        this._isInstalled = isInstalled;
        this._log = log;
        this._refreshing = new Set();
        this._contexts = new Set();
        this._timer = 0;
        this._disposed = false;
    }

    /**
     * Starts automatic refreshes, or changes their interval. The first round refreshes providers not
     * attempted within the new interval; null stops automatic refreshes.
     * @param {?number} interval seconds
     */
    setInterval(interval) {
        this._stopTimer();
        this.interval = interval;
        if (interval === null || this._disposed)
            return;
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, interval, () => {
            this.refreshAll();
            return GLib.SOURCE_CONTINUE;
        });
        // After an interval change, data that is still fresh under the new interval is kept.
        this.refreshAll({maxAge: interval});
    }

    _stopTimer() {
        if (this._timer !== 0)
            GLib.Source.remove(this._timer);
        this._timer = 0;
    }

    /**
     * Turns a provider on or off. A provider turned on is refreshed if its data is stale; the promise
     * settles after that refresh.
     */
    async setEnabled(state, enabled) {
        if (state.isEnabled === enabled)
            return;
        state.isEnabled = enabled;
        this.onStateChanged(state);
        if (enabled)
            await this.refresh(state, {maxAge: this.interval});
    }

    /**
     * @param {object} [options]
     * @param {?number} [options.maxAge] skip providers attempted more recently than this many seconds
     * @param {boolean} [options.manual] a user-initiated refresh; also retries providers whose automatic
     *   refresh is paused
     */
    async refreshAll(options = {}) {
        await Promise.all(this.providers.map(state => this.refresh(state, options)));
    }

    async refresh(state, {maxAge = null, manual = false} = {}) {
        if (!state.isEnabled || this._disposed)
            return;
        if (!manual && state.isAutoRefreshPaused)
            return;
        if (maxAge !== null && state.lastAttempt !== null && monotonic() - state.lastAttempt < maxAge)
            return;
        if (this._refreshing.has(state.id))
            return;
        this._refreshing.add(state.id);
        try {
            await this._refresh(state);
        } finally {
            this._refreshing.delete(state.id);
        }
    }

    async _refresh(state) {
        const provider = state.provider;
        let installed = false;
        try {
            installed = await this._isInstalled(provider);
        } catch {
            // Treated as not installed.
        }
        if (this._disposed)
            return;
        state.isInstalled = installed;
        if (!installed) {
            state.error = null;
            state.needsSignIn = false;
            state.snapshot = null;
            state.lastAttempt = monotonic();
            this.onStateChanged(state);
            return;
        }

        state.isRefreshing = true;
        this.onStateChanged(state);

        const log = this._log;
        const context = new Context({pause: slicer(), log: log === null ? null : message => log(provider, message)});
        this._contexts.add(context);
        try {
            state.snapshot = await this._fetch(provider, context);
            state.error = null;
            state.needsSignIn = false;
        } catch (error) {
            if (this._disposed)
                return;
            if (error instanceof UsageError) {
                state.error = error.message;
                state.needsSignIn = error.signIn;
                // The account may have changed or signed out; never keep showing its old quota.
                if (error.signIn)
                    state.snapshot = null;
            } else {
                state.error = error instanceof Cancelled ? 'The usage check was stopped.' : `Unexpected error: ${error?.message ?? error}`;
                state.needsSignIn = false;
                if (!(error instanceof Cancelled))
                    log?.(provider, `${error}\n${error?.stack ?? ''}`);
            }
        } finally {
            this._contexts.delete(context);
        }
        if (this._disposed)
            return;
        state.lastAttempt = monotonic();
        state.isRefreshing = false;
        this.onStateChanged(state);
    }

    /** Stops automatic refreshes and cancels every refresh in flight. */
    dispose() {
        this._disposed = true;
        this._stopTimer();
        for (const context of this._contexts)
            context.cancel();
        this._contexts.clear();
    }
}
