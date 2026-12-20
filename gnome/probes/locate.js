// Finding CLI executables (PROFILE.md §5.2).
//
// GNOME Shell starts with the session's PATH, which lacks what shell startup files add (nvm, npm's
// global directory, …). So the login shell's PATH and common install directories are searched as well.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {run} from './process.js';

Gio._promisify(Gio.File.prototype, 'query_info_async');

/** The process's environment as a map. */
export function processEnvironment() {
    const environment = new Map();
    for (const entry of GLib.get_environ()) {
        const split = entry.indexOf('=');
        if (split > 0)
            environment.set(entry.slice(0, split), entry.slice(split + 1));
    }
    return environment;
}

export function homeDirectory(environment) {
    return (environment.get('HOME') ?? '').trim() || GLib.get_home_dir();
}

/** Headroom's data directory, shared with the command line. */
export function dataDirectory(environment) {
    const base = (environment.get('XDG_DATA_HOME') ?? '').trim();
    const root = base.startsWith('/') ? base : `${homeDirectory(environment)}/.local/share`;
    return `${root}/Headroom`;
}

/**
 * The PATH lists given, followed by common install directories; only absolute entries, without repeats.
 * @param {Map<string, string>} environment
 * @param {string[]} [extraPaths] more PATH-like lists, searched after the environment's
 */
export function searchDirectories(environment, extraPaths = []) {
    const home = homeDirectory(environment);
    const common = [
        `${home}/.local/bin`, '/usr/local/bin', `${home}/.npm-global/bin`, `${home}/.bun/bin`,
        `${home}/.volta/bin`, `${home}/.local/share/pnpm`, '/usr/bin', '/bin',
    ];
    const directories = [];
    const entries = [environment.get('PATH') ?? '', ...extraPaths].flatMap(list => list.split(':'));
    for (let raw of [...entries, ...common]) {
        raw = raw.trim();
        const directory = raw === '~' || raw.startsWith('~/') ? home + raw.slice(1) : raw;
        // Relative PATH entries would resolve against the working directory; ignore them.
        if (directory.startsWith('/') && !directories.includes(directory))
            directories.push(directory);
    }
    return directories;
}

async function isExecutable(path) {
    try {
        const info = await Gio.File.new_for_path(path).query_info_async(
            'standard::type,access::can-execute', Gio.FileQueryInfoFlags.NONE, GLib.PRIORITY_DEFAULT, null);
        return info.get_file_type() === Gio.FileType.REGULAR && info.get_attribute_boolean('access::can-execute');
    } catch {
        return false;
    }
}

/**
 * The absolute path of a CLI, or null when it is not installed.
 * @param {string} binary
 * @param {?string} overrideVariable an environment variable that may hold an explicit path
 * @param {Map<string, string>} environment
 * @param {string[]} directories where to look
 */
export async function locate(binary, overrideVariable, environment, directories) {
    if (overrideVariable) {
        const explicit = (environment.get(overrideVariable) ?? '').trim();
        // An explicit override is authoritative; never fall back to discovery.
        if (explicit)
            return await isExecutable(explicit) ? explicit : null;
    }
    for (const directory of directories) {
        const candidate = `${directory}/${binary}`;
        if (await isExecutable(candidate))
            return candidate;
    }
    return null;
}

const MARKER = '__HEADROOM_PATH__';
// Never let a slow shell profile hold discovery up for long.
const SHELL_TIMEOUT = 5;

/**
 * The PATH a login shell sets up, or null when it cannot be read.
 * @param {Map<string, string>} environment
 * @param {import('../script/index.js').Context} context cancelling it stops the shell
 */
export async function loginShellPath(environment, context) {
    const shell = environment.get('SHELL') ?? '';
    if (!shell.startsWith('/') || !await isExecutable(shell))
        return null;
    try {
        // Markers separate PATH from anything the shell's startup files print. Run like a probe, so a
        // startup file that hangs or leaves a helper behind is stopped all the same.
        const {stdout} = await run(
            shell, ['-l', '-i', '-c', `printf '${MARKER}%s${MARKER}' "$PATH"`], context,
            {cwd: null, environment, timeout: SHELL_TIMEOUT});
        const start = stdout.indexOf(MARKER);
        const end = start < 0 ? -1 : stdout.indexOf(MARKER, start + MARKER.length);
        return end < 0 ? null : stdout.slice(start + MARKER.length, end);
    } catch {
        return null;
    }
}
