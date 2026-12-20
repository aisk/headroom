// Runs provider scripts end to end against fake CLIs, exercising the probes; and keeps the host's own
// tables (PROFILE.md §5, §9) in step with the profile and the provider scripts.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {assert, assertEqual, assertThrows, path, test} from './harness.js';
import {fetch, loadProviders} from '../profile/catalog.js';
import {PROBE_NAMES, UsageError} from '../profile/profile.js';
import {loginShellPath, processEnvironment, searchDirectories} from '../probes/locate.js';
import * as process from '../probes/process.js';
import {CLIS, ProbeSession, claudeProjectName, versionText} from '../probes/session.js';
import {Cancelled, Context, ScriptError} from '../script/index.js';

const CORE = Gio.File.new_for_path(path('core'));

const FAKE_RPC_SERVER = `
while IFS= read -r line; do
  id=$(printf '%s' "$line" | sed -nE 's/.*"id":([0-9]+).*/\\1/p')
  [ -z "$id" ] && continue
  case "$line" in
    *'"initialize"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{}}\\n' "$id" ;;
    *'"account/read"'*) ACCOUNT ;;
    *'"account/rateLimits/read"'*) LIMITS ;;
  esac
done
`;

/** A folder of fake CLIs that comes first on the search path the probes see. */
class Sandbox {
    constructor() {
        this.directory = GLib.dir_make_tmp('headroom-probe-test-XXXXXX');
        this.environment = processEnvironment();
        this.environment.set('PATH', `${this.directory}:${this.environment.get('PATH') || '/usr/bin:/bin'}`);
        // The probes must not touch the real data directory.
        this.environment.set('XDG_DATA_HOME', `${this.directory}/data`);
    }

    file(name) {
        return `${this.directory}/${name}`;
    }

    install(name, script) {
        GLib.file_set_contents(this.file(name), `#!/bin/sh\n${script}`);
        GLib.chmod(this.file(name), 0o755);
        return this.file(name);
    }

    read(name) {
        return new TextDecoder().decode(GLib.file_get_contents(this.file(name))[1]);
    }

    codexServer(account, limits) {
        this.install('codex', `echo "$@" > "$0.args"\n${FAKE_RPC_SERVER.replace('ACCOUNT', account).replace('LIMITS', limits)}`);
    }

    session(context, options = {}) {
        return new ProbeSession(context, {environment: this.environment, ...options});
    }

    async fetch(id) {
        const provider = (await loadProviders(CORE)).find(one => one.id === id);
        return fetch(provider, new Context(), {environment: this.environment});
    }

    run(name, timeout, context = new Context()) {
        return process.run(this.file(name), [], context, {cwd: null, environment: this.environment, timeout});
    }

    remove() {
        GLib.spawn_command_line_sync(`rm -rf ${GLib.shell_quote(this.directory)}`);
    }
}

function sandboxed(name, body) {
    test(name, async () => {
        const sandbox = new Sandbox();
        try {
            await body(sandbox);
        } finally {
            sandbox.remove();
        }
    });
}

const seconds = () => GLib.get_monotonic_time() / 1_000_000;
const isRunning = pid => GLib.file_test(`/proc/${pid}`, GLib.FileTest.EXISTS);
const sleep = duration => new Promise(resolve => GLib.timeout_add(GLib.PRIORITY_DEFAULT, duration * 1000, () => {
    resolve();
    return GLib.SOURCE_REMOVE;
}));

// MARK: - Host tables

test('every profile probe is implemented', () => {
    assertEqual([...new ProbeSession(new Context()).functions().keys()].sort(), [...PROBE_NAMES].sort());
});

test('scripts agree with the host table', async () => {
    const providers = await loadProviders(CORE);
    assertEqual(providers.map(provider => provider.id), [...CLIS.keys()].sort());
    for (const provider of providers) {
        const cli = CLIS.get(provider.id);
        assertEqual(provider.binary, cli.binary, provider.id);
        assertEqual(provider.overrideEnv, cli.overrideVariable, provider.id);
        // The host's version gate and the script's own check must use the same minimum.
        const scriptMinimum = provider.module.get('min-version') ?? null;
        assertEqual(scriptMinimum, cli.minimum === null ? null : versionText(cli.minimum), provider.id);
    }
});

