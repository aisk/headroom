// Running CLI processes for probes (PROFILE.md §5.2), without blocking the main loop.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {Cancelled, ScriptError, firstLine, json} from '../script/index.js';

Gio._promisify(Gio.Subprocess.prototype, 'wait_async');
Gio._promisify(Gio.InputStream.prototype, 'read_bytes_async');
Gio._promisify(Gio.InputStream.prototype, 'close_async');
Gio._promisify(Gio.OutputStream.prototype, 'write_bytes_async');
Gio._promisify(Gio.OutputStream.prototype, 'close_async');

export const MAX_OUTPUT = 1024 * 1024;
const MAX_LINE = 16 * 1024 * 1024;
const MAX_STDERR = 16 * 1024;
const MAX_QUEUED_LINES = 1000;
// Seconds readers keep draining after the process tree is killed.
export const DRAIN_TIME = 2;

// MARK: - Process trees

// A CLI may start helpers, and PROFILE.md §5.2 wants the whole tree gone when it exits or times out.
// GJS can neither start a process in a session of its own nor signal a process group, so the standard
// tools do both: `setsid` makes the CLI the leader of a new session and process group, and `kill`
// signals the group. Without them only the CLI itself is killed.
let tools = null;

function sessionTools() {
    tools ??= {setsid: GLib.find_program_in_path('setsid'), kill: GLib.find_program_in_path('kill')};
    return tools.setsid !== null && tools.kill !== null ? tools : null;
}

/** A started process and the process group it leads, if it leads one. */
class Child {
    constructor(subprocess, group) {
        this.subprocess = subprocess;
        this.group = group;
    }

    /** Kills the process and, when it leads a process group, every process in the group. */
    async killTree() {
        this.subprocess.force_exit();
        const kill = sessionTools()?.kill;
        if (this.group === null || !kill)
            return;
        try {
            const killer = Gio.Subprocess.new(
                [kill, '-KILL', '--', `-${this.group}`],
                Gio.SubprocessFlags.STDOUT_SILENCE | Gio.SubprocessFlags.STDERR_SILENCE);
            await killer.wait_async(null);
        } catch {
            // The group is usually gone already.
        }
    }

    /** The exit code, or the negated signal number that ended the process. */
    get code() {
        return this.subprocess.get_if_exited() ? this.subprocess.get_exit_status() : -this.subprocess.get_term_sig();
    }
}

function baseName(path) {
    return path.slice(path.lastIndexOf('/') + 1);
}

/**
 * @param {string} executable an absolute path
 * @param {string[]} args
 * @param {object} options
 * @param {?string} options.cwd
 * @param {Map<string, string>} options.environment
 * @param {boolean} options.stdin whether standard input is a pipe (otherwise it is closed)
 * @returns {Child}
 */
function start(executable, args, {cwd, environment, stdin}) {
    let flags = Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE;
    if (stdin)
        flags |= Gio.SubprocessFlags.STDIN_PIPE;
    const launcher = new Gio.SubprocessLauncher({flags});
    if (cwd !== null)
        launcher.set_cwd(cwd);
    launcher.set_environ([...environment].map(([name, value]) => `${name}=${value}`));
    // With `setsid` in between, the CLI itself is started later; say what is plainly wrong with it now.
    if (!GLib.file_test(executable, GLib.FileTest.EXISTS))
        throw startFailure(executable, 'No such file or directory');
    if (!GLib.file_test(executable, GLib.FileTest.IS_EXECUTABLE))
        throw startFailure(executable, 'Permission denied');
    const setsid = sessionTools()?.setsid;
    try {
        const subprocess = launcher.spawnv(setsid ? [setsid, executable, ...args] : [executable, ...args]);
        // The process calls setsid before it becomes the CLI, so its id is also its group's.
        return new Child(subprocess, setsid ? Number(subprocess.get_identifier()) : null);
    } catch (error) {
        throw startFailure(executable, error.message);
    }
}

function startFailure(executable, reason) {
    return new ScriptError('general', `Failed to start ${baseName(executable)}: ${reason}`);
}

/** Why `setsid` could not start the CLI, when that is what its exit says; otherwise null. */
function setsidFailure(executable, code, stderr) {
    const prefix = `setsid: failed to execute ${executable}: `;
    return (code === 126 || code === 127) && stderr.startsWith(prefix) ? stderr.slice(prefix.length).trim() : null;
}

