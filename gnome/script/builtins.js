// The built-in functions (SPEC §5).

import {Builtin, MAX_SCALARS, checkItems, checkScalars} from './interpreter.js';
import * as json from './json.js';
import * as regex from './regex.js';
import {formatTime, parseTime} from './time.js';
import {
    ScriptError, ScriptFunction, asciiLower, asciiUpper, checkedNumber, compareStrings, equals, parseNumber,
    scalarIndex, scalarLength, scalarSlice, textForm, trim, truthy,
} from './values.js';

const NONE = new Set();

function define(table, name, minArgs, maxArgs, run, attributes = NONE) {
    table.set(name, new Builtin(name, minArgs, maxArgs, attributes, false, run));
}

/** The built-in functions of SPEC §5, by name. */
export function standardLibrary() {
    const table = new Map();
    values(table);
    collections(table);
    strings(table);
    regularExpressions(table);
    time(table);
    return table;
}

// MARK: - Values and numbers

function compare(call) {
    const [a, b] = call.args;
    if (typeof a === 'number' && typeof b === 'number')
        return a < b ? -1 : a > b ? 1 : 0;
    if (typeof a === 'string' && typeof b === 'string')
        return compareStrings(a, b);
    throw ScriptError.script(`<${call.element.name}> compares two numbers or two strings`);
}

function roundHalfAway(value) {
    const magnitude = Math.abs(value);
    let whole = Math.floor(magnitude);
    // The difference is exact, unlike adding 0.5 (0.49999999999999994 + 0.5 rounds up to 1).
    if (magnitude - whole >= 0.5)
        whole += 1;
    return value < 0 ? -whole : whole;
}

function divisor(call) {
    const value = call.number(1);
    if (value === 0)
        throw ScriptError.script('division by zero');
    return value;
}

function numbers(call) {
    return call.args.map((_, index) => call.number(index));
}

function values(t) {
    define(t, 'eq', 2, 2, c => equals(c.args[0], c.args[1]));
    define(t, 'ne', 2, 2, c => !equals(c.args[0], c.args[1]));
    define(t, 'lt', 2, 2, c => compare(c) < 0);
    define(t, 'le', 2, 2, c => compare(c) <= 0);
    define(t, 'gt', 2, 2, c => compare(c) > 0);
    define(t, 'ge', 2, 2, c => compare(c) >= 0);
    define(t, 'not', 1, 1, c => !truthy(c.args[0]));
    define(t, 'add', 2, 2, c => checkedNumber(c.number(0) + c.number(1)));
    define(t, 'sub', 2, 2, c => checkedNumber(c.number(0) - c.number(1)));
    define(t, 'mul', 2, 2, c => checkedNumber(c.number(0) * c.number(1)));
    define(t, 'div', 2, 2, c => {
        const by = divisor(c);
        return checkedNumber(c.number(0) / by);
    });
    // The remainder operator keeps the sign of the dividend, as `mod` requires.
    define(t, 'mod', 2, 2, c => {
        const by = divisor(c);
        return checkedNumber(c.number(0) % by);
    });
    define(t, 'min', 1, null, c => Math.min(...numbers(c)));
    define(t, 'max', 1, null, c => Math.max(...numbers(c)));
    define(t, 'abs', 1, 1, c => Math.abs(c.number(0)));
    define(t, 'floor', 1, 1, c => checkedNumber(Math.floor(c.number(0))));
    define(t, 'ceil', 1, 1, c => checkedNumber(Math.ceil(c.number(0))));
    define(t, 'round', 1, 1, c => checkedNumber(roundHalfAway(c.number(0))));
    define(t, 'clamp', 3, 3, c => Math.min(Math.max(c.number(0), c.number(1)), c.number(2)));
    define(t, 'is-integer', 1, 1, c => Number.isInteger(c.args[0]));
    define(t, 'is-null', 1, 1, c => c.args[0] === null);
    define(t, 'is-bool', 1, 1, c => typeof c.args[0] === 'boolean');
    define(t, 'is-number', 1, 1, c => typeof c.args[0] === 'number');
    define(t, 'is-string', 1, 1, c => typeof c.args[0] === 'string');
    define(t, 'is-list', 1, 1, c => Array.isArray(c.args[0]));
    define(t, 'is-map', 1, 1, c => c.args[0] instanceof Map);
    define(t, 'is-fn', 1, 1, c => c.args[0] instanceof ScriptFunction);
}

