// Reading human reset descriptions such as "resets Nov 5, 7pm (Asia/Tokyo)" (PROFILE.md §6).

import {WHITESPACE, time, trim} from '../script/index.js';
import {offsetAt, wallClockInstant, zoneNamed} from './zones.js';

const ZONE_SUFFIX = /\(([A-Za-z_]+(?:\/[A-Za-z0-9_+-]+)*)\)\s*$/;
const RESET_PREFIX = /^resets?\s*/i;
const SEPARATORS = /\s+at\s+|,/gi;
const MERIDIEM = /(?<=\d)\s*(am|pm)\b/gi;

const MONTHS_SHORT = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const MONTHS_LONG = [
    'january', 'february', 'march', 'april', 'may', 'june',
    'july', 'august', 'september', 'october', 'november', 'december',
];

const TIME_12 = /^(\d{1,2})(?::(\d{2}))?(AM|PM)$/;
const TIME_24 = /^(\d{1,2}):(\d{2})$/;
const DATE = /^([A-Za-z]+) (\d{1,2})(?: (\d{4}))?(?: (\S+))?$/;

const DAYS_IN_MONTH = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
const DAY = 86_400;

/** `h:mmAM` or `hAM` as [hour, minute], or null. */
function clock12(text) {
    const match = TIME_12.exec(text);
    if (match === null)
        return null;
    const hour = Number(match[1]);
    const minute = Number(match[2] ?? 0);
    if (hour < 1 || hour > 12 || minute > 59)
        return null;
    return [hour % 12 + (match[3] === 'PM' ? 12 : 0), minute];
}

/**
 * A wall-clock time in `zone`; a day past the end of the month rolls into the next one. Null when the
 * date is outside the years 1–9999.
 */
function wallClock(year, month, day, hour, minute, zone) {
    const first = year >= 1 && year <= 9999 ? time.utcSeconds(year, month, 1, hour, minute) : null;
    if (first === null)
        return null;
    const wall = first + (day - 1) * DAY;
    return time.formatTime(wall) === null ? null : wallClockInstant(zone, wall);
}

/**
 * @param {string} text the description
 * @param {number} now seconds since the epoch
 * @param {*} local the local time zone (see zones.js)
 * @returns {?number} the reset time in seconds since the epoch, or null
 */
export function parseReset(text, now, local) {
    let value = trim(text).replace(RESET_PREFIX, '');
    let zone = local;
    const suffix = ZONE_SUFFIX.exec(value);
    if (suffix !== null) {
        zone = zoneNamed(suffix[1]) ?? local;
        value = value.slice(0, suffix.index);
    }

    value = value.replace(SEPARATORS, ' ');
    // Collapse runs of whitespace into one space and trim.
    value = [...value].map(char => WHITESPACE.has(char) ? ' ' : char).join('').split(' ').filter(part => part).join(' ');
    value = value.replace(MERIDIEM, (_, meridiem) => meridiem.toUpperCase());
    if (value === '')
        return null;

    const today = new Date((Math.floor(now) + offsetAt(zone, now)) * 1000);
    const [year, month, day] = [today.getUTCFullYear(), today.getUTCMonth() + 1, today.getUTCDate()];

    // Time only: today at that time in the zone, or tomorrow when that is not after now.
    let clock = clock12(value);
    if (clock === null) {
        const match = TIME_24.exec(value);
        if (match !== null && Number(match[1]) <= 23 && Number(match[2]) <= 59)
            clock = [Number(match[1]), Number(match[2])];
    }
    if (clock !== null) {
        const candidate = wallClock(year, month, day, clock[0], clock[1], zone);
        return candidate !== null && candidate <= now
            ? wallClock(year, month, day + 1, clock[0], clock[1], zone)
            : candidate;
    }

    const match = DATE.exec(value);
    if (match === null)
        return null;
    const name = match[1].toLowerCase();
    const longName = !MONTHS_SHORT.includes(name);
    const resetMonth = (longName ? MONTHS_LONG : MONTHS_SHORT).indexOf(name) + 1;
    if (resetMonth === 0)
        return null;
    const resetDay = Number(match[2]);
    const [yearText, timeText] = [match[3], match[4]];
    // Full month names have no forms with a year (PROFILE.md §6).
    if (longName && yearText !== undefined)
        return null;
    let [hour, minute] = [0, 0];
    if (timeText !== undefined) {
        clock = clock12(timeText);
        if (clock === null)
            return null;
        [hour, minute] = clock;
    }

    const resetYear = yearText !== undefined ? Number(yearText) : year;
    const leap = resetYear % 4 === 0 && (resetYear % 100 !== 0 || resetYear % 400 === 0);
    const limit = resetMonth !== 2 || yearText === undefined || leap ? DAYS_IN_MONTH[resetMonth - 1] : 28;
    if (resetDay < 1 || resetDay > limit)
        return null;

    const result = wallClock(resetYear, resetMonth, resetDay, hour, minute, zone);
    if (result !== null && yearText === undefined && result < now - DAY)
        return wallClock(resetYear + 1, resetMonth, resetDay, hour, minute, zone);
    return result;
}
