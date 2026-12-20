// The evaluator (SPEC §3–4). One interpreter runs one evaluation: a module load or a call from the host.
//
// Host functions may be asynchronous: a probe waits for a process without blocking the program that
// embeds the interpreter. So the evaluator is written as generators, which a driver (`runSync`, `runAsync`)
// steps through. A generator yields
//
// - a promise, when a host function returned one: the driver waits for it and sends its outcome back;
// - a Spawn, to continue in another generator on an empty native stack;
// - PAUSE, every so often, so an asynchronous driver can let other work run.
//
// Everything else runs synchronously, which is far cheaper than a promise per element.

import {Element, splitNames} from './document.js';
import {
    Cancelled, ScriptError, ScriptFunction, parseNumber, scalarLength, textForm, truthy, typeName,
} from './values.js';

// Limits (SPEC §7).
export const MAX_DEPTH = 256;
export const MAX_STEPS = 1_000_000;
export const MAX_ITEMS = 1_000_000;
export const MAX_SCALARS = 8_388_608;

// How many nested calls run on the native stack before the driver continues the evaluation on an empty
// one. This keeps the deepest script within the engine's stack.
const STACK_CALLS = 16;
// How many elements are evaluated between two chances for the driver to pause.
const PAUSE_STEPS = 256;

const PAUSE = Symbol('pause');

/** Asks the driver to run a generator on an empty native stack and send back its outcome. */
class Spawn {
    constructor(generator) {
        this.generator = generator;
    }
}

function isObject(value) {
    return value !== null && typeof value === 'object' && !Array.isArray(value) && !(value instanceof Map);
}

/** Steps `generator` to its next request, or to its end. */
function advance(stack, input, failed) {
    for (;;) {
        const top = stack[stack.length - 1];
        let result;
        try {
            result = failed ? top.throw(input) : top.next(input);
        } catch (error) {
            stack.pop();
            if (stack.length === 0)
                throw error;
            input = error;
            failed = true;
            continue;
        }
        failed = false;
        if (result.done) {
            stack.pop();
            if (stack.length === 0)
                return {done: true, value: result.value};
            input = result.value;
        } else if (result.value instanceof Spawn) {
            stack.push(result.value.generator);
            input = undefined;
        } else {
            return {done: false, value: result.value};
        }
    }
}

/** Runs an evaluation that needs no asynchronous host function, such as loading a module. */
export function runSync(generator) {
    const stack = [generator];
    let input;
    let failed = false;
    for (;;) {
        const state = advance(stack, input, failed);
        if (state.done)
            return state.value;
        input = undefined;
        failed = false;
        if (state.value !== PAUSE) {
            input = new Error('an asynchronous host function was called where only synchronous ones can run');
            failed = true;
        }
    }
}

/** Runs an evaluation, waiting for asynchronous host functions and pausing when `pause` is given. */
export async function runAsync(generator, pause = null) {
    const stack = [generator];
    let input;
    let failed = false;
    for (;;) {
        const state = advance(stack, input, failed);
        if (state.done)
            return state.value;
        input = undefined;
        failed = false;
        if (state.value === PAUSE) {
            if (pause !== null)
                await pause();
            continue;
        }
        try {
            input = await state.value;
        } catch (error) {
            input = error;
            failed = true;
        }
    }
}

/** A scope: a table (built-ins, prelude) or a single binding on top of a parent. */
export class Env {
    constructor(parent, table = null) {
        this.parent = parent;
        /** @type {Map<string, *>} */
        this.table = table ?? new Map();
    }

    static bind(parent, name, value) {
        return new Env(parent, new Map([[name, value]]));
    }

    /** The value bound to `name`, or undefined when it is not bound (no script value is undefined). */
    lookup(name) {
        for (let env = this; env !== null; env = env.parent) {
            const value = env.table.get(name);
            if (value !== undefined)
                return value;
        }
        return undefined;
    }
}