test('the search path keeps absolute directories once and adds common ones', () => {
    const environment = new Map([['HOME', '/home/me'], ['PATH', '/a:relative::~/bin:/a: /b ']]);
    const directories = searchDirectories(environment, ['/c:/b']);
    assertEqual(directories.slice(0, 5), ['/a', '/home/me/bin', '/b', '/c', '/home/me/.local/bin']);
    assert(directories.includes('/usr/bin') && !directories.includes('relative'));
});

sandboxed('the login shell says its PATH', async sandbox => {
    const withShell = name => new Map([...sandbox.environment, ['SHELL', sandbox.file(name)]]);
    // Called as: shell -l -i -c <command>
    sandbox.install('shell', 'echo noise\nPATH=/from/profile:/usr/bin\neval "$4"\n');
    assertEqual(await loginShellPath(withShell('shell'), new Context()), '/from/profile:/usr/bin');
    assertEqual(await loginShellPath(withShell('missing'), new Context()), null);
    assertEqual(await loginShellPath(new Map(), new Context()), null);
    // A startup file that never finishes is given up on.
    sandbox.install('stuck', 'sleep 60\n');
    assertEqual(await loginShellPath(withShell('stuck'), new Context()), null);
});

// MARK: - Processes

sandboxed('process output and exit code', async sandbox => {
    sandbox.install('both', 'echo out; echo err >&2; exit 3\n');
    assertEqual(await sandbox.run('both', 10), {code: 3, stdout: 'out\n', stderr: 'err\n'});
});

sandboxed('process output is bounded and standard input is closed', async sandbox => {
    sandbox.install('flood', 'cat; head -c 3000000 /dev/zero | tr "\\0" x; printf "\\377é" >&2\n');
    const result = await sandbox.run('flood', 20);
    assertEqual(result.code, 0);
    assertEqual(result.stdout.length, process.MAX_OUTPUT);
    assertEqual(result.stderr, '\ufffdé');
});

sandboxed('a process that cannot start says why', async sandbox => {
    GLib.file_set_contents(sandbox.file('plain'), 'not a program');
    GLib.file_set_contents(sandbox.file('lost'), '#!/no/such/interpreter\n');
    GLib.chmod(sandbox.file('lost'), 0o755);
    for (const name of ['missing', 'plain', 'lost']) {
        const error = await assertThrows(() => sandbox.run(name, 5), e => e instanceof ScriptError);
        assertEqual(error.kind, 'general');
        assert(error.message.startsWith(`Failed to start ${name}: `), error.message);
    }
});

sandboxed('a process timeout kills the process tree', async sandbox => {
    sandbox.install('slow', 'sleep 30 &\necho $! > "$0.child"\nsleep 30\n');
    const start = seconds();
    const error = await assertThrows(() => sandbox.run('slow', 1), e => e instanceof ScriptError);
    assertEqual([error.kind, error.message], ['timeout', 'slow timed out after 1s.']);
    assert(seconds() - start < 10, 'took too long');
    await sleep(0.2);
    assert(!isRunning(sandbox.read('slow.child').trim()), 'the child of the CLI is still running');
});

sandboxed('cancelling stops a running process', async sandbox => {
    sandbox.install('slow', 'sleep 30 &\necho $! > "$0.child"\nsleep 30\n');
    const context = new Context();
    const start = seconds();
    const pending = assertThrows(() => sandbox.run('slow', 20, context), e => e instanceof Cancelled);
    await sleep(0.5);
    context.cancel();
    await pending;
    assert(seconds() - start < 10, 'took too long');
    await sleep(0.2);
    assert(!isRunning(sandbox.read('slow.child').trim()), 'the child of the CLI is still running');
});

