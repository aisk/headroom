// Parsing script documents into syntax trees, and the static checks made when they load (SPEC §1.1, §3).
//
// GJS has no XML parser a shell extension can use, so this file has one for the XML that scripts are
// written in: elements, attributes, character data, CDATA sections, the predefined entities and
// character references. Comments and processing instructions are skipped; DOCTYPE is refused.

import {ScriptError, isWhitespace} from './values.js';

export const MAX_NESTING = 64;

/** An element of a script: an expression. Text literals are plain string nodes. */
export class Element {
    constructor(name, attributes, file, line) {
        this.name = name;
        /** @type {Map<string, string>} */
        this.attributes = attributes;
        this.file = file;
        this.line = line;
        // Children after text normalization; dropped whitespace is not included.
        this.children = [];
        // All character data directly inside the element, unnormalized (used by <s> and <num>).
        this.rawText = '';
    }

    get elementChildren() {
        return this.children.filter(child => child instanceof Element);
    }

    get location() {
        return `${this.file}:${this.line}`;
    }

    error(message) {
        return new ScriptError('script', `${this.location}: ${message}`, true);
    }
}

/** Turns one run of character data into a text literal, or null when it is dropped (SPEC §3.1). */
export function normalizeText(text, hasCdata) {
    if (hasCdata)
        return text;
    let first = 0;
    while (first < text.length && isWhitespace(text[first]))
        first++;
    if (first === text.length)
        return null;
    let last = text.length - 1;
    while (isWhitespace(text[last]))
        last--;
    const start = text.lastIndexOf('\n', first - 1) >= 0 ? first : 0;
    const end = text.indexOf('\n', last + 1) >= 0 ? last + 1 : text.length;
    return text.slice(start, end);
}

// MARK: - XML

const NAME_START = 'A-Za-z_:\\u00c0-\\u00d6\\u00d8-\\u00f6\\u00f8-\\u02ff\\u0370-\\u037d\\u037f-\\u1fff' +
    '\\u200c\\u200d\\u2070-\\u218f\\u2c00-\\u2fef\\u3001-\\ud7ff\\uf900-\\ufdcf\\ufdf0-\\ufffd\\u{10000}-\\u{effff}';