/** The arguments of a built-in call, with typed accessors. */
export class Call {
    constructor(element, args, interpreter) {
        this.element = element;
        this.args = args;
        this.interpreter = interpreter;
    }

    get attributes() {
        return this.element.attributes;
    }

    get context() {
        return this.interpreter.context;
    }

    flag(name) {
        const value = this.attributes.get(name);
        if (value === undefined || value === 'false')
            return false;
        if (value === 'true')
            return true;
        throw ScriptError.script(`${name} must be true or false, not ${value}`);
    }

    typeError(index, expected) {
        return ScriptError.script(
            `<${this.element.name}> argument ${index + 1} must be a ${expected}, not ${typeName(this.args[index])}`);
    }

    string(index) {
        const value = this.args[index];
        if (typeof value !== 'string')
            throw this.typeError(index, 'string');
        return value;
    }

    optionalString(index) {
        return this.args[index] === null ? null : this.string(index);
    }

    number(index) {
        const value = this.args[index];
        if (typeof value !== 'number')
            throw this.typeError(index, 'number');
        return value;
    }

    integer(index) {
        const value = this.number(index);
        if (!Number.isInteger(value) || Math.abs(value) >= 1e15)
            throw this.typeError(index, 'integer');
        return value;
    }

    list(index) {
        const value = this.args[index];
        if (!Array.isArray(value))
            throw this.typeError(index, 'list');
        return value;
    }

    map(index) {
        const value = this.args[index];
        if (!(value instanceof Map))
            throw this.typeError(index, 'map');
        return value;
    }

    function(index) {
        const value = this.args[index];
        if (!(value instanceof ScriptFunction))
            throw this.typeError(index, 'fn');
        return value;
    }

    /** Calls a script function: a generator, for `yield*` in a built-in that is a generator function. */
    call(fn, args) {
        return this.interpreter.apply(fn, args, this.element);
    }
}

/** A built-in or host function (SPEC §6.1). */
export class Builtin {
    /**
     * @param {string} name
     * @param {number} minArgs
     * @param {?number} maxArgs null means any number
     * @param {Set<string>} attributes
     * @param {boolean} effectful effectful functions are unavailable while modules load; each call may
     *   supply their implementation
     * @param {?(call: Call) => *} run returns the value, a promise of it (an asynchronous host function),
     *   or a generator of the evaluator (a function that calls script functions)
     */
    constructor(name, minArgs, maxArgs, attributes, effectful, run) {
        this.name = name;
        this.minArgs = minArgs;
        this.maxArgs = maxArgs;
        this.attributes = attributes;
        this.effectful = effectful;
        this.run = run;
    }
}

/** Rejects function results over the collection and string limits (SPEC §7). */
export function checkSize(value) {
    if (typeof value === 'string') {
        checkScalars(value.length > MAX_SCALARS ? scalarLength(value) : 0);
    } else if (Array.isArray(value)) {
        checkItems(value.length);
    } else if (value instanceof Map) {
        if (value.size > MAX_ITEMS)
            throw ScriptError.script(`a map has more than ${MAX_ITEMS} items`);
    }
    return value;
}

/** Checks a list's length before it is built. */
export function checkItems(count) {
    if (count > MAX_ITEMS)
        throw ScriptError.script(`a list has more than ${MAX_ITEMS} items`);
}

/** Checks a string's length before it is built. */
export function checkScalars(count) {
    if (count > MAX_SCALARS)
        throw ScriptError.script(`a string has more than ${MAX_SCALARS} characters`);
}

/** One `<get path>` step: anything that does not resolve is null. */
export function step(value, key) {
    if (value instanceof Map)
        return value.get(key) ?? null;
    if (Array.isArray(value)) {
        if (!/^[0-9]+$/.test(key))
            return null;
        const index = Number(key);
        return index < value.length ? value[index] : null;
    }
    return null;
}

function isStackOverflow(error) {
    return error instanceof Error && error.name === 'InternalError' && /recursion/.test(error.message);
}