sandboxed('a detached helper does not hold the output', async sandbox => {
    sandbox.install('cli', 'setsid sleep 15 &\nsleep 1\necho hello\n');
    const start = seconds();
    assertEqual(await sandbox.run('cli', 20), {code: 0, stdout: 'hello\n', stderr: ''});
    assert(seconds() - start < 8, 'took too long');
});

// MARK: - Providers

sandboxed('the codex probe speaks JSON-RPC', async sandbox => {
    sandbox.codexServer(
        'printf \'not json\\n{"jsonrpc":"2.0","method":"noise"}\\n\'; ' +
        'printf \'{"jsonrpc":"2.0","id":%s,"result":{"account":{"type":"chatgpt","email":"a@b.c","planType":"plus"}}}\\n\' "$id"',
        'printf \'{"jsonrpc":"2.0","id":%s,"result":{"rateLimits":{"primary":{"usedPercent":12,' +
        '"windowDurationMins":300},"secondary":{"usedPercent":30,"windowDurationMins":10080}}}}\\n\' "$id"');

    const snapshot = await sandbox.fetch('codex');

    assertEqual(snapshot.windows.map(window => window.label), ['5-hour', 'Weekly']);
    assertEqual(snapshot.windows.map(window => window.used), [12, 30]);
    assertEqual(snapshot.account, 'a@b.c');
    assertEqual(snapshot.plan, 'Plus');
    assertEqual(sandbox.read('codex.args'), '-s read-only -a never app-server\n');
});

sandboxed('codex RPC errors reach the script', async sandbox => {
    sandbox.codexServer(
        'printf \'{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"nope"}}\\n\' "$id"',
        'printf \'{"jsonrpc":"2.0","id":%s,"error":{"code":1,"message":"unexpected status 401 Unauthorized"}}\\n\' "$id"');

    const error = await assertThrows(() => sandbox.fetch('codex'), e => e instanceof UsageError);
    assertEqual(error.signIn, true);
    assertEqual(error.message, 'Codex login expired or is invalid. Run `codex login`.');
});

sandboxed('a codex server exit is reported', async sandbox => {
    sandbox.install('codex', "echo 'ERROR bad config' >&2; exit 1\n");
    const error = await assertThrows(() => sandbox.fetch('codex'), e => e instanceof UsageError);
    assertEqual(error.message, 'codex app-server exited: ERROR bad config');
});

sandboxed('a codex server that does not answer times out', async sandbox => {
    sandbox.install('codex', 'sleep 30\n');
    const context = new Context();
    const rpc = new process.RpcClient(sandbox.file('codex'), [], 'codex app-server', context, sandbox.environment);
    try {
        const error = await assertThrows(() => rpc.request('initialize', null, 1), e => e instanceof ScriptError);
        assertEqual([error.kind, error.message], ['timeout', 'codex app-server did not answer initialize within 1s.']);
    } finally {
        await rpc.close();
    }
});

sandboxed('the version gate refuses an old CLI even if the script skips the check', async sandbox => {
    sandbox.install('grok', 'echo "$@" >> "$0.calls"\necho "grok 1.0.0"\n');
    const session = sandbox.session(new Context());
    try {
        const error = await assertThrows(() => session.functions().get('grok-usage')(), e => e instanceof ScriptError);
        assertEqual(error.kind, 'script');
    } finally {
        await session.close();
    }
    // Only the version was asked; `grok usage` never ran.
    assertEqual(sandbox.read('grok.calls'), '--version\n');
});

sandboxed('grok runs end to end', async sandbox => {
    sandbox.install(
        'grok',
        'if [ "$1" = "--version" ]; then echo "grok 2.3.1"; exit 0; fi\n' +
        'echo \'{"status":"ok","period":"weekly","usedPercent":42,"plan":"SuperGrok"}\'\n');

    const snapshot = await sandbox.fetch('grok');

    assertEqual(snapshot.windows[0].label, 'Weekly');
    assertEqual(snapshot.windows[0].used, 42);
    assertEqual(snapshot.plan, 'SuperGrok');
});

