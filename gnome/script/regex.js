// Regular expressions (SPEC §5.4) on JavaScript's RegExp.
//
// Scripts write patterns in the dialect .NET, ICU and Python share. JavaScript reads some of it
// differently, so a pattern is rewritten before it is compiled:
//
// - `.` and the anchors know only `\n` as a line terminator, where JavaScript also knows `\r`, U+2028
//   and U+2029; and `$` also matches before a line break that ends the text.
// - Patterns are compiled in Unicode mode, so `.` and classes match whole scalar values. That mode
//   refuses what the other engines read as literals (`]` and `}` on their own, a `{` that starts no
//   quantifier, escaped punctuation), so those are rewritten too.

import {ScriptError} from './values.js';

const SYNTAX = new Set('^$\\.*+?()[]{}|/');
const QUANTIFIER = /\{[0-9]+(?:,[0-9]*)?\}/y;
const GROUP_NAME = /\(\?<([A-Za-z][A-Za-z0-9]*)>/y;

function escaped(char, inClass) {
    if (/[A-Za-z0-9]/.test(char))
        return `\\${char}`;
    if (SYNTAX.has(char) || (char === '-' && inClass))
        return `\\${char}`;
    return char;
}

/**
 * Rewrites a pattern for RegExp in Unicode mode.
 * @returns {{source: string, groups: string[]}} the source, and the named groups in pattern order
 */
export function translate(pattern, multiline, dotall) {
    const out = [];
    const groups = [];
    const n = pattern.length;
    let i = 0;
    let inClass = false;
    while (i < n) {
        const char = pattern[i];
        if (char === '\\') {
            if (i + 1 >= n)
                throw ScriptError.script(`invalid pattern ${pattern}`);
            const next = String.fromCodePoint(pattern.codePointAt(i + 1));
            out.push(escaped(next, inClass));
            i += 1 + next.length;
        } else if (inClass) {
            if (char === ']')
                inClass = false;
            out.push(char === '[' ? '\\[' : char);
            i++;
        } else if (char === '[') {
            inClass = true;
            out.push('[');
            i++;
            if (pattern[i] === '^') {
                out.push('^');
                i++;
            }
            // A ']' right after '[' or '[^' is a literal.
            if (pattern[i] === ']') {
                out.push('\\]');
                i++;
            }
        } else if (char === '.') {
            out.push(dotall ? '[\\s\\S]' : '[^\\n]');
            i++;
        } else if (char === '^') {
            out.push(multiline ? '(?:(?<![\\s\\S])|(?<=\\n))' : '(?<![\\s\\S])');
            i++;
        } else if (char === '$') {
            out.push(multiline ? '(?=\\n|(?![\\s\\S]))' : '(?=\\n?(?![\\s\\S]))');
            i++;
        } else if (char === '(') {
            GROUP_NAME.lastIndex = i;
            const named = GROUP_NAME.exec(pattern);
            if (named !== null)
                groups.push(named[1]);
            out.push('(');
            i++;
        } else if (char === '{') {
            QUANTIFIER.lastIndex = i;
            const quantifier = QUANTIFIER.exec(pattern);
            if (quantifier !== null) {
                out.push(quantifier[0]);
                i += quantifier[0].length;
            } else {
                out.push('\\{');
                i++;
            }
        } else if (char === '}' || char === ']') {
            out.push(`\\${char}`);
            i++;
        } else {
            out.push(char);
            i++;
        }
    }
    return {source: out.join(''), groups};
}

const cache = new Map();
const CACHE_SIZE = 256;

/**
 * @returns {{regex: RegExp, groups: string[]}} a global RegExp (set `lastIndex` before `exec`) and its
 *   named groups in pattern order
 */
export function compilePattern(pattern, ignoreCase, multiline, dotall) {
    const key = `${ignoreCase ? 'i' : '-'}${multiline ? 'm' : '-'}${dotall ? 's' : '-'}${pattern}`;
    let compiled = cache.get(key);
    if (compiled === undefined) {
        try {
            const {source, groups} = translate(pattern, multiline, dotall);
            compiled = {regex: new RegExp(source, ignoreCase ? 'giu' : 'gu'), groups};
        } catch {
            throw ScriptError.script(`invalid pattern ${pattern}`);
        }
        if (cache.size >= CACHE_SIZE)
            cache.delete(cache.keys().next().value);
        cache.set(key, compiled);
    }
    return compiled;
}

/** Key "0" for the whole match, then one key per named group in pattern order (null when it did not take part). */
export function matchMap(match, compiled) {
    const result = new Map([['0', match[0]]]);
    for (const name of compiled.groups)
        result.set(name, match.groups?.[name] ?? null);
    return result;
}

/** The first match in `text`, or null. */
export function search(compiled, text) {
    compiled.regex.lastIndex = 0;
    return compiled.regex.exec(text);
}

/** Every non-overlapping match in `text`. */
export function findAll(compiled, text) {
    compiled.regex.lastIndex = 0;
    return [...text.matchAll(compiled.regex)];
}
