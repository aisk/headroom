// Times (SPEC §5.5). Instants are seconds since the Unix epoch.

import {parseNumber, trim} from './values.js';

const pad = (value, width) => String(value).padStart(width, '0');

/** `YYYY-MM-DDTHH:MM:SSZ`, truncated to whole seconds; null outside the years 1–9999. */
export function formatTime(seconds) {
    const date = new Date(Math.floor(seconds) * 1000);
    const year = date.getUTCFullYear();
    if (Number.isNaN(year) || year < 1 || year > 9999)
        return null;
    return `${pad(year, 4)}-${pad(date.getUTCMonth() + 1, 2)}-${pad(date.getUTCDate(), 2)}T` +
        `${pad(date.getUTCHours(), 2)}:${pad(date.getUTCMinutes(), 2)}:${pad(date.getUTCSeconds(), 2)}Z`;
}

/**
 * The instant of a calendar date and time in UTC, or null when there is no such date.
 * (Date.UTC would read the years 0–99 as 1900–1999.)
 */
export function utcSeconds(year, month, day, hour = 0, minute = 0, second = 0) {
    const date = new Date(0);
    date.setUTCFullYear(year, month - 1, day);
    date.setUTCHours(hour, minute, second, 0);
    if (date.getUTCFullYear() !== year || date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day ||
        date.getUTCHours() !== hour || date.getUTCMinutes() !== minute || date.getUTCSeconds() !== second)
        return null;
    return date.getTime() / 1000;
}

const ISO = new RegExp(
    '^([0-9]{4})-([0-9]{2})-([0-9]{2})' +
    '(?:[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})(\\.[0-9]+)?(Z|z|[+-][0-9]{2}:?[0-9]{2})?)?$');

/** Reads epoch seconds (number or string), ISO 8601 date-times and dates; null when unreadable. */
export function parseTime(value) {
    let seconds = null;
    if (typeof value === 'number') {
        seconds = value;
    } else if (typeof value === 'string') {
        const text = trim(value);
        seconds = parseNumber(text);
        if (seconds === null) {
            const match = ISO.exec(text);
            if (match === null)
                return null;
            const year = Number(match[1]);
            if (year < 1)
                return null;
            const base = utcSeconds(
                year, Number(match[2]), Number(match[3]),
                Number(match[4] ?? 0), Number(match[5] ?? 0), Number(match[6] ?? 0));
            if (base === null)
                return null;
            let offset = 0;
            const zone = match[8];
            if (zone !== undefined && zone !== 'Z' && zone !== 'z') {
                const digits = zone.slice(1).replace(':', '');
                offset = (Number(digits.slice(0, 2)) * 3600 + Number(digits.slice(2)) * 60) * (zone[0] === '-' ? -1 : 1);
            }
            seconds = base - offset;
        }
    } else {
        return null;
    }
    return formatTime(seconds) === null ? null : seconds;
}
