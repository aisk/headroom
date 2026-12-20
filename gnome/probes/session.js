// The probes (PROFILE.md §5) for Linux. One session serves one fetch: it locates binaries and caches
// versions.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {ScriptError} from '../script/index.js';
import {dataDirectory, homeDirectory, locate, processEnvironment, searchDirectories} from './locate.js';
import * as process from './process.js';

Gio._promisify(Gio.File.prototype, 'enumerate_children_async');
Gio._promisify(Gio.File.prototype, 'delete_async');
Gio._promisify(Gio.File.prototype, 'make_directory_async');
Gio._promisify(Gio.File.prototype, 'replace_contents_bytes_async', 'replace_contents_finish');
Gio._promisify(Gio.File.prototype, 'set_attributes_async');
Gio._promisify(Gio.FileEnumerator.prototype, 'next_files_async');
Gio._promisify(Gio.FileEnumerator.prototype, 'close_async');

const VERSION = /([0-9]+)\.([0-9]+)(?:\.([0-9]+))?/;

/** The first `major.minor[.patch]` in the first 200 characters of `text`; the patch defaults to 0. */
export function parseVersion(text) {
    const match = typeof text === 'string' ? VERSION.exec(text.slice(0, 200)) : null;
    return match === null ? null : [Number(match[1]), Number(match[2]), Number(match[3] ?? 0)];
}

export function versionText(version) {
    return version.join('.');
}

function isOlder(version, minimum) {
    for (let i = 0; i < 3; i++) {
        if (version[i] !== minimum[i])
            return version[i] < minimum[i];
    }
    return false;
}

const describe = (binary, name, {overrideVariable = null, minimum = null, versionTimeout = 15} = {}) =>
    Object.freeze({binary, name, overrideVariable, minimum, versionTimeout});

const GROK = describe('grok', 'Grok CLI', {minimum: [2, 0, 0], versionTimeout: 15});
const AGY = describe('agy', 'agy CLI', {overrideVariable: 'ANTIGRAVITY_CLI_PATH', minimum: [1, 1, 11], versionTimeout: 10});
const CLAUDE = describe('claude', 'Claude Code', {minimum: [2, 0, 0], versionTimeout: 15});
const CODEX = describe('codex', 'Codex CLI');

// The host's own table of what each provider runs (PROFILE.md §9): the probes take binaries from here,
// never from the scripts. Tests check that the scripts' metadata agrees.
export const CLIS = new Map([['antigravity', AGY], ['claude', CLAUDE], ['codex', CODEX], ['grok', GROK]]);

export const CLAUDE_PROBE_DIRECTORY = 'ClaudeProbe';
const CLAUDE_PROBE_SETTINGS = '{"remoteControlAtStartup":false,"disableAllHooks":true}';

// MARK: - Files

async function makeDirectories(path) {
    const file = Gio.File.new_for_path(path);
    try {
        await file.make_directory_async(GLib.PRIORITY_DEFAULT, null);
    } catch (error) {
        if (error.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.EXISTS))
            return;
        if (!error.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.NOT_FOUND) || file.get_parent() === null)
            throw error;
        await makeDirectories(file.get_parent().get_path());
        await makeDirectories(path);
    }
}

async function writeFile(path, text, mode = null) {
    const file = Gio.File.new_for_path(path);
    await file.replace_contents_bytes_async(
        new GLib.Bytes(new TextEncoder().encode(text)), null, false, Gio.FileCreateFlags.REPLACE_DESTINATION, null);
    if (mode !== null) {
        const info = new Gio.FileInfo();
        info.set_attribute_uint32('unix::mode', mode);
        await file.set_attributes_async(info, Gio.FileQueryInfoFlags.NONE, GLib.PRIORITY_DEFAULT, null);
    }
}

/** Deletes a folder and everything in it, without following symbolic links. Failures are ignored. */
async function deleteTree(file) {
    try {
        const children = await file.enumerate_children_async(
            'standard::name,standard::type', Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, GLib.PRIORITY_DEFAULT, null);
        for (;;) {
            const infos = await children.next_files_async(64, GLib.PRIORITY_DEFAULT, null);
            if (infos.length === 0)
                break;
            for (const info of infos) {
                const child = file.get_child(info.get_name());
                if (info.get_file_type() === Gio.FileType.DIRECTORY)
                    await deleteTree(child);
                else
                    await child.delete_async(GLib.PRIORITY_DEFAULT, null).catch(() => {});
            }
        }
        await children.close_async(GLib.PRIORITY_DEFAULT, null);
    } catch {
        // Not a folder, or not there at all.
    }
    await file.delete_async(GLib.PRIORITY_DEFAULT, null).catch(() => {});
}