// MARK: - Waiting

/**
 * Waits until `promise` settles, `seconds` pass or the context is cancelled, whichever comes first.
 * @returns {Promise<'done'|'timeout'|'cancelled'>}
 */
function settle(promise, seconds, context) {
    return new Promise(resolve => {
        let timer = 0;
        let forget = () => {};
        let finished = false;
        const finish = outcome => {
            if (finished)
                return;
            finished = true;
            if (timer !== 0)
                GLib.Source.remove(timer);
            forget();
            resolve(outcome);
        };
        promise.then(() => finish('done'), () => finish('done'));
        if (seconds !== null) {
            timer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, Math.max(0, seconds * 1000), () => {
                timer = 0;
                finish('timeout');
                return GLib.SOURCE_REMOVE;
            });
        }
        if (context !== null) {
            const remove = context.onCancel(() => finish('cancelled'));
            if (finished)
                remove();
            else
                forget = remove;
        }
    });
}

function monotonic() {
    return GLib.get_monotonic_time() / 1_000_000;
}

/**
 * Reads a pipe until its end, then closes it. Once `finish` is called it gives up after DRAIN_TIME,
 * even if a helper that left the process group still holds the pipe open or keeps writing.
 */
class PipeReader {
    /**
     * @param {Gio.InputStream} stream
     * @param {(chunk: Uint8Array) => (void|Promise<void>)} onChunk
     * @param {() => void} [onEnd]
     */
    constructor(stream, onChunk, onEnd = () => {}) {
        this._stream = stream;
        this._cancellable = new Gio.Cancellable();
        this.ended = this._run(onChunk, onEnd);
    }

    async _run(onChunk, onEnd) {
        try {
            for (;;) {
                const bytes = await this._stream.read_bytes_async(65536, GLib.PRIORITY_DEFAULT, this._cancellable);
                if (bytes.get_size() === 0)
                    break;
                await onChunk(bytes.toArray());
                if (this._cancellable.is_cancelled())
                    break;
            }
        } catch {
            // Cancelled, or the pipe failed: either way there is nothing more to read.
        }
        try {
            await this._stream.close_async(GLib.PRIORITY_DEFAULT, null);
        } catch {
            // Nothing to do about a pipe that does not close.
        }
        onEnd();
    }

    /** Stops reading after DRAIN_TIME at the latest, and waits for the pipe to be closed. */
    async finish() {
        if (await settle(this.ended, DRAIN_TIME, null) !== 'done') {
            this._cancellable.cancel();
            await this.ended;
        }
    }
}

function concat(chunks) {
    const result = new Uint8Array(chunks.reduce((sum, chunk) => sum + chunk.length, 0));
    let offset = 0;
    for (const chunk of chunks) {
        result.set(chunk, offset);
        offset += chunk.length;
    }
    return result;
}

function decode(bytes) {
    // Invalid bytes become U+FFFD, and a byte order mark is kept like any other character.
    return new TextDecoder('utf-8', {ignoreBOM: true}).decode(bytes);
}

/** Keeps the first MAX_OUTPUT bytes and drops the rest, so the pipe never fills. */
class Keeper {
    constructor() {
        this._chunks = [];
        this._size = 0;
    }

    add(chunk) {
        if (this._size < MAX_OUTPUT)
            this._chunks.push(chunk.subarray(0, MAX_OUTPUT - this._size));
        this._size += chunk.length;
    }

    get text() {
        return decode(concat(this._chunks));
    }
}

// MARK: - Commands

/**
 * Runs a command with standard input closed. A non-zero exit is not an error.
 * @param {string} executable an absolute path
 * @param {string[]} args
 * @param {import('../script/index.js').Context} context
 * @param {object} options
 * @param {?string} options.cwd
 * @param {Map<string, string>} options.environment
 * @param {number} options.timeout seconds
 * @returns {Promise<{code: number, stdout: string, stderr: string}>}
 */
