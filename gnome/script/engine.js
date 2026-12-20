// The embedding interface (SPEC §6): engines, host functions, preludes, modules and calls.

import {standardLibrary} from './builtins.js';
import {Element, SPECIAL_FORMS, parseDocument, validateBlock} from './document.js';
import {Builtin, Env, Interpreter, runAsync, runSync} from './interpreter.js';
import {ScriptError, ScriptFunction} from './values.js';

export const LANGUAGE_VERSION = '1';

/** A loaded module: its top-level bindings, readable and callable by name. */
export class Module {
    constructor(file, lets, env) {
        this.file = file;
        /** @type {Map<string, Element>} */
        this._lets = lets;
        this._env = env;
    }

    get names() {
        return [...this._lets.keys()];
    }

    has(name) {
        return this._lets.has(name);
    }

    /** A top-level value by name; undefined when the module does not bind it. */
    get(name) {
        return this._lets.has(name) ? this._env.lookup(name) : undefined;
    }

    /**
     * Calls a top-level function. The promise is rejected with a ScriptError, or with Cancelled when the
     * context was cancelled.
     */
    async call(name, args, context) {
        const fn = this.get(name);
        if (!(fn instanceof ScriptFunction))
            throw ScriptError.script(`${this.file}: ${name} is not a function`);
        const at = this._lets.get(name);
        return runAsync(
            new Interpreter(context).apply(fn, [...args], new Element(name, new Map(), at.file, at.line)), context.pause);
    }
}

/** Built-ins, registered host functions and preludes, shared by every module loaded with it. */
export class Engine {
    /** @param {?string} profile the profile modules must name, or null */
    constructor(profile = null) {
        this.profile = profile;
        /** @type {Map<string, Builtin>} */
        this.functions = standardLibrary();
        this._builtinEnv = new Env(null);
        this._globalEnv = new Env(this._builtinEnv);
        this._loadedModule = false;
        this._sealed = false;
    }

    /**
     * Adds a host function (SPEC §6.1). Effectful ones may leave `run` to each call's context.
     * @param {string} name
     * @param {number} minArgs
     * @param {?number} maxArgs null means any number
     * @param {?Function} run takes a Call; returns the value, or for an effectful function possibly a
     *   promise of it
     * @param {{attributes?: Iterable<string>, effectful?: boolean}} [options]
     */
    register(name, minArgs, maxArgs, run = null, {attributes = [], effectful = false} = {}) {
        if (this._sealed)
            throw new Error('register host functions before loading documents');
        if (SPECIAL_FORMS.has(name) || this.functions.has(name))
            throw new Error(`${name} is already defined`);
        if (run === null && !effectful)
            throw new Error(`pure host function ${name} needs an implementation`);
        this.functions.set(name, new Builtin(name, minArgs, maxArgs, new Set(attributes), effectful, run));
    }

    get globalEnv() {
        return this._globalEnv;
    }

    get reserved() {
        return new Set([...SPECIAL_FORMS.keys(), ...this.functions.keys(), ...this._globalEnv.table.keys()]);
    }

    _seal() {
        if (this._sealed)
            return;
        this._sealed = true;
        for (const [name, builtin] of this.functions)
            this._builtinEnv.table.set(name, new ScriptFunction(name, {builtin}));
    }

    /** Parses a module and runs the static checks; returns its <let> elements. */
    _parse(data, file) {
        this._seal();
        const root = parseDocument(data, file);
        if (root.name !== 'module')
            throw root.error('the root must be <module>');
        const unknown = [...root.attributes.keys()].filter(name => name !== 'lang' && name !== 'profile').sort();
        if (unknown.length > 0)
            throw root.error(`unknown attribute ${unknown[0]} on <module>`);
        const lang = root.attributes.get('lang');
        if (lang !== LANGUAGE_VERSION)
            throw root.error(`lang must be ${LANGUAGE_VERSION}, not ${lang || 'missing'}`);
        const profile = root.attributes.get('profile') ?? null;
        if (profile !== this.profile) {
            const expected = this.profile ? `profile ${this.profile}` : 'no profile';
            throw root.error(`this host runs modules with ${expected}, not ${profile || 'none'}`);
        }
        const lets = [];
        for (const node of root.children) {
            if (!(node instanceof Element) || node.name !== 'let')
                throw root.error('<module> may only contain <let> elements');
            if (!node.attributes.has('name'))
                throw node.error('<let> needs a name');
            lets.push(node);
        }
        validateBlock(lets, this.reserved, this.functions);
        return lets;
    }

    /** Loads a module whose bindings join the global scope. Preludes come before every other module. */
    loadPrelude(data, file) {
        if (this._loadedModule)
            throw new Error('load preludes before modules');
        const lets = this._parse(data, file);
        const scope = runSync(new Interpreter(null).evalBindings(lets, new Env(this._globalEnv)));
        for (const element of lets) {
            const name = element.attributes.get('name');
            this._globalEnv.table.set(name, scope.lookup(name));
        }
    }

    /** Loads a module: checks it and evaluates its bindings, with effectful functions unavailable. */
    load(data, file) {
        this._loadedModule = true;
        const lets = this._parse(data, file);
        const env = runSync(new Interpreter(null).evalBindings(lets, new Env(this._globalEnv)));
        return new Module(file, new Map(lets.map(element => [element.attributes.get('name'), element])), env);
    }

    /** Checks and evaluates a block in a fresh scope inside the global scope (used by tests). */
    async evaluate(block, context) {
        this._seal();
        validateBlock(block, this.reserved, this.functions);
        return runAsync(new Interpreter(context).evalBlock(block, new Env(this._globalEnv)), context.pause);
    }
}
