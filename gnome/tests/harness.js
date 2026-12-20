// A small test harness for `gjs -m`: tests register themselves, `run` runs them and reports.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

const tests = [];

/** Registers a test; `body` may be asynchronous. */
export function test(name, body) {
    tests.push({name, body});
}

export class AssertionError extends Error {}

export function fail(message) {
    throw new AssertionError(message);
}

export function assert(condition, message = 'assertion failed') {
    if (!condition)
        fail(message);
}

function show(value) {
    if (value instanceof Map)
        return `Map${JSON.stringify([...value])}`;
    return typeof value === 'string' ? JSON.stringify(value) : JSON.stringify(value) ?? String(value);
}

export function assertEqual(actual, expected, message = '') {
    if (JSON.stringify(actual) !== JSON.stringify(expected) || typeof actual !== typeof expected)
        fail(`${message ? `${message}: ` : ''}expected ${show(expected)}, got ${show(actual)}`);
}

/** Checks that `body` throws (or rejects with) an error that `check` accepts, and returns it. */
export async function assertThrows(body, check = () => true, message = 'expected an error') {
    let value;
    try {
        value = await body();
    } catch (error) {
        if (!check(error))
            fail(`${message}: got ${error}`);
        return error;
    }
    return fail(`${message}: got ${show(value)}`);
}

/** Subtests collect their failures, so one test can report several. */
export class Failures {
    constructor() {
        this.messages = [];
    }

    add(message) {
        this.messages.push(message);
    }

    check() {
        if (this.messages.length > 0)
            fail(this.messages.join('\n    '));
    }
}

// MARK: - Files

/** The repository's root: this file is gnome/tests/harness.js. */
export const REPOSITORY = GLib.path_get_dirname(GLib.path_get_dirname(GLib.path_get_dirname(
    GLib.filename_from_uri(import.meta.url)[0])));

export function path(...parts) {
    return GLib.build_filenamev([REPOSITORY, ...parts]);
}

export function readBytes(file) {
    const [, bytes] = GLib.file_get_contents(file);
    return bytes;
}

export function readText(file) {
    return new TextDecoder().decode(readBytes(file));
}

/** The `.xml` files of a folder, sorted by name. */
export function xmlFiles(folder) {
    const names = [];
    const entries = Gio.File.new_for_path(folder).enumerate_children('standard::name', 0, null);
    for (let info = entries.next_file(null); info !== null; info = entries.next_file(null)) {
        if (info.get_name().endsWith('.xml'))
            names.push(info.get_name());
    }
    return names.sort().map(name => GLib.build_filenamev([folder, name]));
}

// MARK: - Running

/**
 * Runs the registered tests whose name contains `filter`, prints the outcome and returns the number of
 * failures.
 */
export async function run(filter = '') {
    let failed = 0;
    let ran = 0;
    for (const {name, body} of tests) {
        if (!name.includes(filter))
            continue;
        ran++;
        try {
            await body();
            print(`ok    ${name}`);
        } catch (error) {
            failed++;
            print(`FAIL  ${name}`);
            const detail = error instanceof AssertionError ? error.message : `${error}\n${error?.stack ?? ''}`;
            print(`    ${detail.trimEnd()}`);
        }
    }
    print(`\n${ran - failed} of ${ran} tests passed`);
    return failed;
}
