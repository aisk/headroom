// Tests of refresh behavior and of the texts the panel shows.

import GLib from 'gi://GLib';

import {assert, assertEqual, test} from './harness.js';
import {UsageError} from '../profile/profile.js';
import {Cancelled} from '../script/index.js';
import * as formatting from '../usage/formatting.js';
import {UsageMonitor} from '../usage/monitor.js';

const provider = (id, pauseWhenSignedOut = false) => ({id, name: id.toUpperCase(), binary: id, pauseWhenSignedOut});
const snapshot = (used, extra = {}) => ({
    fetchedAt: 1000, account: null, plan: null, note: null,
    windows: used.map(value => ({label: 'Weekly', used: value, group: null, resetsAt: null, resetText: null})),
    ...extra,
});
const tick = () => new Promise(resolve => GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
    resolve();
    return GLib.SOURCE_REMOVE;
}));

/** A host whose fetches are settled by the test. */
class FakeHost {
    constructor() {
        this.installed = new Set(['a', 'b']);
        this.pending = new Map();
        this.fetches = [];
        this.changes = [];
        this.fetch = (one, context) => new Promise((resolve, reject) => {
            this.fetches.push(one.id);
            this.pending.set(one.id, {resolve, reject});
            context.onCancel(() => reject(new Cancelled()));
        });
        this.isInstalled = async one => this.installed.has(one.id);
        this.onStateChanged = state => this.changes.push(state.id);
    }

    async settle(id, outcome) {
        // The fetch starts after the installation check.
        while (!this.pending.has(id))
            await tick();
        const {resolve, reject} = this.pending.get(id);
        this.pending.delete(id);
        if (outcome instanceof Error)
            reject(outcome);
        else
            resolve(outcome);
        await tick();
    }
}

test('a refresh stores the snapshot or the error', async () => {
    const host = new FakeHost();
    const monitor = new UsageMonitor([provider('a'), provider('b')], host);
    const [a, b] = monitor.providers;
    const done = monitor.refreshAll();
    await host.settle('a', snapshot([40]));
    assert(a.snapshot !== null && !a.isRefreshing && b.isRefreshing);
    await host.settle('b', new UsageError('boom\nnow'));
    await done;
    assertEqual([b.error, b.needsSignIn, b.snapshot], ['boom now', false, null]);

    // A plain failure keeps the last snapshot; a sign-in failure drops it.
    let again = monitor.refresh(a);
    await host.settle('a', new UsageError('offline'));
    await again;
    assert(a.snapshot !== null && a.error === 'offline');
    again = monitor.refresh(a);
    await host.settle('a', new UsageError('sign in', true));
    await again;
    assertEqual([a.snapshot, a.needsSignIn], [null, true]);
    monitor.dispose();
});

test('refreshes of one provider never overlap, and fresh data is kept', async () => {
    const host = new FakeHost();
    const monitor = new UsageMonitor([provider('a')], host);
    const [a] = monitor.providers;
    const first = monitor.refresh(a);
    const second = monitor.refresh(a);
    await host.settle('a', snapshot([1]));
    await Promise.all([first, second]);
    assertEqual(host.fetches, ['a']);
    await monitor.refresh(a, {maxAge: 60});
    assertEqual(host.fetches, ['a']);
    monitor.dispose();
});

test('a signed-out provider that asks for it is only refreshed by hand', async () => {
    const host = new FakeHost();
    const monitor = new UsageMonitor([provider('a', true), provider('b')], host);
    const [a, b] = monitor.providers;
    let done = monitor.refreshAll();
    await host.settle('a', new UsageError('sign in', true));
    await host.settle('b', new UsageError('sign in', true));
    await done;
    assertEqual([a.isAutoRefreshPaused, b.isAutoRefreshPaused], [true, false]);
    assert(formatting.errorText(a).endsWith('use Refresh after signing in.'));

    done = monitor.refreshAll();
    await host.settle('b', snapshot([5]));
    await done;
    assertEqual(host.fetches, ['a', 'b', 'b']);

    done = monitor.refreshAll({manual: true});
    await host.settle('a', snapshot([5]));
    await host.settle('b', snapshot([5]));
    await done;
    assertEqual(a.isAutoRefreshPaused, false);
    monitor.dispose();
});

test('providers that are turned off or not installed are not fetched', async () => {
    const host = new FakeHost();
    host.installed.delete('b');
    const monitor = new UsageMonitor([provider('a'), provider('b')], host);
    const [a, b] = monitor.providers;
    await monitor.setEnabled(a, false);
    await monitor.refreshAll();
    assertEqual(host.fetches, []);
    assertEqual([b.isInstalled, formatting.isVisible(a), formatting.isVisible(b)], [false, false, false]);
    assert(formatting.noProvidersText(monitor.providers).startsWith('All installed tools are turned off'));
    assert(formatting.noProvidersText([b]).startsWith('No supported CLI found. Install one of these and sign in: B.'));

    host.installed.add('b');
    const enabled = monitor.setEnabled(a, true);
    await host.settle('a', snapshot([10]));
    await enabled;
    assertEqual(host.fetches, ['a']);
    monitor.dispose();
});