export async function run(executable, args, context, {cwd, environment, timeout}) {
    if (context.isCancelled())
        throw new Cancelled();
    const child = start(executable, args, {cwd, environment, stdin: false});
    const out = new Keeper();
    const err = new Keeper();
    const readers = [
        new PipeReader(child.subprocess.get_stdout_pipe(), chunk => out.add(chunk)),
        new PipeReader(child.subprocess.get_stderr_pipe(), chunk => err.add(chunk)),
    ];
    let outcome;
    try {
        outcome = await settle(child.subprocess.wait_async(null), timeout, context);
    } finally {
        // Helpers left behind by the CLI may keep the pipes open; they are not needed any more.
        await child.killTree();
        await Promise.all(readers.map(reader => reader.finish()));
    }
    if (outcome === 'cancelled')
        throw new Cancelled();
    if (outcome === 'timeout') {
        const name = baseName(executable).replace(/\.[^.]*$/, '');
        throw new ScriptError('timeout', `${name} timed out after ${Math.trunc(timeout)}s.`);
    }
    const result = {code: child.code, stdout: out.text, stderr: err.text};
    if (child.group !== null) {
        const reason = setsidFailure(executable, result.code, result.stderr);
        if (reason !== null)
            throw startFailure(executable, reason);
    }
    return result;
}

// MARK: - JSON-RPC

// Writing to a server that already exited raises SIGPIPE, which would end this whole program unless it
// is ignored. GLib ignores it as soon as its socket class is set up, which GNOME Shell has long done;
// a plain `gjs` program may not have.
let ignoresBrokenPipes = false;

function ignoreBrokenPipes() {
    if (ignoresBrokenPipes)
        return;
    ignoresBrokenPipes = true;
    try {
        Gio.Socket.new(Gio.SocketFamily.UNIX, Gio.SocketType.STREAM, Gio.SocketProtocol.DEFAULT).close();
    } catch {
        // Without sockets there is no other way to ignore the signal from here.
    }
}

const stripCarriageReturns = text => text.replace(/\r+$/, '');

/** A newline-delimited JSON-RPC 2.0 client whose results keep JSON object order (PROFILE.md §5.6). */
export class RpcClient {
    /**
     * @param {string} executable an absolute path
     * @param {string[]} args
     * @param {string} label what the server is called in error messages
     * @param {import('../script/index.js').Context} context
     * @param {Map<string, string>} environment
     */
    constructor(executable, args, label, context, environment) {
        if (context.isCancelled())
            throw new Cancelled();
        ignoreBrokenPipes();
        this.label = label;
        this.context = context;
        this._nextId = 0;
        // Bounded, so a server that floods its output cannot fill the memory: reading waits for room.
        this._lines = [];
        this._ended = false;
        this._closed = false;
        this._wakeReader = null;
        this._wakeWriter = null;
        this._pending = new Uint8Array(0);
        this._stderr = [];
        this._stderrSize = 0;
        this._stderrPending = new Uint8Array(0);
        this._child = start(executable, args, {cwd: '/', environment, stdin: true});
        this._exited = this._child.subprocess.wait_async(null).catch(() => {});
        this._stdin = this._child.subprocess.get_stdin_pipe();
        this._readers = [
            new PipeReader(this._child.subprocess.get_stdout_pipe(), chunk => this._readStdout(chunk), () => this._endStdout()),
            new PipeReader(this._child.subprocess.get_stderr_pipe(), chunk => this._readStderr(chunk), () => this._endStderr()),
        ];
    }

    // Standard output: lines for `request`.

    async _put(line) {
        while (this._lines.length >= MAX_QUEUED_LINES && !this._closed)
            await new Promise(resolve => (this._wakeWriter = resolve));
        this._lines.push(line);
        this._wakeReader?.();
    }

    async _readStdout(chunk) {
        let pending = this._pending.length === 0 ? chunk : concat([this._pending, chunk]);
        for (let newline = pending.indexOf(0x0a); newline >= 0; newline = pending.indexOf(0x0a)) {
            const line = stripCarriageReturns(decode(pending.subarray(0, newline)));
            pending = pending.subarray(newline + 1);
            await this._put(line);
        }
        // A runaway line without a newline is no JSON-RPC message.
        this._pending = pending.length > MAX_LINE ? new Uint8Array(0) : pending.slice();
    }

    _endStdout() {
        if (this._pending.length > 0)
            this._lines.push(stripCarriageReturns(decode(this._pending)));
        this._pending = new Uint8Array(0);
        this._ended = true;
        this._wakeReader?.();
    }

    /** The next line; null at the end of the output, undefined when `seconds` passed first. */
    async _nextLine(seconds) {
        if (this._lines.length === 0 && !this._ended) {
            const arrived = new Promise(resolve => (this._wakeReader = resolve));
            const outcome = await settle(arrived, seconds, this.context);
            this._wakeReader = null;
            if (outcome === 'cancelled')
                throw new Cancelled();
            if (outcome === 'timeout')
                return undefined;
        }
        if (this._lines.length === 0)
            return null;
        const line = this._lines.shift();
        this._wakeWriter?.();
        return line;
    }

