// JSON with insertion-ordered objects (SPEC §5.3).

import {ScriptError, formatNumber} from './values.js';

export const MAX_DEPTH = 64;

const ESCAPES = new Map([
    ['"', '"'], ['\\', '\\'], ['/', '/'], ['b', '\b'], ['f', '\f'], ['n', '\n'], ['r', '\r'], ['t', '\t'],
]);
const WHITESPACE = /[ \t\n\r]*/y;
const NUMBER = /-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/y;
// A run of string characters that need no decoding.
const PLAIN = /[^"\\\u0000-\u001f]*/y;
const HEX4 = /[0-9a-fA-F]{4}/y;

// Thrown for invalid JSON, and turned into the script's error where parsing started.
const INVALID = Symbol('invalid JSON');

class Parser {
    constructor(text) {
        this.text = text;
        this.index = 0;
    }

    skipWhitespace() {
        WHITESPACE.lastIndex = this.index;
        WHITESPACE.test(this.text);
        this.index = WHITESPACE.lastIndex;
    }

    expect(literal) {
        if (!this.text.startsWith(literal, this.index))
            throw INVALID;
        this.index += literal.length;
    }

    peek() {
        if (this.index >= this.text.length)
            throw INVALID;
        return this.text[this.index];
    }

    value(depth) {
        if (depth >= MAX_DEPTH)
            throw ScriptError.script(`JSON nests deeper than ${MAX_DEPTH}`);
        switch (this.peek()) {
        case '{': {
            this.index++;
            const result = new Map();
            this.skipWhitespace();
            if (this.peek() === '}') {
                this.index++;
                return result;
            }
            for (;;) {
                this.skipWhitespace();
                const key = this.string();
                this.skipWhitespace();
                this.expect(':');
                this.skipWhitespace();
                // A duplicate key keeps its first position and its last value.
                result.set(key, this.value(depth + 1));
                this.skipWhitespace();
                const char = this.peek();
                this.index++;
                if (char === '}')
                    return result;
                if (char !== ',')
                    throw INVALID;
            }
        }
        case '[': {
            this.index++;
            const items = [];
            this.skipWhitespace();
            if (this.peek() === ']') {
                this.index++;
                return items;
            }
            for (;;) {
                this.skipWhitespace();
                items.push(this.value(depth + 1));
                this.skipWhitespace();
                const char = this.peek();
                this.index++;
                if (char === ']')
                    return items;
                if (char !== ',')
                    throw INVALID;
            }
        }
        case '"':
            return this.string();
        case 't':
            this.expect('true');
            return true;
        case 'f':
            this.expect('false');
            return false;
        case 'n':
            this.expect('null');
            return null;
        }
        return this.number();
    }

    number() {
        NUMBER.lastIndex = this.index;
        const match = NUMBER.exec(this.text);
        if (match === null)
            throw INVALID;
        this.index = NUMBER.lastIndex;
        const value = Number(match[0]);
        if (!Number.isFinite(value))
            throw INVALID;
        return value === 0 ? 0 : value;
    }

    hex4() {
        HEX4.lastIndex = this.index;
        const match = HEX4.exec(this.text);
        if (match === null)
            throw INVALID;
        this.index += 4;
        return parseInt(match[0], 16);
    }

    string() {
        this.expect('"');
        const text = this.text;
        let result = '';
        for (;;) {
            PLAIN.lastIndex = this.index;
            PLAIN.test(text);
            result += text.slice(this.index, PLAIN.lastIndex);
            this.index = PLAIN.lastIndex;
            if (this.index >= text.length)
                throw INVALID;
            const char = text[this.index++];
            if (char === '"')
                return result;
            if (char !== '\\' || this.index >= text.length)
                throw INVALID;
            const escape = text[this.index++];
            if (ESCAPES.has(escape)) {
                result += ESCAPES.get(escape);
            } else if (escape === 'u') {
                let code = this.hex4();
                if (code >= 0xd800 && code <= 0xdbff && text.startsWith('\\u', this.index)) {
                    const saved = this.index;
                    this.index += 2;
                    const low = this.hex4();
                    if (low >= 0xdc00 && low <= 0xdfff)
                        code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
                    else
                        this.index = saved;
                }
                // Lone surrogates cannot be represented as scalars.
                result += code >= 0xd800 && code <= 0xdfff ? '�' : String.fromCodePoint(code);
            } else {
                throw INVALID;
            }
        }
    }
}

/** Parses JSON text (RFC 8259). Invalid JSON raises `general` with the message `invalid JSON`. */
export function parse(text) {
    const parser = new Parser(text);
    try {
        parser.skipWhitespace();
        const value = parser.value(0);
        parser.skipWhitespace();
        if (parser.index !== text.length)
            throw INVALID;
        return value;
    } catch (error) {
        if (error === INVALID)
            throw new ScriptError('general', 'invalid JSON');
        throw error;
    }
}

const QUOTED = /["\\\u0000-\u001f]/g;
const QUOTES = new Map([['"', '\\"'], ['\\', '\\\\'], ['\n', '\\n'], ['\r', '\\r'], ['\t', '\\t'], ['\b', '\\b'], ['\f', '\\f']]);

export function quote(text) {
    const escaped = text.replace(
        QUOTED, char => QUOTES.get(char) ?? `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`);
    return `"${escaped}"`;
}

/** Compact JSON: map keys in order, numbers in their text form. */
export function encode(value) {
    if (value === null)
        return 'null';
    switch (typeof value) {
    case 'boolean':
        return value ? 'true' : 'false';
    case 'number':
        return formatNumber(value);
    case 'string':
        return quote(value);
    }
    if (Array.isArray(value))
        return `[${value.map(encode).join(',')}]`;
    if (value instanceof Map)
        return `{${[...value].map(([key, item]) => `${quote(key)}:${encode(item)}`).join(',')}}`;
    throw ScriptError.script('a fn cannot be written as JSON');
}
