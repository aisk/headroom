// The language conformance tests (lang/conformance) and host checks on documents.

import {Runner, parseDocument} from './conformance.js';
import {Failures, assert, assertEqual, assertThrows, path, readBytes, test, xmlFiles} from './harness.js';
import {Engine, ScriptError} from '../script/index.js';

test('language conformance', async () => {
    const engine = new Engine();
    engine.register('effect', 0, 0, null, {effectful: true});
    const failures = new Failures();
    const runner = new Runner(engine, failures);
    for (const file of xmlFiles(path('lang', 'conformance'))) {
        const root = parseDocument(readBytes(file), file.split('/').pop());
        assertEqual(root.name, 'tests', file);
        await runner.runTests(root);
    }
    assert(runner.count > 0, 'no tests ran');
    failures.check();
    print(`      ${runner.count} cases`);
});

const bytes = text => new TextEncoder().encode(text);

async function assertRejected(data, fragment) {
    const error = await assertThrows(() => parseDocument(data, 'test.xml'), e => e instanceof ScriptError);
    assert(error.message.includes(fragment), `expected a message containing ${fragment}, got ${error.message}`);
}

// Checks on documents that the conformance format cannot express (SPEC §1.1).

test('nesting is limited', async () => {
    parseDocument(bytes('<do>'.repeat(64) + '</do>'.repeat(64)), 'test.xml');
    await assertRejected(bytes('<do>'.repeat(65) + '</do>'.repeat(65)), 'nest more than 64');
    await assertRejected(bytes('<do>'.repeat(200_000) + '</do>'.repeat(200_000)), 'nest more than 64');
});

test('documents are UTF-8', async () => {
    parseDocument(bytes('﻿<?xml version="1.0" encoding="UTF-8"?><s>é</s>'), 'test.xml');
    const utf16 = Uint8Array.from([0xff, 0xfe, ...[...'<?xml version="1.0" encoding="UTF-16"?><s/>'].flatMap(c => [c.charCodeAt(0), 0])]);
    await assertRejected(utf16, 'UTF-8');
    await assertRejected(Uint8Array.from([...bytes('<?xml version="1.0" encoding="ISO-8859-1"?><s>'), 0xe9, ...bytes('</s>')]), 'UTF-8');
    await assertRejected(bytes('<?xml version="1.0" encoding="latin1"?><s>a</s>'), 'UTF-8');
});

test('documents are well-formed XML without a DOCTYPE', async () => {
    await assertRejected(bytes('<!DOCTYPE module><module/>'), 'DOCTYPE');
    await assertRejected(bytes('<a><b></a></b>'), 'test.xml:1: mismatched tag');
    await assertRejected(bytes('<a>\n<b x="1" x="2"/></a>'), 'test.xml:2: duplicate attribute');
    await assertRejected(bytes('<a>&nbsp;</a>'), 'undefined entity');
    await assertRejected(bytes('<a>&#1;</a>'), 'invalid character');
    await assertRejected(bytes('<a>\u0001</a>'), 'not well-formed');
    await assertRejected(bytes('<a/><b/>'), 'junk after document element');
    await assertRejected(bytes('<a>'), 'no element found');
    await assertRejected(bytes(''), 'invalid XML');
});

test('documents keep text, entities and line numbers', () => {
    const root = parseDocument(bytes(
        '<?xml version="1.0"?>\r\n<!-- c -->\r\n<a k="x&amp;&#10;y\tz">\n  <s> a&lt;b<!-- c --><![CDATA[<&]]> </s>\n  one &#x1F600;\n  <b/>\n</a>\n'), 'test.xml');
    assertEqual(root.line, 3);
    assertEqual(root.attributes.get('k'), 'x&\ny z');
    const [s, text, b] = root.children;
    assertEqual(s.rawText, ' a<b<& ');
    assertEqual(text, 'one \u{1F600}');
    assertEqual(b.line, 6);
});