/** Claude Code names a project folder after its path with every non-alphanumeric character replaced by "-". */
export function claudeProjectName(directory) {
    return directory.replace(/[^A-Za-z0-9]/gu, '-');
}

async function cleanUpClaudeTranscripts(directory, environment) {
    const config = (environment.get('CLAUDE_CONFIG_DIR') ?? '').trim() || `${homeDirectory(environment)}/.claude`;
    const name = claudeProjectName(directory);
    // Only ever delete the folder that belongs to our own probe directory.
    if (!name.endsWith(`-Headroom-${CLAUDE_PROBE_DIRECTORY}`))
        return;
    await deleteTree(Gio.File.new_for_path(`${config}/projects/${name}`));
}

/** The inherited environment with `overrides` applied (null removes a variable) and the CLI search PATH. */
function childEnvironment(overrides, searchPath, inherited) {
    const environment = new Map(inherited);
    environment.set('PATH', searchPath);
    for (const [name, value] of overrides) {
        if (value === null)
            environment.delete(name);
        else
            environment.set(name, value);
    }
    return environment;
}

// MARK: - Sessions

/** Serves one fetch. */
export class ProbeSession {
    /**
     * @param {import('../script/index.js').Context} context the fetch's context
     * @param {object} [options]
     * @param {Map<string, string>} [options.environment] defaults to the process's own
     * @param {string[]} [options.directories] the CLI search path; defaults to the one of `environment`
     */
    constructor(context, {environment = null, directories = null} = {}) {
        this.context = context;
        this._environment = environment ?? processEnvironment();
        this._directories = directories ?? searchDirectories(this._environment);
        this._searchPath = this._directories.join(':');
        this._located = new Map();
        this._versions = new Map();
        this._agyDirectory = null;
        this._claudeRan = false;
    }

    /**
     * The probes, as implementations of the profile's effectful host functions.
     * @returns {Map<string, () => Promise<*>>}
     */
    functions() {
        return new Map([
            ['grok-version', () => this._version(GROK)],
            ['grok-usage', () => this._grokUsage()],
            ['agy-version', () => this._version(AGY)],
            ['agy-usage', () => this._agyUsage()],
            ['claude-version', () => this._version(CLAUDE)],
            ['claude-auth-status', () => this._claudeAuthStatus()],
            ['claude-usage', () => this._claudeUsage()],
            ['codex-usage', () => this._codexUsage()],
        ]);
    }

    /** Removes what the fetch left behind: the agy temporary directory and Claude's probe transcripts. */
    async close() {
        if (this._agyDirectory !== null)
            await deleteTree(Gio.File.new_for_path(this._agyDirectory));
        if (this._claudeRan)
            await cleanUpClaudeTranscripts(this._claudeDirectoryPath(), this._environment);
    }

    // MARK: Common

    async _locate(cli) {
        if (!this._located.has(cli.binary)) {
            const path = await locate(cli.binary, cli.overrideVariable, this._environment, this._directories);
            if (path === null)
                throw new ScriptError('not-found', `${cli.name} not found.`);
            this._located.set(cli.binary, path);
        }
        return this._located.get(cli.binary);
    }

    /** Where a CLI runs and what its environment overrides: `{cwd, overrides}`. */
    async _settings(cli) {
        if (cli === AGY) {
            const directory = await this._agyProbeDirectory();
            return {cwd: directory, overrides: await this._agyEnvironment(directory)};
        }
        if (cli === CLAUDE) {
            this._claudeRan = true;
            return {cwd: await this._claudeDirectory(), overrides: new Map()};
        }
        // Like the apps, which run with "/" as their working directory.
        return {cwd: '/', overrides: new Map()};
    }

    async _complete(cli, args, settings, timeout) {
        const executable = await this._locate(cli);
        const environment = childEnvironment(settings.overrides, this._searchPath, this._environment);
        return process.run(executable, args, this.context, {cwd: settings.cwd, environment, timeout});
    }

    /** A main command, as the `{code, stdout, stderr}` map scripts read. */
    async _run(cli, args, settings, timeout) {
        const completed = await this._complete(cli, args, settings, timeout);
        return new Map([['code', completed.code], ['stdout', completed.stdout], ['stderr', completed.stderr]]);
    }

    async _version(cli) {
        if (!this._versions.has(cli.binary)) {
            const completed = await this._complete(cli, ['--version'], await this._settings(cli), cli.versionTimeout);
            const found = parseVersion(completed.stdout);
            this._versions.set(cli.binary, found === null ? null : versionText(found));
        }
        return this._versions.get(cli.binary);
    }

