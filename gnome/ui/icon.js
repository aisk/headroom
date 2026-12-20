// The panel icon: one horizontal bar per provider, filled with the remaining quota of its most
// constrained window. It is drawn in the panel's text color, except for a bar that is critically low.

import GObject from 'gi://GObject';
import St from 'gi://St';

const LOW_THRESHOLD = 10;
const MAX_BARS = 3;

function setColor(cr, color, alpha = 1) {
    cr.setSourceRGBA(color.red / 255, color.green / 255, color.blue / 255, color.alpha / 255 * alpha);
}

function roundedBar(cr, x, y, width, height) {
    const radius = height / 2;
    cr.newSubPath();
    cr.arc(x + width - radius, y + radius, radius, -Math.PI / 2, Math.PI / 2);
    cr.arc(x + radius, y + radius, radius, Math.PI / 2, Math.PI * 1.5);
    cr.closePath();
}

export const StatusIcon = GObject.registerClass(
class HeadroomStatusIcon extends St.DrawingArea {
    _init(params = {}) {
        super._init({style_class: 'headroom-icon', ...params});
        this._bars = [null];
    }

    /** @param {Array<?number>} remaining remaining percent per provider; null means no data */
    setBars(remaining) {
        this._bars = remaining.length === 0 ? [null] : remaining.slice(0, MAX_BARS);
        this.queue_repaint();
    }

    vfunc_repaint() {
        const cr = this.get_context();
        const [width, height] = this.get_surface_size();
        const node = this.get_theme_node();
        const foreground = node.get_foreground_color();
        const [hasCritical, critical] = node.lookup_color('-headroom-critical-color', false);

        // The same proportions as the tray icons of the other platforms, in a square.
        const box = Math.min(width, height);
        const originX = (width - box) / 2;
        const originY = (height - box) / 2;
        const count = this._bars.length;
        const barHeight = box * [0.34, 0.27, 0.2][count - 1];
        const gap = barHeight * (count === 2 ? 0.75 : 0.6);
        const top = originY + (box - (count * barHeight + (count - 1) * gap)) / 2;
        const left = originX + box * 0.06;
        const length = box * 0.88;

        this._bars.forEach((remaining, index) => {
            const y = top + index * (barHeight + gap);
            roundedBar(cr, left, y, length, barHeight);
            setColor(cr, foreground, remaining === null ? 0.3 : 0.38);
            cr.fill();
            if (remaining === null || remaining <= 0)
                return;

            // Fill proportional to the remaining quota; keep at least a visible dot.
            const filled = Math.max(length * Math.min(remaining / 100, 1), barHeight * 0.9);
            cr.save();
            cr.rectangle(left, y, filled, barHeight);
            cr.clip();
            roundedBar(cr, left, y, length, barHeight);
            setColor(cr, remaining <= LOW_THRESHOLD && hasCritical ? critical : foreground);
            cr.fill();
            cr.restore();
        });
        cr.$dispose();
    }
});