/** Adds the element's location to script errors raised below it that have none yet. */
function located(element, error) {
    if (error instanceof ScriptError) {
        if (error.kind === 'script' && !error.located)
            return new ScriptError('script', `${element.location}: ${error.message}`, true);
        return error;
    }
    if (isStackOverflow(error))
        return new ScriptError('script', `${element.location}: the script nests too deeply`, true);
    return error;
}

export class Interpreter {
    /** @param {?import('./context.js').Context} context the call's context; null while a module loads */
    constructor(context) {
        this.context = context;
        this.depth = 0;
        this.steps = 0;
        // Inside <finally>, cancellation is not checked so cleanup can finish.
        this.finallyDepth = 0;
    }

    *evalBlock(nodes, env) {
        let result = null;
        for (const node of nodes) {
            if (node instanceof Element && node.name === 'let') {
                env = yield* this._bind(node, env);
                result = null;
            } else {
                result = yield* this.eval(node, env);
            }
        }
        return result;
    }

    /** Evaluates `<let>` elements in order and returns the scope with all of them bound. */
    *evalBindings(lets, env) {
        for (const element of lets)
            env = yield* this._bind(element, env);
        return env;
    }

    /** A child block of `element` that is not an element of its own in the evaluation (a map entry, a branch). */
    *_evalPart(element, nodes, env) {
        try {
            return yield* this.evalBlock(nodes, env);
        } catch (error) {
            throw located(element, error);
        }
    }

    *_bind(element, env) {
        const name = element.attributes.get('name');
        if (name === undefined)
            throw element.error('<let> needs a name');
        const children = element.children;
        // A single <fn> can see its own name, so it can call itself.
        if (children.length === 1 && children[0] instanceof Element && children[0].name === 'fn') {
            const scope = Env.bind(env, name, null);
            scope.table.set(name, closure(children[0], scope, name));
            return scope;
        }
        return Env.bind(env, name, yield* this._evalPart(element, children, env));
    }

    *eval(node, env) {
        if (typeof node === 'string')
            return node;
        try {
            return yield* this._evalElement(node, env);
        } catch (error) {
            throw located(node, error);
        }
    }

    *_evalAll(nodes, env, from = 0) {
        const values = [];
        for (let i = from; i < nodes.length; i++)
            values.push(yield* this.eval(nodes[i], env));
        return values;
    }

