// Texts and numbers the panel shows. Nothing here needs GNOME Shell, so it is tested with plain gjs.

/** Remaining percent of a window, 0–100. */
export function remainingPercent(window) {
    return Math.min(Math.max(100 - window.used, 0), 100);
}

/** The window with the least remaining quota, used for compact summaries; null without windows. */
export function mostConstrained(snapshot) {
    let best = null;
    for (const window of snapshot?.windows ?? []) {
        if (best === null || remainingPercent(window) < remainingPercent(best))
            best = window;
    }
    return best;
}

/** `23% left`. */
export function leftText(window) {
    return `${roundHalfAway(remainingPercent(window))}% left`;
}

function roundHalfAway(value) {
    return Math.floor(value + 0.5);
}

export function windowTitle(window) {
    return window.group ? `${window.group} · ${window.label}` : window.label;
}

/** How urgent a window is: `low` at 10% left or less, `warning` at 25% or less, else `normal`. */
export function level(window) {
    const remaining = remainingPercent(window);
    if (remaining <= 10)
        return 'low';
    return remaining <= 25 ? 'warning' : 'normal';
}

/** A time span in seconds as `<1m`, `12m`, `3h 5m` or `2d 4h`. */
export function relative(span) {
    const totalMinutes = Math.floor(Math.max(span, 0) / 60);
    const totalHours = Math.floor(totalMinutes / 60);
    const totalDays = Math.floor(totalHours / 24);
    if (totalMinutes < 1)
        return '<1m';
    if (totalHours < 1)
        return `${totalMinutes}m`;
    if (totalDays < 1) {
        const minutes = totalMinutes % 60;
        return minutes === 0 ? `${totalHours}h` : `${totalHours}h ${minutes}m`;
    }
    const hours = totalHours % 24;
    return hours === 0 ? `${totalDays}d` : `${totalDays}d ${hours}h`;
}

function sameDay(a, b) {
    return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
}

/**
 * When a window resets, e.g. `Resets in 2h 5m · 7:00 PM`, or the CLI's own words when the time is unknown.
 * @param {{resetsAt: ?number, resetText: ?string}} window
 * @param {number} now seconds since the epoch
 * @param {string|string[]} [locale] for the clock time; the user's by default
 */
export function resetText(window, now, locale = []) {
    if (window.resetsAt === null)
        return window.resetText ?? '';
    const date = new Date(window.resetsAt * 1000);
    const time = date.toLocaleTimeString(locale, {hour: 'numeric', minute: '2-digit'});
    const when = sameDay(date, new Date(now * 1000))
        ? time
        : `${date.toLocaleDateString(locale, {month: 'short', day: 'numeric'})} ${time}`;
    return window.resetsAt <= now ? `Reset due · ${when}` : `Resets in ${relative(window.resetsAt - now)} · ${when}`;
}

/** `Updated 3m ago`. */
export function updatedText(fetchedAt, now) {
    if (fetchedAt === null || fetchedAt === undefined)
        return 'Not updated yet';
    const span = relative(now - fetchedAt);
    return span === '<1m' ? 'Updated just now' : `Updated ${span} ago`;
}

/** Choices offered for automatic refresh, in minutes; 0 means manual refresh only. */
export const REFRESH_INTERVALS = [0, 1, 2, 5, 10, 15, 30, 60];

export function intervalText(minutes) {
    if (minutes === 0)
        return 'Off (manual only)';
    if (minutes === 1)
        return 'Every minute';
    if (minutes === 60)
        return 'Every hour';
    return minutes % 60 === 0 ? `Every ${minutes / 60} hours` : `Every ${minutes} minutes`;
}

// MARK: - Accounts

/** How the signed-in account (usually an email address) can be shown. */
export const ACCOUNT_DISPLAYS = ['full', 'masked', 'hidden'];

// A fixed number of dots, so the masked text does not reveal the original length.
const DOTS = '•••';

function maskPart(part, keepLast = true) {
    const scalars = [...part];
    if (scalars.length === 0)
        return DOTS;
    // Short parts would be mostly revealed by their first and last character.
    if (!keepLast || scalars.length <= 3)
        return scalars[0] + DOTS;
    return scalars[0] + DOTS + scalars.at(-1);
}

/** `name@example.com` becomes `n•••e@e•••.com`; other text keeps only its first and last character. */
export function maskAccount(account) {
    const text = account.trim();
    const at = text.lastIndexOf('@');
    if (at < 0)
        return maskPart(text);
    const domain = text.slice(at + 1);
    const dot = domain.lastIndexOf('.');
    // The top-level domain says little about the account, so it is kept.
    const maskedDomain = dot > 0 ? maskPart(domain.slice(0, dot), false) + domain.slice(dot) : maskPart(domain);
    return `${maskPart(text.slice(0, at))}@${maskedDomain}`;
}

/** The account as it should be shown, or null when it should not be shown. */
export function formatAccount(account, display) {
    if (!account || display === 'hidden')
        return null;
    return display === 'masked' ? maskAccount(account) : account;
}

// MARK: - Providers

/** Whether the panel shows a provider: turned on, and its CLI is installed. */
export function isVisible(state) {
    return state.isEnabled && state.isInstalled;
}

/** The line next to a provider's name: plan, account and how fresh the data is. */
export function subtitle(state, now, accountDisplay) {
    const parts = [];
    if (state.snapshot?.plan)
        parts.push(state.snapshot.plan);
    const account = formatAccount(state.snapshot?.account, accountDisplay);
    if (account !== null)
        parts.push(account);
    if (state.isRefreshing)
        parts.push('Refreshing…');
    else if (state.snapshot)
        parts.push(updatedText(state.snapshot.fetchedAt, now));
    return parts.join(' · ');
}

/** A provider's error as the panel shows it, or null. */
export function errorText(state) {
    if (!state.error)
        return null;
    return state.isAutoRefreshPaused
        ? `${state.error} Automatic refresh is paused; use Refresh after signing in.`
        : state.error;
}

/** Remaining percent of each visible provider's most constrained window (null without data), for the icon. */
export function statusBars(states) {
    return states.filter(isVisible).map(state => {
        const window = mostConstrained(state.snapshot);
        return window === null ? null : remainingPercent(window);
    });
}

/** One line per visible provider, for screen readers. */
export function statusSummary(states) {
    const lines = ['Headroom'];
    for (const state of states.filter(isVisible)) {
        const window = mostConstrained(state.snapshot);
        let text = '…';
        if (window !== null)
            text = leftText(window);
        else if (state.needsSignIn)
            text = 'sign-in required';
        else if (state.error)
            text = 'error';
        else if (state.snapshot)
            text = state.snapshot.plan ?? 'no quota data';
        lines.push(`${state.provider.name}: ${text}`);
    }
    return lines.join('\n');
}

/** What the panel says when it has no provider to show. */
export function noProvidersText(states) {
    if (states.length === 0)
        return 'Headroom could not find its provider scripts.';
    if (states.some(state => state.isInstalled && !state.isEnabled))
        return 'All installed tools are turned off. Open Settings to show them.';
    const names = states.map(state => state.provider.name).join(', ');
    return `No supported CLI found. Install one of these and sign in: ${names}.`;
}