sandboxed('agy runs in a temporary directory without a browser', async sandbox => {
    const report = sandbox.file('agy.env');
    sandbox.install(
        'agy',
        'if [ "$1" = "--version" ]; then echo "agy 1.2.0"; exit 0; fi\n' +
        `{ pwd; echo "$BROWSER"; echo "$AGY_CLI_DISABLE_AUTO_UPDATE"; command -v open; } > "${report}"\n` +
        'open https://example.com && echo opened >> "$0.opened"\n' +
        'echo \'{"status":"ok","buckets":[]}\'\n');

    // No buckets: the script reports that, which is fine here.
    await assertThrows(() => sandbox.fetch('antigravity'), e => e instanceof UsageError);

    const [cwd, browser, noUpdate, openPath] = sandbox.read('agy.env').split('\n');
    assert(cwd.includes('headroom-agy-'), cwd);
    assertEqual(browser, `${cwd}/bin/no-browser`);
    assertEqual(noUpdate, 'true');
    assertEqual(openPath, `${cwd}/bin/open`);
    assert(!GLib.file_test(sandbox.file('agy.opened'), GLib.FileTest.EXISTS), 'the browser launcher succeeded');
    assert(!GLib.file_test(cwd, GLib.FileTest.EXISTS), 'the temporary directory is removed after the fetch');
});

sandboxed('claude runs in its probe directory and its transcripts are removed', async sandbox => {
    const config = sandbox.file('claude-config');
    sandbox.environment.set('CLAUDE_CONFIG_DIR', config);
    sandbox.install(
        'claude',
        'if [ "$1" = "--version" ]; then echo "2.1.0 (Claude Code)"; exit 0; fi\n' +
        'if [ "$1" = "auth" ]; then echo \'{"loggedIn":true,"authMethod":"claude.ai","email":"me@example.com","subscriptionType":"max"}\'; exit 0; fi\n' +
        '{ pwd; echo "$NO_COLOR"; echo "$@"; cat "$3"; echo; } > "$0.usage"\n' +
        'project="$CLAUDE_CONFIG_DIR/projects/$(pwd | sed "s/[^A-Za-z0-9]/-/g")"\n' +
        'mkdir -p "$project/nested" && echo transcript > "$project/nested/session.jsonl"\n' +
        'mkdir -p "$CLAUDE_CONFIG_DIR/projects/other" && echo "$project" > "$0.project"\n' +
        'printf "Current session: 25%% used · resets 3am\\n"\n');

    const snapshot = await sandbox.fetch('claude');

    assertEqual(snapshot.windows.map(window => window.used), [25]);
    const probe = `${sandbox.directory}/data/Headroom/ClaudeProbe`;
    const [cwd, noColor, args, settings] = sandbox.read('claude.usage').split('\n');
    assertEqual(cwd, probe);
    assertEqual(noColor, '1');
    assertEqual(args, `--strict-mcp-config --settings ${probe}/probe-settings.json /usage`);
    assertEqual(settings, '{"remoteControlAtStartup":false,"disableAllHooks":true}');
    const project = sandbox.read('claude.project').trim();
    assert(project.endsWith('-Headroom-ClaudeProbe'), project);
    assert(!GLib.file_test(project, GLib.FileTest.EXISTS), 'the probe transcripts are still there');
    assert(GLib.file_test(`${config}/projects/other`, GLib.FileTest.EXISTS), 'another project was removed');
});

test('claude project names', () => {
    assertEqual(
        claudeProjectName('/Users/me/Library/Application Support/Headroom/ClaudeProbe'),
        '-Users-me-Library-Application-Support-Headroom-ClaudeProbe');
});

sandboxed('a missing CLI is not found', async sandbox => {
    const session = sandbox.session(new Context(), {directories: [sandbox.directory]});
    const error = await assertThrows(() => session.functions().get('codex-usage')(), e => e instanceof ScriptError);
    assertEqual([error.kind, error.message], ['not-found', 'Codex CLI not found.']);
});