    *_evalElement(element, env) {
        this.steps++;
        if (this.steps > MAX_STEPS)
            throw ScriptError.script(`the evaluation took more than ${MAX_STEPS} steps`);
        const context = this.context;
        if (context !== null && this.finallyDepth === 0) {
            if (context.isCancelled())
                throw new Cancelled();
            if (this.steps % PAUSE_STEPS === 0) {
                yield PAUSE;
                if (context.isCancelled())
                    throw new Cancelled();
            }
        }

        const children = element.children;
        switch (element.name) {
        case 's':
            return element.rawText;
        case 'num': {
            const number = parseNumber(element.rawText);
            if (number === null)
                throw ScriptError.script(`not a number: ${element.rawText}`);
            return number;
        }
        case 'true':
            return true;
        case 'false':
            return false;
        case 'null':
            return null;
        case 'list':
            return yield* this._evalAll(children, env);
        case 'map': {
            const result = new Map();
            for (const entry of element.elementChildren) {
                if (result.has(entry.name))
                    throw entry.error(`duplicate key ${entry.name}`);
                result.set(entry.name, yield* this._evalPart(entry, entry.children, env));
            }
            return result;
        }
        case 'get':
            return this._get(element, env);
        case 'let':
            throw ScriptError.script('<let> is only allowed in a block');
        case 'do':
            return yield* this.evalBlock(children, env);
        case 'fn':
            return closure(element, env, 'fn');
        case 'call': {
            if (children.length === 0)
                throw ScriptError.script('<call> needs a function');
            const fn = yield* this.eval(children[0], env);
            if (!(fn instanceof ScriptFunction))
                throw ScriptError.script('<call> needs a function as its first child');
            return yield* this.apply(fn, yield* this._evalAll(children, env, 1), element);
        }
        case 'if':
            if (children.length !== 2 && children.length !== 3)
                throw ScriptError.script('<if> needs two or three children');
            if (truthy(yield* this.eval(children[0], env)))
                return yield* this.eval(children[1], env);
            return children.length === 3 ? yield* this.eval(children[2], env) : null;
        case 'when':
            if (children.length === 0)
                throw ScriptError.script('<when> needs a test');
            return truthy(yield* this.eval(children[0], env)) ? yield* this.evalBlock(children.slice(1), env) : null;
        case 'cond':
            for (const branch of element.elementChildren) {
                if (branch.name === 'else')
                    return yield* this._evalPart(branch, branch.children, env);
                if (branch.children.length === 0)
                    throw branch.error('<case> needs a test');
                if (truthy(yield* this.eval(branch.children[0], env)))
                    return yield* this._evalPart(branch, branch.children.slice(1), env);
            }
            return null;
        case 'and': {
            let value = true;
            for (const child of children) {
                value = yield* this.eval(child, env);
                if (!truthy(value))
                    return value;
            }
            return value;
        }
        case 'or': {
            let value = null;
            for (const child of children) {
                value = yield* this.eval(child, env);
                if (truthy(value))
                    return value;
            }
            return value;
        }
        case 'for':
            return yield* this._evalFor(element, env);
        case 'fail': {
            let message = '';
            for (const child of children)
                message += textForm(yield* this.eval(child, env));
            throw new ScriptError(element.attributes.get('kind') ?? 'general', message);
        }
        case 'raise': {
            const error = children.length === 1 ? yield* this.eval(children[0], env) : null;
            const kind = error instanceof Map ? error.get('kind') : null;
            const text = error instanceof Map ? error.get('message') : null;
            if (typeof kind !== 'string' || typeof text !== 'string')
                throw ScriptError.script('<raise> needs a map with string kind and message');
            if (kind === 'script')
                throw ScriptError.script('a script cannot raise kind script');
            throw new ScriptError(kind, text);
        }
        case 'try':
            return yield* this._evalTry(element, env);
        }
        return yield* this._evalCall(element, env);
    }

    _get(element, env) {
        const name = element.attributes.get('name');
        if (name === undefined)
            throw ScriptError.script('<get> needs a name');
        let value = env.lookup(name);
        if (value === undefined)
            throw ScriptError.script(`unbound variable ${name}`);
        const path = element.attributes.get('path');
        if (path !== undefined) {
            for (const key of path.split('.'))
                value = step(value, key);
        }
        return value;
    }

    *_evalFor(element, env) {
        const name = element.attributes.get('name');
        if (name === undefined)
            throw ScriptError.script('<for> needs a name');
        if (element.children.length === 0)
            throw ScriptError.script('<for> needs a list');
        const items = yield* this.eval(element.children[0], env);
        if (!Array.isArray(items))
            throw ScriptError.script('<for> needs a list as its first child');
        const body = element.children.slice(1);
        const indexName = element.attributes.get('index');
        const results = [];
        for (let index = 0; index < items.length; index++) {
            let scope = Env.bind(env, name, items[index]);
            if (indexName !== undefined)
                scope = Env.bind(scope, indexName, index);
            const result = yield* this.evalBlock(body, scope);
            if (result !== null)
                results.push(result);
        }
        return results;
    }