    /** The host-side version gate: never run a main command on an unknown or old CLI. */
    async _requireVersion(cli, probe) {
        if (cli.minimum === null)
            return;
        const found = parseVersion(await this._version(cli));
        if (found === null || isOlder(found, cli.minimum)) {
            const shown = found === null ? 'an unknown version' : versionText(found);
            throw ScriptError.script(
                `${probe} needs ${cli.name} ${versionText(cli.minimum)} or later (found ${shown}); check the version first`);
        }
    }

    // MARK: Grok

    async _grokUsage() {
        await this._requireVersion(GROK, 'grok-usage');
        return this._run(GROK, ['usage', '--json'], await this._settings(GROK), 30);
    }

    // MARK: Antigravity

    async _agyProbeDirectory() {
        this._agyDirectory ??= GLib.dir_make_tmp('headroom-agy-XXXXXX');
        return this._agyDirectory;
    }

    async _agyEnvironment(directory) {
        // A launcher that always fails keeps a background probe from opening browser sign-in tabs.
        // Besides $BROWSER, tools usually run `open` or `xdg-open` from PATH, so shadow those as well.
        const launchers = `${directory}/bin`;
        await makeDirectories(launchers);
        for (const name of ['no-browser', 'open', 'xdg-open']) {
            const path = `${launchers}/${name}`;
            if (!Gio.File.new_for_path(path).query_exists(null))
                await writeFile(path, '#!/bin/sh\nexit 1\n', 0o755);
        }
        return new Map([
            // Passive probes must never trigger a CLI self-update. agy only accepts the literal "true".
            ['AGY_CLI_DISABLE_AUTO_UPDATE', 'true'],
            ['BROWSER', `${launchers}/no-browser`],
            ['NO_COLOR', '1'],
            ['PATH', `${launchers}:${this._searchPath}`],
        ]);
    }

    async _agyUsage() {
        await this._requireVersion(AGY, 'agy-usage');
        return this._run(AGY, ['-p', '/usage', '--output-format', 'json'], await this._settings(AGY), 90);
    }

    // MARK: Claude Code

    _claudeDirectoryPath() {
        return `${dataDirectory(this._environment)}/${CLAUDE_PROBE_DIRECTORY}`;
    }

    async _claudeDirectory() {
        const directory = this._claudeDirectoryPath();
        await makeDirectories(directory);
        return directory;
    }

    async _claudeAuthStatus() {
        await this._requireVersion(CLAUDE, 'claude-auth-status');
        return this._run(CLAUDE, ['auth', 'status', '--json'], await this._settings(CLAUDE), 15);
    }

    async _claudeUsage() {
        await this._requireVersion(CLAUDE, 'claude-usage');
        const settings = await this._settings(CLAUDE);
        const file = `${settings.cwd}/probe-settings.json`;
        try {
            await writeFile(file, CLAUDE_PROBE_SETTINGS);
        } catch {
            // Claude Code then reports that it cannot read its settings.
        }
        settings.overrides.set('NO_COLOR', '1');
        // --strict-mcp-config skips the user's MCP servers; the settings disable hooks and remote control
        // for this process only, leaving saved settings untouched.
        return this._run(CLAUDE, ['--strict-mcp-config', '--settings', file, '/usage'], settings, 60);
    }

    // MARK: Codex

    async _codexUsage() {
        const executable = await this._locate(CODEX);
        const environment = childEnvironment(new Map(), this._searchPath, this._environment);
        // Read-only sandbox and no approvals: the server is only used for account queries.
        const rpc = new process.RpcClient(
            executable, ['-s', 'read-only', '-a', 'never', 'app-server'], 'codex app-server', this.context, environment);
        try {
            const client = new Map([['clientInfo', new Map([['name', 'headroom'], ['version', '0.1.0']])]]);
            await rpc.request('initialize', client, 30);
            await rpc.notify('initialized');
            const [account, accountError] = await capture(() => rpc.request('account/read', new Map(), 20));
            const [limits, limitsError] = await capture(() => rpc.request('account/rateLimits/read', null, 20));
            return new Map([
                ['account', account], ['account-error', accountError],
                ['rate-limits', limits], ['rate-limits-error', limitsError],
            ]);
        } finally {
            await rpc.close();
        }
    }
}

/** Runs a request and returns its result, or its failure as `{kind, message}`. */
async function capture(body) {
    try {
        return [await body(), null];
    } catch (error) {
        if (!(error instanceof ScriptError) || error.kind === 'script')
            throw error;
        return [null, error.asValue()];
    }
}
