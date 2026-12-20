// What the menu shows: a header with Refresh and Settings, and one card per provider with a bar per
// quota window.

import Clutter from 'gi://Clutter';
import GObject from 'gi://GObject';
import Pango from 'gi://Pango';
import St from 'gi://St';

import * as formatting from '../usage/formatting.js';

function box(styleClass, {vertical = false, ...params} = {}) {
    const actor = new St.BoxLayout({style_class: styleClass, ...params});
    // St.BoxLayout's own property for this changed its name between the supported versions.
    actor.layout_manager.orientation = vertical ? Clutter.Orientation.VERTICAL : Clutter.Orientation.HORIZONTAL;
    return actor;
}

function label(text, styleClass, {wrap = false, ...params} = {}) {
    const actor = new St.Label({text, style_class: styleClass, ...params});
    if (wrap) {
        actor.clutter_text.line_wrap = true;
        actor.clutter_text.line_wrap_mode = Pango.WrapMode.WORD_CHAR;
        actor.clutter_text.ellipsize = Pango.EllipsizeMode.NONE;
    }
    return actor;
}

function setColor(cr, color) {
    cr.setSourceRGBA(color.red / 255, color.green / 255, color.blue / 255, color.alpha / 255);
}

function capsule(cr, width, height) {
    const radius = height / 2;
    cr.newSubPath();
    cr.arc(width - radius, radius, radius, -Math.PI / 2, Math.PI / 2);
    cr.arc(radius, radius, radius, Math.PI / 2, Math.PI * 1.5);
    cr.closePath();
}

/** A slim meter. The style gives the color of the track and of the fill (the text color). */
const QuotaBar = GObject.registerClass(
class HeadroomQuotaBar extends St.DrawingArea {
    _init(fraction, level) {
        super._init({style_class: `headroom-bar headroom-bar-${level}`, x_expand: true});
        this._fraction = Math.min(Math.max(fraction, 0), 1);
    }

    vfunc_repaint() {
        const cr = this.get_context();
        const [width, height] = this.get_surface_size();
        const node = this.get_theme_node();
        const [hasTrack, track] = node.lookup_color('-headroom-track-color', false);
        if (hasTrack) {
            capsule(cr, width, height);
            setColor(cr, track);
            cr.fill();
        }
        if (this._fraction > 0) {
            // Keep at least a visible dot.
            capsule(cr, Math.max(width * this._fraction, height), height);
            setColor(cr, node.get_foreground_color());
            cr.fill();
        }
        cr.$dispose();
    }
});

function windowRow(window, now) {
    const row = box('headroom-window', {vertical: true, x_expand: true});
    const header = box('headroom-window-header', {x_expand: true});
    header.add_child(label(formatting.windowTitle(window), 'headroom-window-title', {x_expand: true}));
    header.add_child(label(formatting.leftText(window), 'headroom-window-left'));
    row.add_child(header);
    row.add_child(new QuotaBar(formatting.remainingPercent(window) / 100, formatting.level(window)));
    const reset = formatting.resetText(window, now);
    if (reset)
        row.add_child(label(reset, 'headroom-reset', {wrap: true}));
    return row;
}

function providerCard(state, now, accountDisplay) {
    const card = box('headroom-card', {vertical: true});
    const header = box('headroom-card-header', {x_expand: true});
    header.add_child(label(state.provider.name, 'headroom-provider', {y_align: Clutter.ActorAlign.CENTER}));
    header.add_child(label(formatting.subtitle(state, now, accountDisplay), 'headroom-dim', {
        x_expand: true, y_align: Clutter.ActorAlign.CENTER,
    }));
    card.add_child(header);

    for (const window of state.snapshot?.windows ?? [])
        card.add_child(windowRow(window, now));
    if (state.snapshot?.note)
        card.add_child(label(state.snapshot.note, 'headroom-dim', {wrap: true}));
    const error = formatting.errorText(state);
    if (error)
        card.add_child(label(error, 'headroom-error', {wrap: true}));
    return card;
}

function iconButton(iconName, name, onClicked) {
    const button = new St.Button({
        style_class: 'icon-button',
        can_focus: true,
        accessible_name: name,
        child: new St.Icon({icon_name: iconName, icon_size: 16}),
    });
    button.connect('clicked', onClicked);
    return button;
}

export const UsagePanel = GObject.registerClass(
class HeadroomUsagePanel extends St.BoxLayout {
    /**
     * @param {object} actions
     * @param {() => void} actions.onRefresh
     * @param {() => void} actions.onSettings
     */
    _init({onRefresh, onSettings}) {
        super._init({style_class: 'headroom-panel', x_expand: true});
        this.layout_manager.orientation = Clutter.Orientation.VERTICAL;

        const header = box('headroom-header', {x_expand: true});
        header.add_child(label('Headroom', 'headroom-title', {x_expand: true, y_align: Clutter.ActorAlign.CENTER}));
        header.add_child(iconButton('view-refresh-symbolic', 'Refresh now', onRefresh));
        header.add_child(iconButton('emblem-system-symbolic', 'Settings', onSettings));
        this.add_child(header);

        this._cards = box('headroom-cards', {vertical: true});
        // Only a panel taller than the screen scrolls.
        this._scroll = new St.ScrollView({
            hscrollbar_policy: St.PolicyType.NEVER,
            vscrollbar_policy: St.PolicyType.AUTOMATIC,
            overlay_scrollbars: true,
            child: this._cards,
        });
        this.add_child(this._scroll);
    }

    /** @param {number} height the most the cards may take, in logical pixels */
    setMaxHeight(height) {
        this._scroll.style = `max-height: ${Math.max(Math.floor(height), 100)}px;`;
    }

    /**
     * Shows the providers as they are now.
     * @param {object} content
     * @param {import('../usage/monitor.js').ProviderState[]} content.states
     * @param {?string} content.message shown in place of the cards, when Headroom has no states yet
     * @param {string} content.accountDisplay
     */
    setContent({states, message, accountDisplay}) {
        this._cards.destroy_all_children();
        const now = Date.now() / 1000;
        const visible = states.filter(formatting.isVisible);
        for (const state of visible)
            this._cards.add_child(providerCard(state, now, accountDisplay));
        if (visible.length === 0)
            this._cards.add_child(label(message ?? formatting.noProvidersText(states), 'headroom-empty', {wrap: true}));
    }
});