const NAME = new RegExp(`[${NAME_START}][${NAME_START}\\-.0-9\\u00b7\\u0300-\\u036f\\u203f\\u2040]*`, 'uy');
const SPACE = /[ \t\n]*/y;
const MARKUP = /[<&]/g;
const ATTRIBUTE_STOP = /["'&<\t\n]/g;
// Characters XML 1.0 does not allow, not even as character references.
const FORBIDDEN = /[\u0000-\u0008\u000b\u000c\u000e-\u001f￾￿]/;
const ENCODING = /^<\?xml[^>]*?\sencoding\s*=\s*["']([^"']*)["']/;
const ENTITIES = new Map([['lt', '<'], ['gt', '>'], ['amp', '&'], ['quot', '"'], ['apos', "'"]]);

function isAllowedScalar(code) {
    return code === 0x9 || code === 0xa || code === 0xd || (code >= 0x20 && code <= 0xd7ff) ||
        (code >= 0xe000 && code <= 0xfffd) || (code >= 0x10000 && code <= 0x10ffff);
}

class Parser {
    constructor(text, file) {
        this.text = text;
        this.file = file;
        this.index = 0;
        this.line = 1;
        // The index up to which `line` has counted line breaks.
        this.counted = 0;
        this.stack = [];
        this.root = null;
        this.pending = '';
        this.hasData = false;
        this.hasCdata = false;
    }

    lineAt(index) {
        if (index < this.counted) {
            this.line = 1;
            this.counted = 0;
        }
        for (let i = this.text.indexOf('\n', this.counted); i >= 0 && i < index; i = this.text.indexOf('\n', i + 1))
            this.line++;
        this.counted = Math.max(this.counted, index);
        return this.line;
    }

    fail(reason, index = this.index) {
        return new ScriptError('script', `${this.file}:${this.lineAt(index)}: ${reason}`, true);
    }

    startsWith(literal) {
        return this.text.startsWith(literal, this.index);
    }

    skipSpace() {
        SPACE.lastIndex = this.index;
        SPACE.test(this.text);
        const skipped = SPACE.lastIndex > this.index;
        this.index = SPACE.lastIndex;
        return skipped;
    }

    name() {
        NAME.lastIndex = this.index;
        const match = NAME.exec(this.text);
        if (match === null)
            throw this.fail('not well-formed (invalid token)');
        this.index = NAME.lastIndex;
        return match[0];
    }

    /** Skips to the end of a construct that closes with `terminator`. */
    skipPast(terminator, what) {
        const end = this.text.indexOf(terminator, this.index);
        if (end < 0)
            throw this.fail(`unclosed ${what}`);
        this.index = end + terminator.length;
    }

    /** A reference after `&`: a predefined entity or a character reference. */
    reference() {
        const end = this.text.indexOf(';', this.index);
        const body = end < 0 ? '' : this.text.slice(this.index + 1, end);
        let result = null;
        if (/^#[0-9]+$/.test(body) || /^#x[0-9a-fA-F]+$/.test(body)) {
            const code = body[1] === 'x' ? parseInt(body.slice(2), 16) : parseInt(body.slice(1), 10);
            if (!isAllowedScalar(code))
                throw this.fail('reference to invalid character number');
            result = String.fromCodePoint(code);
        } else if (ENTITIES.has(body)) {
            result = ENTITIES.get(body);
        } else {
            throw this.fail(/^[A-Za-z_][\w.-]*$/.test(body) ? 'undefined entity' : 'not well-formed (invalid token)');
        }
        this.index = end + 1;
        return result;
    }

    characters(text) {
        if (this.stack.length === 0) {
            if (/[^ \t\n]/.test(text))
                throw this.fail(this.root === null ? 'syntax error' : 'junk after document element');
            return;
        } 
        this.pending += text;
        this.hasData = true;
        this.stack[this.stack.length - 1].rawText += text;
    }

    flush() {
        const {pending, hasData, hasCdata} = this;
        this.pending = '';
        this.hasData = false;
        this.hasCdata = false;
        if (!hasData || this.stack.length === 0)
            return;
        const literal = normalizeText(pending, hasCdata);
        if (literal !== null)
            this.stack[this.stack.length - 1].children.push(literal);
    }

    attributeValue() {
        const quote = this.text[this.index];
        if (quote !== '"' && quote !== "'")
            throw this.fail('not well-formed (invalid token)');
        this.index++;
        let value = '';
        for (;;) {
            ATTRIBUTE_STOP.lastIndex = this.index;
            const stop = ATTRIBUTE_STOP.exec(this.text);
            if (stop === null)
                throw this.fail('unclosed token');
            value += this.text.slice(this.index, stop.index);
            this.index = stop.index;
            const char = this.text[this.index];
            if (char === quote) {
                this.index++;
                return value;
            }
            if (char === '<')
                throw this.fail('not well-formed (invalid token)');
            if (char === '&') {
                value += this.reference();
            } else {
                // Attribute values are normalized: a literal tab or line break is a space.
                value += char === '"' || char === "'" ? char : ' ';
                this.index++;
            }
        }
    }

    startTag() {
        const start = this.index;
        this.index++;
        const name = this.name();
        const attributes = new Map();
        for (;;) {
            const spaced = this.skipSpace();
            if (this.startsWith('>') || this.startsWith('/>'))
                break;
            if (!spaced || this.index >= this.text.length)
                throw this.fail(this.index >= this.text.length ? 'unclosed token' : 'not well-formed (invalid token)');
            const attribute = this.name();
            this.skipSpace();
            if (!this.startsWith('='))
                throw this.fail('not well-formed (invalid token)');
            this.index++;
            this.skipSpace();
            const value = this.attributeValue();
            if (attributes.has(attribute))
                throw this.fail('duplicate attribute');
            attributes.set(attribute, value);
        }
        if (this.stack.length === 0 && this.root !== null)
            throw this.fail('junk after document element', start);
        if (this.stack.length >= MAX_NESTING)
            throw this.fail(`elements nest more than ${MAX_NESTING} deep`, start);
        this.flush();
        const element = new Element(name, attributes, this.file, this.lineAt(start));
        this.stack.push(element);
        if (this.startsWith('/>')) {
            this.index += 2;
            this.endElement();
        } else {
            this.index++;
        }
    }

    endElement() {
        this.flush();
        const element = this.stack.pop();
        if (this.stack.length > 0)
            this.stack[this.stack.length - 1].children.push(element);
        else
            this.root = element;
    }

    endTag() {
        const start = this.index;
        this.index += 2;
        const name = this.name();
        this.skipSpace();
        if (!this.startsWith('>'))
            throw this.fail('not well-formed (invalid token)');
        this.index++;
        if (this.stack.length === 0 || this.stack[this.stack.length - 1].name !== name)
            throw this.fail('mismatched tag', start);
        this.endElement();
    }

    parse() {
        const text = this.text;
        if (this.startsWith('<?xml') && /^[ \t\n?]/.test(text[5] ?? ''))
            this.skipPast('?>', 'XML declaration');
        while (this.index < text.length) {
            MARKUP.lastIndex = this.index;
            const next = MARKUP.exec(text);
            const end = next === null ? text.length : next.index;
            if (end > this.index) {
                const run = text.slice(this.index, end);
                if (run.includes(']]>'))
                    throw this.fail('not well-formed (invalid token)', this.index + run.indexOf(']]>'));
                this.characters(run);
                this.index = end;
                continue;
            }
            if (text[this.index] === '&') {
                if (this.stack.length === 0)
                    throw this.fail(this.root === null ? 'syntax error' : 'junk after document element');
                this.characters(this.reference());
            } else if (this.startsWith('<!--')) {
                this.index += 4;
                this.skipPast('-->', 'comment');
            } else if (this.startsWith('<?')) {
                if (text.slice(this.index + 2, this.index + 5).toLowerCase() === 'xml' &&
                    /^[ \t\n?]/.test(text[this.index + 5] ?? ''))
                    throw this.fail('XML or text declaration not at start of entity');
                this.skipPast('?>', 'processing instruction');
            } else if (this.startsWith('<![CDATA[')) {
                if (this.stack.length === 0)
                    throw this.fail(this.root === null ? 'syntax error' : 'junk after document element');
                const close = text.indexOf(']]>', this.index);
                if (close < 0)
                    throw this.fail('unclosed CDATA section');
                this.hasCdata = true;
                this.hasData = true;
                const data = text.slice(this.index + 9, close);
                this.pending += data;
                this.stack[this.stack.length - 1].rawText += data;
                this.index = close + 3;
            } else if (this.startsWith('</')) {
                this.endTag();
            } else {
                this.startTag();
            }
        }
        if (this.stack.length > 0)
            throw this.fail('no element found');
        if (this.root === null)
            throw new ScriptError('script', `${this.file}: invalid XML`, true);
        return this.root;
    }
}

/**
 * Parses a UTF-8 script document (SPEC §1.1). Comments and processing instructions are ignored.
 * @param {Uint8Array|string} data the document's bytes (a string is taken as already decoded)
 * @param {string} file the name used in error messages
 * @returns {Element} the root
 */
export function parseDocument(data, file) {
    let text = data;
    if (typeof data !== 'string') {
        try {
            text = new TextDecoder('utf-8', {fatal: true}).decode(data);
        } catch {
            throw new ScriptError('script', `${file}: documents must be UTF-8`, true);
        }
    }
    if (text.startsWith('﻿'))
        text = text.slice(1);
    const declared = ENCODING.exec(text);
    if (declared !== null && !['utf-8', 'utf8'].includes(declared[1].toLowerCase()))
        throw new ScriptError('script', `${file}: documents must be UTF-8`, true);
    if (text.toLowerCase().includes('<!doctype'))
        throw new ScriptError('script', `${file}: DOCTYPE declarations are not allowed`, true);

    // XML reads every line break as a line feed.
    text = text.replace(/\r\n?/g, '\n');
    const parser = new Parser(text, file);
    const forbidden = FORBIDDEN.exec(text);
    if (forbidden !== null)
        throw parser.fail('not well-formed (invalid token)', forbidden.index);
    return parser.parse();
}

// MARK: - Static checks

const NONE = new Set();

// Allowed attributes of each special form (required ones are checked where the form is evaluated).
export const SPECIAL_FORMS = new Map([
    ['s', NONE], ['num', NONE], ['true', NONE], ['false', NONE], ['null', NONE], ['list', NONE], ['map', NONE],
    ['get', new Set(['name', 'path'])], ['let', new Set(['name'])], ['do', NONE], ['fn', new Set(['params'])],
    ['call', NONE], ['if', NONE], ['when', NONE], ['cond', NONE], ['and', NONE], ['or', NONE],
    ['for', new Set(['name', 'index'])], ['fail', new Set(['kind'])], ['raise', NONE], ['try', NONE],
]);

const CATCH_ATTRIBUTES = new Set(['name', 'kinds']);
const MISPLACED = new Set(['case', 'else', 'catch', 'finally']);

/** The names in a space-separated attribute such as `params`. */
export function splitNames(text) {
    return text.split(' ').filter(name => name !== '');
}

/**
 * Static checks of a block: unknown attributes and binding reserved names (SPEC §1.1, §3.3).
 * @param {Array<Element|string>} block
 * @param {Set<string>} reserved
 * @param {Map<string, {attributes: Set<string>}>} builtins
 */
export function validateBlock(block, reserved, builtins) {
    for (const node of block) {
        if (node instanceof Element)
            validate(node, reserved, builtins);
    }
}

function checkAttributes(allowed, target) {
    const unknown = [...target.attributes.keys()].filter(name => !allowed.has(name)).sort();
    if (unknown.length > 0)
        throw target.error(`unknown attribute ${unknown[0]} on <${target.name}>`);
}

function checkName(name, reserved, target) {
    if (name !== undefined && reserved.has(name))
        throw target.error(`${name} is a reserved name`);
}

export function validate(element, reserved, builtins) {
    const name = element.name;
    if (SPECIAL_FORMS.has(name))
        checkAttributes(SPECIAL_FORMS.get(name), element);
    else if (builtins.has(name))
        checkAttributes(builtins.get(name).attributes, element);
    else if (MISPLACED.has(name))
        throw element.error(`<${name}> is not allowed here`);
    else
        checkAttributes(NONE, element);

    const children = target => validateBlock(target.children, reserved, builtins);

    switch (name) {
    case 's':
    case 'num':
        if (element.elementChildren.length > 0)
            throw element.error(`<${name}> may only contain text`);
        break;
    case 'let':
        checkName(element.attributes.get('name'), reserved, element);
        children(element);
        break;
    case 'fn':
        // Python's split() also splits on tabs and line breaks, which attribute values never hold.
        for (const param of splitNames(element.attributes.get('params') ?? ''))
            checkName(param, reserved, element);
        children(element);
        break;
    case 'for':
        checkName(element.attributes.get('name'), reserved, element);
        checkName(element.attributes.get('index'), reserved, element);
        children(element);
        break;
    case 'fail':
        if (element.attributes.get('kind') === 'script')
            throw element.error('a script cannot raise kind script');
        children(element);
        break;
    case 'map':
        for (const child of element.children) {
            if (!(child instanceof Element))
                throw element.error('<map> may only contain key elements');
            checkAttributes(NONE, child);
            children(child);
        }
        break;
    case 'cond':
        for (const child of element.children) {
            if (!(child instanceof Element) || (child.name !== 'case' && child.name !== 'else'))
                throw element.error('<cond> may only contain <case> and <else>');
            checkAttributes(NONE, child);
            children(child);
        }
        break;
    case 'try':
        for (const child of element.children) {
            if (!(child instanceof Element))
                continue;
            if (child.name === 'catch' || child.name === 'finally') {
                checkAttributes(child.name === 'catch' ? CATCH_ATTRIBUTES : NONE, child);
                if (child.name === 'catch')
                    checkName(child.attributes.get('name'), reserved, child);
                children(child);
            } else {
                validate(child, reserved, builtins);
            }
        }
        break;
    default:
        children(element);
    }
}
