// Runs every test: gjs -m tests/run.js [filter]

import GLib from 'gi://GLib';
import System from 'system';

import {run} from './harness.js';
import './test-language.js';
import './test-probes.js';
import './test-profile.js';
import './test-usage.js';

const loop = new GLib.MainLoop(null, false);
let failed = 1;
run(ARGV[0] ?? '').then(count => {
    failed = count;
}, error => {
    printerr(`${error}\n${error?.stack ?? ''}`);
}).finally(() => loop.quit());
loop.run();
System.exit(failed === 0 ? 0 : 1);
