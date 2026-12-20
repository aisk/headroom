// The Headroom Script interpreter (see lang/SPEC.md).
//
// Hosts embed it through the names below; the other files are its implementation. Nothing here needs
// more than the JavaScript language itself, so it runs in GNOME Shell and in plain `gjs` alike.

export {Context} from './context.js';
export {Element, parseDocument} from './document.js';
export {Engine, Module} from './engine.js';
export {Call, Interpreter} from './interpreter.js';
export * as json from './json.js';
export * as time from './time.js';
export {
    Cancelled, ScriptError, ScriptFunction, WHITESPACE, equals, firstLine, scalarLength, scalarSlice, trim,
    typeName, withoutNulls,
} from './values.js';