// MARK: - Collections

function len(call) {
    const value = call.args[0];
    if (typeof value === 'string')
        return scalarLength(value);
    if (Array.isArray(value))
        return value.length;
    if (value instanceof Map)
        return value.size;
    throw call.typeError(0, 'string, list or map');
}

function at(call) {
    const [container, key] = call.args;
    if (container instanceof Map && typeof key === 'string')
        return container.get(key) ?? null;
    if (Array.isArray(container) && Number.isInteger(key) && key >= 0 && key < container.length)
        return container[key];
    return null;
}

function put(call) {
    const result = new Map(call.map(0));
    result.set(call.string(1), call.args[2]);
    return result;
}

function remove(call) {
    const key = call.string(1);
    const result = new Map(call.map(0));
    result.delete(key);
    return result;
}

function merge(call) {
    const result = new Map();
    for (let index = 0; index < call.args.length; index++) {
        for (const [key, value] of call.map(index))
            result.set(key, value);
    }
    return result;
}

function range(call) {
    const count = call.integer(0);
    checkItems(count);
    return Array.from({length: Math.max(count, 0)}, (_, index) => index);
}

/** A comparison for sort keys, which must be all numbers or all strings (SPEC §5.2). */
function keyOrder(call, keys) {
    if (keys.every(key => typeof key === 'number'))
        return (a, b) => a - b;
    if (keys.every(key => typeof key === 'string'))
        return compareStrings;
    throw ScriptError.script(`<${call.element.name}> sorts numbers or strings, not a mix`);
}

function sort(call) {
    const items = call.list(0);
    return [...items].sort(keyOrder(call, items));
}

function* sortBy(call) {
    const items = call.list(0);
    const f = call.function(1);
    const keys = [];
    for (const item of items)
        keys.push(yield* call.call(f, [item]));
    const order = keyOrder(call, keys);
    return items.map((_, index) => index).sort((a, b) => order(keys[a], keys[b])).map(index => items[index]);
}

// Results are measured before they are built, so a size limit is hit before the memory is spent (SPEC §7).

function joinLists(lists) {
    checkItems(lists.reduce((sum, items) => sum + items.length, 0));
    return [].concat(...lists);
}

function flatten(call) {
    const lists = call.list(0);
    if (!lists.every(Array.isArray))
        throw ScriptError.script('<flatten> needs a list of lists');
    return joinLists(lists);
}

function slice(call) {
    const value = call.args[0];
    const isString = typeof value === 'string';
    if (!isString && !Array.isArray(value))
        throw call.typeError(0, 'list or string');
    const count = isString ? scalarLength(value) : value.length;
    const start = Math.min(Math.max(call.integer(1), 0), count);
    const end = Math.max(start, call.args.length === 3 ? Math.min(Math.max(call.integer(2), 0), count) : count);
    return isString ? scalarSlice(value, start, end) : value.slice(start, end);
}

function indexOf(call, last) {
    const [value, item] = call.args;
    if (Array.isArray(value))
        return last ? value.findLastIndex(other => equals(other, item)) : value.findIndex(other => equals(other, item));
    if (typeof value === 'string') {
        const needle = call.string(1);
        return scalarIndex(value, last ? value.lastIndexOf(needle) : value.indexOf(needle));
    }
    throw call.typeError(0, 'list or string');
}

/** The index of the first item for which `f` is true, or -1. */
function* findIndex(call) {
    const items = call.list(0);
    const f = call.function(1);
    for (let index = 0; index < items.length; index++) {
        if (truthy(yield* call.call(f, [items[index]])))
            return index;
    }
    return -1;
}

