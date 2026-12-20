// The profile conformance tests (core/conformance) and tests of results and reset descriptions.

import {Runner, parseDocument} from './conformance.js';
import {Failures, assert, assertEqual, assertThrows, path, readBytes, test, xmlFiles} from './harness.js';
import {UsageError, createEngine, displayText, fetchSnapshot, loadProvider, snapshot} from '../profile/profile.js';
import {parseReset} from '../profile/resets.js';
import {zoneNamed} from '../profile/zones.js';
import {Cancelled, Context, time} from '../script/index.js';

export function loadEngine() {
    return createEngine(readBytes(path('core', 'prelude.xml')));
}

export function loadCoreProvider(engine, id) {
    return loadProvider(engine, readBytes(path('core', 'providers', `${id}.xml`)), `${id}.xml`);
}

test('profile conformance', async () => {
    const engine = loadEngine();
    const failures = new Failures();
    const runner = new Runner(engine, failures, zoneNamed);
    for (const file of xmlFiles(path('core', 'conformance'))) {
        const name = file.split('/').pop();
        const root = parseDocument(readBytes(file), name);
        if (root.name === 'tests') {
            await runner.runTests(root);
            continue;
        }
        assertEqual(root.name, 'module-tests', name);
        assertEqual(root.attributes.get('entry'), 'fetch', name);
        const provider = loadCoreProvider(engine, root.attributes.get('module'));
        await runner.runModuleTests(root, async context => {
            const value = await provider.module.call('fetch', [], context);
            snapshot(value, context.now()); // PROFILE.md §3 checks
            return value;
        });
    }
    assert(runner.count > 0, 'no tests ran');
    failures.check();
    print(`      ${runner.count} cases`);
});

test('display text is made safe', () => {
    assertEqual(displayText('a\tb\nc\u0007d‮e'), 'a b c?d?e');
    assertEqual(displayText('x'.repeat(500)), 'x'.repeat(500));
    assertEqual(displayText('😀'.repeat(501)), `${'😀'.repeat(499)}…`);
});

test('reset descriptions follow the zone and its daylight saving time', () => {
    const at = text => time.parseTime(text);
    const read = (text, now, zone = 'UTC') => {
        const seconds = parseReset(text, at(now), zoneNamed(zone));
        return seconds === null ? null : time.formatTime(seconds);
    };
    assertEqual(read('resets 3am', '2026-11-01T12:00:00Z'), '2026-11-02T03:00:00Z');
    assertEqual(read('Resets Nov 5, 7pm (Asia/Tokyo)', '2026-11-01T12:00:00Z'), '2026-11-05T10:00:00Z');
    assertEqual(read('resets Jan 2 at 7:30pm', '2026-12-31T12:00:00Z'), '2027-01-02T19:30:00Z');
    assertEqual(read('resets 9am (No/Such_Zone)', '2026-11-01T12:00:00Z', 'Asia/Tokyo'), '2026-11-02T00:00:00Z');
    assertEqual(read('resets Feb 30', '2026-01-01T00:00:00Z'), null);
    assertEqual(read('soon', '2026-01-01T00:00:00Z'), null);
    // 1:30am happens twice on Nov 1 in New York; the first one is still daylight time.
    assertEqual(read('Nov 1 1:30am (America/New_York)', '2026-10-30T12:00:00Z'), '2026-11-01T05:30:00Z');
    assertEqual(read('resets 1:30am', '2026-11-01T05:45:00Z', 'America/New_York'), '2026-11-02T06:30:00Z');
    // 2:30am does not exist on Mar 8; it is read with the offset from before the change.
    assertEqual(read('Mar 8 2:30am (America/New_York)', '2026-03-01T12:00:00Z'), '2026-03-08T07:30:00Z');
    assertEqual(read('resets 2:30am', '2026-03-08T06:00:00Z', 'America/New_York'), '2026-03-08T07:30:00Z');
});

test('a fetch turns script errors and the deadline into usage errors', async () => {
    const engine = loadEngine();
    const grok = loadCoreProvider(engine, 'grok');

    // A probe that never answers: the deadline cancels the fetch.
    const never = new Context({
        functions: {
            'grok-version': call => new Promise((_, reject) => call.context.onCancel(() => reject(new Cancelled()))),
        },
    });
    const late = await assertThrows(() => fetchSnapshot(grok, never, 0.05), e => e instanceof UsageError);
    assertEqual(late.message, 'Grok did not finish its usage check within 180s.');
    assertEqual(late.signIn, false);

    // Cancelled from outside: not a failure of the provider.
    const outside = new Context({
        functions: {
            'grok-version': call => new Promise((_, reject) => call.context.onCancel(() => reject(new Cancelled()))),
        },
    });
    const pending = assertThrows(() => fetchSnapshot(grok, outside), e => e instanceof Cancelled);
    outside.cancel();
    await pending;
});