    // Standard error: the last lines say why a server exited.

    _readStderr(chunk) {
        if (this._stderrSize >= MAX_STDERR)
            return;
        this._stderrSize += chunk.length;
        let pending = concat([this._stderrPending, chunk]);
        for (let newline = pending.indexOf(0x0a); newline >= 0; newline = pending.indexOf(0x0a)) {
            this._stderr.push(stripCarriageReturns(decode(pending.subarray(0, newline))));
            pending = pending.subarray(newline + 1);
        }
        this._stderrPending = pending.slice();
    }

    _endStderr() {
        if (this._stderrPending.length > 0)
            this._stderr.push(stripCarriageReturns(decode(this._stderrPending)));
        this._stderrPending = new Uint8Array(0);
    }

    /** Gives the server a moment to exit, so its last standard error lines are read; whether it did. */
    async _hasExited() {
        if (await settle(this._exited, 1, null) !== 'done')
            return false;
        // Standard error reaches its end soon after the exit.
        await settle(this._readers[1].ended, 1, null);
        return true;
    }

    _exitedError() {
        const lines = this._stderr.map(line => line.trim()).filter(line => line !== '');
        // The most recent ERROR line is usually the most useful one.
        const last = lines.findLast(line => line.includes('ERROR')) ?? lines.at(-1) ?? '';
        const detail = firstLine(last);
        return new ScriptError('general', detail ? `${this.label} exited: ${detail}` : `${this.label} exited unexpectedly.`);
    }

    async _write(message) {
        if (this.context.isCancelled())
            throw new Cancelled();
        const bytes = new TextEncoder().encode(`${json.encode(message)}\n`);
        try {
            for (let written = 0; written < bytes.length;) {
                written += await this._stdin.write_bytes_async(
                    new GLib.Bytes(bytes.subarray(written)), GLib.PRIORITY_DEFAULT, null);
            }
        } catch (error) {
            // A server that exited before reading says why on standard error; that beats "broken pipe".
            if (await this._hasExited())
                throw this._exitedError();
            throw new ScriptError('general', `${this.label} connection failed: ${error.message}`);
        }
    }

    /** Sends a notification. */
    async notify(method) {
        await this._write(new Map([['jsonrpc', '2.0'], ['method', method]]));
    }

    /**
     * Sends a request and waits for its response.
     * @param {string} method
     * @param {*} params a script value, or null for none
     * @param {number} timeout seconds
     * @returns {Promise<*>} the response's result, or null when it has none
     */
    async request(method, params, timeout) {
        const id = ++this._nextId;
        const message = new Map([['jsonrpc', '2.0'], ['id', id], ['method', method]]);
        if (params !== null)
            message.set('params', params);
        await this._write(message);

        const deadline = monotonic() + timeout;
        for (;;) {
            const line = await this._nextLine(deadline - monotonic());
            if (line === undefined)
                throw new ScriptError('timeout', `${this.label} did not answer ${method} within ${Math.trunc(timeout)}s.`);
            if (line === null) {
                await this._hasExited();
                throw this._exitedError();
            }
            // Skip non-JSON output, notifications, server-initiated requests and responses to other requests.
            let response;
            try {
                response = json.parse(line);
            } catch (error) {
                if (error instanceof ScriptError)
                    continue;
                throw error;
            }
            if (!(response instanceof Map) || response.has('method') || response.get('id') !== id)
                continue;
            const error = response.get('error');
            if (error instanceof Map) {
                const reason = error.get('message');
                throw new ScriptError('rpc', `${method}: ${typeof reason === 'string' ? reason : json.encode(error)}`);
            }
            return response.get('result') ?? null;
        }
    }

    /** Closing standard input asks the server to shut down; it gets a moment before it is killed. */
    async close() {
        try {
            await this._stdin.close_async(GLib.PRIORITY_DEFAULT, null);
        } catch {
            // The pipe may be broken already.
        }
        await settle(this._exited, 2, null);
        await this._child.killTree();
        // Lines still waiting for room in the queue are not needed any more.
        this._closed = true;
        this._wakeWriter?.();
        await Promise.all(this._readers.map(reader => reader.finish()));
    }
}
