// Runs the shared conformance tests: lang/conformance and core/conformance (see their READMEs).

import {Context, Interpreter, ScriptError, ScriptFunction, equals, json, parseDocument, time, withoutNulls}
    from '../script/index.js';

function describe(value) {
    try {
        return json.encode(value);
    } catch {
        return String(value);
    }
}

function label(test) {
    return `${test.location} ${test.attributes.get('name') ?? ''}`;
}

/** Runs `body` and gives its value or the script error it raised. */
async function outcome(body) {
    try {
        return {value: await body()};
    } catch (error) {
        if (error instanceof ScriptError)
            return {error};
        throw error;
    }
}

export class Runner {
    /**
     * @param {import('../script/index.js').Engine} engine
     * @param {import('./harness.js').Failures} failures
     * @param {(name: string) => *} zoneNamed turns a test's `zone` into the context's time zone
     */
    constructor(engine, failures, zoneNamed = name => name) {
        this.engine = engine;
        this.failures = failures;
        this.zoneNamed = zoneNamed;
        this.count = 0;
    }

    context(test, functions = {}) {
        const now = time.parseTime(test.attributes.get('now') ?? '2026-01-01T00:00:00Z');
        const zone = this.zoneNamed(test.attributes.get('zone') ?? 'UTC');
        if (now === null || zone === null)
            throw new Error(`${test.location}: bad now or zone`);
        return new Context({functions, now: () => now, zone});
    }

    async check(test, result) {
        const fail = message => this.failures.add(`${label(test)}: ${message}`);
        const children = new Map(test.elementChildren.map(child => [child.name, child]));
        if (children.has('expect')) {
            if (result.error)
                return fail(`unexpected error ${result.error.kind}: ${result.error.message}`);
            const expected = await outcome(() => this.engine.evaluate(children.get('expect').children, new Context()));
            if (expected.error)
                return fail(`<expect> failed: ${expected.error.message}`);
            const a = withoutNulls(result.value);
            const e = withoutNulls(expected.value);
            if (!equals(a, e))
                fail(`expected ${describe(e)}, got ${describe(a)}`);
        } else if (children.has('error')) {
            if (!result.error)
                return fail(`expected an error, got ${describe(result.value)}`);
            const attributes = children.get('error').attributes;
            const {kind, message} = result.error;
            if (attributes.has('kind') && attributes.get('kind') !== kind)
                fail(`expected kind ${attributes.get('kind')}, got ${kind}: ${message}`);
            if (attributes.has('message') && attributes.get('message') !== message)
                fail(`expected message ${attributes.get('message')}, got ${message}`);
            if (attributes.has('contains') && !message.includes(attributes.get('contains')))
                fail(`expected message containing ${attributes.get('contains')}, got ${message}`);
        } else {
            fail('needs <expect> or <error>');
        }
        return undefined;
    }

    /** Expression tests: <tests> with <run> blocks. */
    async runTests(root) {
        for (const test of root.elementChildren) {
            this.count++;
            const run = test.elementChildren.find(child => child.name === 'run');
            const context = this.context(test);
            await this.check(test, await outcome(() => this.engine.evaluate(run.children, context)));
        }
    }

    /** A <stub>: a function evaluated in the global scope when the host function is called. */
    stub(stub) {
        const params = (stub.attributes.get('params') ?? '').split(' ').filter(param => param !== '');
        const fn = new ScriptFunction(stub.attributes.get('name'), {params, body: stub.children, env: this.engine.globalEnv});
        return call => new Interpreter(null).apply(fn, call.args, call.element);
    }

    /**
     * Module tests: <module-tests> with <stub> elements.
     * @param {import('../script/index.js').Element} root
     * @param {(context: Context) => Promise<*>} call calls the module's entry with the test's context
     */
    async runModuleTests(root, call) {
        for (const test of root.elementChildren) {
            this.count++;
            const stubs = new Map(test.elementChildren
                .filter(child => child.name === 'stub')
                .map(child => [child.attributes.get('name'), this.stub(child)]));
            const context = this.context(test, stubs);
            await this.check(test, await outcome(() => call(context)));
        }
    }
}

export {parseDocument};
