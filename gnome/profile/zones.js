// Time zones for reset descriptions (PROFILE.md §6), on GLib's time zone database.

import GLib from 'gi://GLib';

/** The IANA time zone called `name`, or null when there is none. */
export function zoneNamed(name) {
    if (name === 'UTC')
        return GLib.TimeZone.new_utc();
    // GLib also reads names that are no IANA zones: `Z`, and POSIX rules such as `EST5EDT,M3.2.0,M11.1.0`.
    if (!/^[A-Za-z_]+(?:\/[A-Za-z0-9_+-]+)*$/.test(name) || /^z$/i.test(name))
        return null;
    try {
        return GLib.TimeZone.new_identifier(name);
    } catch {
        return null;
    }
}

export function localZone() {
    return GLib.TimeZone.new_local();
}

/** Seconds east of UTC in `zone` at an instant. */
export function offsetAt(zone, seconds) {
    return zone.get_offset(zone.find_interval(GLib.TimeType.UNIVERSAL, Math.floor(seconds)));
}

/**
 * The instant of a wall-clock time in `zone`, given as the seconds since the epoch that the same
 * calendar date and time has in UTC. A time that occurs twice (clocks set back) is the first one; a
 * time that never occurs (clocks set forward) is read with the offset from before the change.
 */
export function wallClockInstant(zone, wallSeconds) {
    const before = offsetAt(zone, wallSeconds - 86_400);
    const after = offsetAt(zone, wallSeconds + 86_400);
    if (before === after)
        return wallSeconds - before;
    const early = wallSeconds - before;
    const late = wallSeconds - after;
    return offsetAt(zone, early) !== before && offsetAt(zone, late) === after ? late : early;
}