    *_evalTry(element, env) {
        const body = [];
        let handler = null;
        let cleanup = null;
        for (const child of element.children) {
            if (child instanceof Element && (child.name === 'catch' || child.name === 'finally')) {
                if (child.name === 'catch') {
                    if (handler !== null || cleanup !== null)
                        throw child.error('misplaced <catch>');
                    handler = child;
                } else {
                    if (cleanup !== null)
                        throw child.error('misplaced <finally>');
                    cleanup = child;
                }
            } else {
                if (handler !== null || cleanup !== null)
                    throw element.error('<catch> and <finally> must come last');
                body.push(child);
            }
        }
        if (handler === null && cleanup === null)
            throw ScriptError.script('<try> needs <catch> or <finally>');

        let result = null;
        let failed = false;
        let pending = null;
        try {
            result = yield* this.evalBlock(body, env);
        } catch (error) {
            if (handler !== null && error instanceof ScriptError && error.kind !== 'script' &&
                catches(handler, error.kind)) {
                const name = handler.attributes.get('name');
                const scope = name !== undefined ? Env.bind(env, name, error.asValue()) : env;
                try {
                    result = yield* this._evalPart(handler, handler.children, scope);
                } catch (nested) {
                    failed = true;
                    pending = nested;
                }
            } else {
                failed = true;
                pending = error;
            }
        }

        if (cleanup !== null) {
            this.finallyDepth++;
            try {
                yield* this._evalPart(cleanup, cleanup.children, env);
            } finally {
                this.finallyDepth--;
            }
        }
        if (failed)
            throw pending;
        return result;
    }

    *_evalCall(element, env) {
        const bound = env.lookup(element.name);
        if (bound === undefined)
            throw ScriptError.script(`unknown element <${element.name}>`);
        if (!(bound instanceof ScriptFunction))
            throw ScriptError.script(`<${element.name}> is a ${typeName(bound)}, not a function`);
        return yield* this.apply(bound, yield* this._evalAll(element.children, env), element);
    }

    /** Calls a function with evaluated arguments; `element` is where the call is written. */
    *apply(fn, args, element) {
        this.depth++;
        try {
            if (this.depth > MAX_DEPTH)
                throw ScriptError.script(`calls nest deeper than ${MAX_DEPTH}`);
            if (this.depth % STACK_CALLS === 0)
                return yield new Spawn(this._call(fn, args, element));
            return yield* this._call(fn, args, element);
        } finally {
            this.depth--;
        }
    }

    *_call(fn, args, element) {
        const builtin = fn.builtin;
        if (builtin !== null) {
            const count = args.length;
            if (count < builtin.minArgs || (builtin.maxArgs !== null && count > builtin.maxArgs)) {
                const expected = builtin.maxArgs === builtin.minArgs
                    ? `${builtin.minArgs}`
                    : `${builtin.minArgs}–${builtin.maxArgs ?? 'any'}`;
                throw ScriptError.script(`<${builtin.name}> takes ${expected} arguments, got ${count}`);
            }
            let run = builtin.run;
            if (builtin.effectful) {
                if (this.context === null)
                    throw ScriptError.script(`<${builtin.name}> is not available while a module loads`);
                run = this.context.functions.get(builtin.name) ?? run;
            }
            if (run === null)
                throw ScriptError.script(`<${builtin.name}> is not available`);
            let result = run(new Call(element, args, this));
            if (isObject(result)) {
                if (typeof result.next === 'function')
                    result = yield* result;
                else if (typeof result.then === 'function')
                    result = yield result;
            }
            return checkSize(result);
        }

        if (element.name === fn.name && element.attributes.size > 0)
            throw ScriptError.script('calls of user functions take no attributes');
        if (args.length !== fn.params.length)
            throw ScriptError.script(`${fn.name} takes ${fn.params.length} arguments, got ${args.length}`);
        let scope = fn.env;
        for (let i = 0; i < args.length; i++)
            scope = Env.bind(scope, fn.params[i], args[i]);
        return yield* this.evalBlock(fn.body, scope);
    }
}

function closure(element, env, name) {
    const params = splitNames(element.attributes.get('params') ?? '');
    if (new Set(params).size !== params.length)
        throw element.error('duplicate parameter names');
    return new ScriptFunction(name, {params, body: element.children, env});
}

function catches(handler, kind) {
    const kinds = handler.attributes.get('kinds');
    return kinds === undefined || kinds.split(' ').includes(kind);
}