function* all(call) {
    const f = call.function(1);
    for (const item of call.list(0)) {
        if (!truthy(yield* call.call(f, [item])))
            return false;
    }
    return true;
}

function* find(call) {
    const index = yield* findIndex(call);
    return index < 0 ? null : call.list(0)[index];
}

function* fold(call) {
    const f = call.function(2);
    let accumulator = call.args[1];
    for (const item of call.list(0))
        accumulator = yield* call.call(f, [accumulator, item]);
    return accumulator;
}

function collections(t) {
    define(t, 'len', 1, 1, len);
    define(t, 'at', 2, 2, at);
    define(t, 'has-key', 2, 2, c => c.map(0).has(c.string(1)));
    define(t, 'put', 3, 3, put);
    define(t, 'remove', 2, 2, remove);
    define(t, 'keys', 1, 1, c => [...c.map(0).keys()]);
    define(t, 'values', 1, 1, c => [...c.map(0).values()]);
    define(t, 'merge', 0, null, merge);
    define(t, 'append', 2, 2, c => [...c.list(0), c.args[1]]);
    define(t, 'concat', 0, null, c => joinLists(c.args.map((_, index) => c.list(index))));
    define(t, 'flatten', 1, 1, flatten);
    define(t, 'range', 1, 1, range);
    define(t, 'first', 1, 1, c => c.list(0)[0] ?? null);
    define(t, 'last', 1, 1, c => c.list(0).at(-1) ?? null);
    define(t, 'slice', 2, 3, slice);
    define(t, 'index-of', 2, 2, c => indexOf(c, false));
    define(t, 'last-index-of', 2, 2, c => indexOf(c, true));
    define(t, 'sort', 1, 1, sort);
    define(t, 'sort-by', 2, 2, sortBy);
    define(t, 'any', 2, 2, function* (c) {
        return (yield* findIndex(c)) >= 0;
    });
    define(t, 'all', 2, 2, all);
    define(t, 'find', 2, 2, find);
    define(t, 'find-index', 2, 2, findIndex);
    define(t, 'fold', 3, 3, fold);
}

// MARK: - Strings

const ANSI = /\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\-_]/g;
const LINE_BREAK = /\r\n|\n|\r/;
const IGNORE_CASE = new Set(['ignore-case']);

function folded(call) {
    const texts = [call.string(0), call.string(1)];
    return call.flag('ignore-case') ? texts.map(asciiLower) : texts;
}

function capitalize(call) {
    const text = call.optionalString(0);
    if (text === null || trim(text) === '')
        return null;
    const first = String.fromCodePoint(text.codePointAt(0));
    return asciiUpper(first) + text.slice(first.length);
}

function split(call) {
    const separator = call.string(1);
    if (separator === '')
        throw ScriptError.script('<split> needs a non-empty separator');
    return call.string(0).split(separator);
}

/** Rejects a string over the size limit, given its length in UTF-16 units before it is built. */
function checkUnits(units, scalars) {
    // Scalars are at most as many as units and at least half as many, so they are rarely counted.
    if (units > MAX_SCALARS * 2)
        checkScalars(units);
    else if (units > MAX_SCALARS)
        checkScalars(scalars());
}

function joined(parts, separator = '') {
    const count = part => scalarLength(part);
    const gaps = Math.max(parts.length - 1, 0);
    checkUnits(
        parts.reduce((sum, part) => sum + part.length, 0) + separator.length * gaps,
        () => parts.reduce((sum, part) => sum + count(part), 0) + count(separator) * gaps);
    return parts.join(separator);
}

function toFixed(call) {
    const value = call.number(0);
    const digits = call.integer(1);
    if (digits < 0 || digits > 20)
        throw ScriptError.script('<to-fixed> takes 0 to 20 digits');
    if (Math.abs(value) >= 1e21)
        throw ScriptError.script('<to-fixed> needs a number below 1e21 in magnitude');
    // toFixed rounds the exact value of the double, halves away from zero.
    const text = value.toFixed(digits);
    return text.startsWith('-') && Number(text) === 0 ? text.slice(1) : text;
}

