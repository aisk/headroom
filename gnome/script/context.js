// The context of one call from the host (SPEC §6.3): clock, local time zone, log, effectful function
// implementations and cancellation.

export class Context {
    /**
     * @param {object} [options]
     * @param {Map<string, Function>|object} [options.functions] implementations of effectful host
     *   functions for this call, by name
     * @param {() => number} [options.now] the clock, in seconds since the Unix epoch
     * @param {*} [options.zone] the local time zone, as the host's own functions understand it
     * @param {(message: string) => void} [options.log]
     * @param {() => (Promise<void>|void)} [options.pause] called every so often during a long
     *   evaluation, so the host can let other work run
     */
    constructor({functions = null, now = null, zone = null, log = null, pause = null} = {}) {
        this.functions = functions instanceof Map ? new Map(functions) : new Map(Object.entries(functions ?? {}));
        this.now = now ?? (() => Date.now() / 1000);
        this.zone = zone;
        this.log = log;
        this.pause = pause;
        this._cancelled = false;
        this._listeners = new Set();
    }

    /** Stops the call at its next element, and tells whoever is waiting for something outside it. */
    cancel() {
        if (this._cancelled)
            return;
        this._cancelled = true;
        const listeners = [...this._listeners];
        this._listeners.clear();
        for (const listener of listeners) {
            try {
                listener();
            } catch {
                // One listener's failure must not keep the others from stopping.
            }
        }
    }

    isCancelled() {
        return this._cancelled;
    }

    /**
     * Calls `listener` once when the call is cancelled (at once when it already is).
     * @returns {() => void} removes the listener
     */
    onCancel(listener) {
        if (this._cancelled) {
            listener();
            return () => {};
        }
        this._listeners.add(listener);
        return () => this._listeners.delete(listener);
    }
}
