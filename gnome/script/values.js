// Script values, errors and text helpers (SPEC §2, §3.5).
//
// Values are plain JavaScript values: null, booleans, numbers, strings, arrays, Maps (insertion ordered)
// and ScriptFunction. Arrays and Maps are never changed after they are created. Strings are always
// well-formed UTF-16, and everything a script can observe about them counts scalar values, not UTF-16
// units.

/** An error raised while running a script. Kind `script` is never caught by `<catch>`. */
export class ScriptError extends Error {
    constructor(kind, message, located = false) {
        super(message);
        this.name = 'ScriptError';
        this.kind = kind;
        // Whether `message` already starts with `file:line:`.
        this.located = located;
    }

    static script(message) {
        return new ScriptError('script', message);
    }

    asValue() {
        return new Map([['kind', this.kind], ['message', this.message]]);
    }
}

/** Stops an evaluation when the host gives up on it. No `<catch>` sees it. */
export class Cancelled extends Error {
    constructor() {
        super('cancelled');
        this.name = 'Cancelled';
    }
}

/** A closure or built-in function. Functions compare by identity. */
export class ScriptFunction {
    constructor(name, {params = [], body = [], env = null, builtin = null} = {}) {
        this.name = name;
        this.params = params;
        this.body = body;
        this.env = env;
        this.builtin = builtin;
    }
}

export function typeName(value) {
    if (value === null)
        return 'null';
    switch (typeof value) {
    case 'boolean':
        return 'bool';
    case 'number':
        return 'number';
    case 'string':
        return 'string';
    }
    if (Array.isArray(value))
        return 'list';
    if (value instanceof Map)
        return 'map';
    return 'fn';
}

export function truthy(value) {
    return value !== null && value !== false;
}

/** A number result; NaN and infinities never escape (SPEC §2), and -0 becomes 0. */
export function checkedNumber(value) {
    if (!Number.isFinite(value))
        throw ScriptError.script('arithmetic produced a non-finite number');
    return value === 0 ? 0 : value;
}

/** Equality as defined in SPEC §2: same type and same value. */
export function equals(a, b) {
    if (a === b)
        return true;
    if (Array.isArray(a)) {
        if (!Array.isArray(b) || a.length !== b.length)
            return false;
        for (let i = 0; i < a.length; i++) {
            if (!equals(a[i], b[i]))
                return false;
        }
        return true;
    }
    if (a instanceof Map) {
        if (!(b instanceof Map) || a.size !== b.size)
            return false;
        for (const [key, value] of a) {
            if (!b.has(key) || !equals(value, b.get(key)))
                return false;
        }
        return true;
    }
    return false;
}

/** Writes a number the way ECMAScript's Number::toString does. */
export function formatNumber(value) {
    return value === 0 ? '0' : String(value);
}

/** The text form used by `str`, `join`, `fail` and `log`. */
export function textForm(value) {
    if (value === null)
        return '';
    switch (typeof value) {
    case 'boolean':
        return value ? 'true' : 'false';
    case 'number':
        return formatNumber(value);
    case 'string':
        return value;
    }
    throw ScriptError.script(`a ${typeName(value)} has no text form; use to-json`);
}

// Characters with the Unicode White_Space property (JavaScript's \s differs from it).
const WHITESPACE_CHARACTERS =
    '\t\n\u000b\u000c\r \u0085         ' +
    '        　';
export const WHITESPACE = new Set(WHITESPACE_CHARACTERS);

export function isWhitespace(char) {
    return WHITESPACE.has(char);
}

export function trim(text, leading = true, trailing = true) {
    let start = 0;
    let end = text.length;
    if (leading) {
        while (start < end && WHITESPACE.has(text[start]))
            start++;
    }
    if (trailing) {
        while (end > start && WHITESPACE.has(text[end - 1]))
            end--;
    }
    return text.slice(start, end);
}

const NUMBER = /^[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$/;

/** Parses the number grammar of SPEC §2 after trimming whitespace; null when the text is not a number. */
export function parseNumber(text) {
    const trimmed = trim(text);
    if (!NUMBER.test(trimmed))
        return null;
    const value = Number(trimmed);
    if (!Number.isFinite(value))
        return null;
    return value === 0 ? 0 : value;
}

export function asciiLower(text) {
    return text.replace(/[A-Z]+/g, run => run.toLowerCase());
}

export function asciiUpper(text) {
    return text.replace(/[a-z]+/g, run => run.toUpperCase());
}

// MARK: - Scalar values

const SURROGATE = /[\ud800-\udfff]/;

/** The number of scalar values in a string. */
export function scalarLength(text) {
    if (!SURROGATE.test(text))
        return text.length;
    let count = 0;
    for (let i = 0; i < text.length; i++) {
        const unit = text.charCodeAt(i);
        // A high surrogate is always followed by its low surrogate here.
        if (unit >= 0xd800 && unit <= 0xdbff)
            i++;
        count++;
    }
    return count;
}

/** The UTF-16 index of the scalar value at `index`, which may be the scalar length. */
function unitIndex(text, index) {
    let units = 0;
    for (let scalars = 0; scalars < index && units < text.length; scalars++) {
        const unit = text.charCodeAt(units);
        units += unit >= 0xd800 && unit <= 0xdbff ? 2 : 1;
    }
    return units;
}

/** The scalar values from `start` (inclusive) to `end` (exclusive); both are valid scalar indices. */
export function scalarSlice(text, start, end) {
    if (!SURROGATE.test(text))
        return text.slice(start, end);
    const from = unitIndex(text, start);
    return text.slice(from, from + unitIndex(text.slice(from), end - start));
}

/** Turns an index in UTF-16 units into an index in scalar values. */
export function scalarIndex(text, units) {
    return units <= 0 ? units : scalarLength(text.slice(0, units));
}

/** Compares strings by scalar values: negative, zero or positive. */
export function compareStrings(a, b) {
    const count = Math.min(a.length, b.length);
    for (let i = 0; i < count; i++) {
        let x = a.charCodeAt(i);
        let y = b.charCodeAt(i);
        if (x === y)
            continue;
        // In UTF-16, surrogates sort below U+E000–U+FFFF although their scalars are above them.
        if (x >= 0xd800 && y >= 0xd800) {
            x += x >= 0xe000 ? -0x800 : 0x2000;
            y += y >= 0xe000 ? -0x800 : 0x2000;
        }
        return x - y;
    }
    return a.length - b.length;
}

/** The first line that is not empty after trimming, trimmed and cut to `maxLength` scalars. */
export function firstLine(text, maxLength = 200) {
    if (text === null || text === undefined)
        return null;
    for (const line of text.split('\n')) {
        const trimmed = trim(line);
        if (trimmed)
            return scalarLength(trimmed) <= maxLength ? trimmed : `${scalarSlice(trimmed, 0, maxLength)}…`;
    }
    return null;
}

/** Drops map entries whose value is null, recursively (used to compare results in tests). */
export function withoutNulls(value) {
    if (Array.isArray(value))
        return value.map(withoutNulls);
    if (value instanceof Map) {
        const result = new Map();
        for (const [key, item] of value) {
            if (item !== null)
                result.set(key, withoutNulls(item));
        }
        return result;
    }
    return value;
}