function strings(t) {
    define(t, 'str', 0, null, c => joined(c.args.map(textForm)));
    define(t, 'contains', 2, 2, c => {
        const [text, part] = folded(c);
        return text.includes(part);
    }, IGNORE_CASE);
    define(t, 'starts-with', 2, 2, c => {
        const [text, prefix] = folded(c);
        return text.startsWith(prefix);
    }, IGNORE_CASE);
    define(t, 'ends-with', 2, 2, c => {
        const [text, suffix] = folded(c);
        return text.endsWith(suffix);
    }, IGNORE_CASE);
    define(t, 'lower', 1, 1, c => asciiLower(c.string(0)));
    define(t, 'upper', 1, 1, c => asciiUpper(c.string(0)));
    define(t, 'capitalize', 1, 1, capitalize);
    define(t, 'trim', 1, 1, c => trim(c.string(0)));
    define(t, 'trim-end', 1, 1, c => trim(c.string(0), false));
    define(t, 'lines', 1, 1, c => c.string(0).split(LINE_BREAK));
    define(t, 'split', 2, 2, split);
    define(t, 'join', 2, 2, c => {
        const separator = c.string(1);
        return joined(c.list(0).map(textForm), separator);
    });
    define(t, 'strip-ansi', 1, 1, c => c.string(0).replace(ANSI, ''));
    define(t, 'to-number', 1, 1, c => typeof c.args[0] === 'string' ? parseNumber(c.args[0]) : null);
    define(t, 'to-fixed', 2, 2, toFixed);
    define(t, 'to-json', 1, 1, c => json.encode(c.args[0]));
    define(t, 'json-parse', 1, 1, c => json.parse(c.string(0)));
}

// MARK: - Regular expressions

const REGEX_OPTIONS = new Set(['pattern', 'ignore-case', 'multiline', 'dotall']);

function compile(call) {
    const pattern = call.attributes.get('pattern');
    if (pattern === undefined)
        throw ScriptError.script(`<${call.element.name}> needs a pattern`);
    return regex.compilePattern(pattern, call.flag('ignore-case'), call.flag('multiline'), call.flag('dotall'));
}

function match(call) {
    const compiled = compile(call);
    const found = regex.search(compiled, call.string(0));
    return found === null ? null : regex.matchMap(found, compiled);
}

function scan(call) {
    const compiled = compile(call);
    const found = regex.findAll(compiled, call.string(0));
    checkItems(found.length);
    return found.map(one => regex.matchMap(one, compiled));
}

function replace(call) {
    const compiled = compile(call);
    const text = call.string(0);
    const replacement = call.string(1);
    let size = text.length;
    for (const found of regex.findAll(compiled, text))
        size += replacement.length - found[0].length;
    if (size > MAX_SCALARS * 2)
        checkScalars(size);
    const result = text.replace(compiled.regex, () => replacement);
    checkUnits(result.length, () => scalarLength(result));
    return result;
}

function regularExpressions(t) {
    define(t, 'test', 1, 1, c => {
        const compiled = compile(c);
        return regex.search(compiled, c.string(0)) !== null;
    }, REGEX_OPTIONS);
    define(t, 'match', 1, 1, match, REGEX_OPTIONS);
    define(t, 'scan', 1, 1, scan, REGEX_OPTIONS);
    define(t, 'replace', 2, 2, replace, REGEX_OPTIONS);
}

// MARK: - Time and logging

function time(t) {
    define(t, 'now', 0, 0, c => formatTime(c.context !== null ? c.context.now() : Date.now() / 1000));
    define(t, 'parse-time', 1, 1, c => {
        const seconds = parseTime(c.args[0]);
        return seconds === null ? null : formatTime(seconds);
    });
    define(t, 'log', 0, null, c => {
        const text = c.args.map(textForm).join('');
        c.context?.log?.(text);
        return null;
    });
}