test('disposing cancels fetches in flight and reports nothing more', async () => {
    const host = new FakeHost();
    const monitor = new UsageMonitor([provider('a')], host);
    const done = monitor.refreshAll();
    while (!host.pending.has('a'))
        await tick();
    const changes = host.changes.length;
    monitor.dispose();
    await done;
    assertEqual(host.changes.length, changes);
    await monitor.refreshAll({manual: true});
    assertEqual(host.fetches, ['a']);
});

test('an interval refreshes at once and then keeps fresh data', async () => {
    const host = new FakeHost();
    const monitor = new UsageMonitor([provider('a')], host);
    monitor.setInterval(300);
    await host.settle('a', snapshot([1]));
    monitor.setInterval(600);
    await tick();
    assertEqual(host.fetches, ['a']);
    monitor.setInterval(null);
    monitor.dispose();
});

// MARK: - Texts

test('time spans and reset texts', () => {
    assertEqual([0, 59, 60, 3599, 3600, 3660, 86400, 90000].map(formatting.relative),
        ['<1m', '<1m', '1m', '59m', '1h', '1h 1m', '1d', '1d 1h']);
    const now = new Date(2026, 10, 2, 21, 0).getTime() / 1000;
    const window = (resetsAt, resetText = null) => ({resetsAt, resetText});
    assertEqual(formatting.resetText(window(null, 'resets soon'), now), 'resets soon');
    assertEqual(formatting.resetText(window(null), now), '');
    assertEqual(formatting.resetText(window(now + 7500), now, 'en-US'), 'Resets in 2h 5m · 11:05 PM');
    assertEqual(formatting.resetText(window(now + 3 * 86400), now, 'en-US'), 'Resets in 3d · Nov 5 9:00 PM');
    assertEqual(formatting.resetText(window(now - 60), now, 'en-US'), 'Reset due · 8:59 PM');
    assertEqual(formatting.updatedText(now - 30, now), 'Updated just now');
    assertEqual(formatting.updatedText(now - 200, now), 'Updated 3m ago');
    assertEqual(formatting.REFRESH_INTERVALS.map(formatting.intervalText).slice(0, 4),
        ['Off (manual only)', 'Every minute', 'Every 2 minutes', 'Every 5 minutes']);
    assertEqual(formatting.intervalText(60), 'Every hour');
    assertEqual(formatting.intervalText(120), 'Every 2 hours');
});

test('accounts can be masked or hidden', () => {
    assertEqual(formatting.maskAccount('name@example.com'), 'n•••e@e•••.com');
    assertEqual(formatting.maskAccount('ab@x.io'), 'a•••@x•••.io');
    assertEqual(formatting.maskAccount('someone'), 's•••e');
    assertEqual(formatting.maskAccount('me@localhost'), 'm•••@l•••t');
    assertEqual(formatting.formatAccount('a@b.c', 'full'), 'a@b.c');
    assertEqual(formatting.formatAccount('a@b.c', 'hidden'), null);
    assertEqual(formatting.formatAccount(null, 'full'), null);
});

test('windows and providers are summarized', () => {
    const state = (id, extra = {}) => ({
        provider: provider(id), isEnabled: true, isInstalled: true, isRefreshing: false, needsSignIn: false,
        error: null, snapshot: null, isAutoRefreshPaused: false, ...extra,
    });
    const states = [
        state('a', {snapshot: snapshot([20, 95.4, 60], {plan: 'Max', account: 'me@example.com'})}),
        state('b', {needsSignIn: true, error: 'Sign in.'}),
        state('c', {isEnabled: false, snapshot: snapshot([1])}),
        state('d', {snapshot: snapshot([], {plan: 'Free'})}),
        state('e'),
    ];
    assertEqual(formatting.statusBars(states), [4.599999999999994, null, null, null]);
    assertEqual(formatting.statusSummary(states), 'Headroom\nA: 5% left\nB: sign-in required\nD: Free\nE: …');
    const [first, second, third] = states[0].snapshot.windows;
    assertEqual([first, second, third].map(formatting.level), ['normal', 'low', 'normal']);
    assertEqual(formatting.level({used: 80}), 'warning');
    assertEqual(formatting.leftText({used: 99.5}), '1% left');
    assertEqual(formatting.windowTitle({group: 'All models', label: 'Weekly'}), 'All models · Weekly');
    assertEqual(formatting.subtitle(states[0], 1000 + 300, 'masked'), 'Max · m•••@e•••.com · Updated 5m ago');
    assertEqual(formatting.subtitle(state('x', {isRefreshing: true}), 0, 'full'), 'Refreshing…');
    assertEqual(formatting.noProvidersText([]), 'Headroom could not find its provider scripts.');
    assert(formatting.noProvidersText([states[2]]).startsWith('All installed tools are turned off'));
});
