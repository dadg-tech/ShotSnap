// Run with Node. The shortcut itself does not depend on Node.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const detector = {};
vm.runInNewContext(fs.readFileSync(__dirname + '/crop.js', 'utf8'), detector);

function checkFeed(columns, background) {
    const width = 600, height = 1200;
    const foreground = 255 - background;
    const line = Math.abs(50 - background);
    const image = new Uint8ClampedArray(columns * height * 4).fill(background);
    // Keep the same geometry in source pixels for both preview widths.
    function paint(x, y, w, h, color) {
        const left = Math.round(x * columns / width);
        const right = Math.round((x + w) * columns / width);
        for (let i = y; i < y + h; i++) {
            image.fill(color, (i * columns + left) * 4, (i * columns + right) * 4);
        }
    }
    const match = (keepReactions = false, recoverFooter = false) =>
        detector.card(image, width, height, columns, keepReactions, recoverFooter);
    assert.equal(match(), null);
    assert.equal(match(true), null);
    paint(0, 200, width, 1, line);
    paint(0, 910, width, 1, line);
    assert.equal(match(), null);
    paint(15, 220, 60, 60, foreground);
    assert.equal(match().start, 201);
    assert.equal(match().end, 910);
    for (const x of [100, 205, 310, 420, 550]) paint(x, 865, 15, 15, foreground);
    assert.equal(match().end, 859);
    assert.equal(match(true).start, 201);
    assert.equal(match(true).end, 910);
    assert.equal(match(true).distance, match().distance);
    assert.equal(detector.card(image, 1400, height, columns), null);

    // A bright scroll indicator can cover the rightmost column in Fast.
    paint(590, 195, 10, 14, foreground);
    if (columns === 96) {
        assert.equal(match().start, 201);
        assert.equal(match().end, 859);
    } else {
        assert.equal(match(), null);
    }
    // A line that stops well before the edge is not a divider.
    paint(535, 200, 65, 1, background);
    assert.equal(match(), null);

    // The first post's reactions straddle the centre, but the next post is closer.
    paint(0, 0, width, height, background);
    for (const y of [190, 620, 820]) paint(0, y, width, 1, line);
    for (const y of [210, 640]) paint(15, y, 60, 60, foreground);
    for (const x of [100, 205, 310, 420, 550]) paint(x, 585, 15, 15, foreground);
    assert.equal(match().start, 621);
    assert.equal(match(true).start, 621);

    // The floating bar covers the middle of the last divider below a photo.
    paint(0, 0, width, height, background);
    paint(0, 200, width, 1, line);
    paint(15, 220, 60, 60, foreground);
    paint(100, 530, 475, 1, line);
    paint(100, 1000, 475, 1, line);
    paint(0, 1060, 40, 1, line);
    assert.equal(match(true).end, 1012); // A single exposed edge is ambiguous.
    paint(560, 1060, 40, 1, line);
    assert.equal(match().end, 1012);
    assert.equal(match(true).end, 1060);
    assert.equal(match(true, true).end, 1060);

    // The top and bottom of an overlaid bar look like later attachment edges.
    paint(42, 1056, 516, 1, line);
    paint(42, 1140, 516, 1, line);
    assert.equal(match(true).end, 1152);
    assert.equal(match(true, true).end, 1060);
    assert.equal(match(true, true).start, match(true).start);
    assert.equal(match(true, true).distance, match(true).distance);
    // A single exposed end or a thick stripe cannot justify shortening the crop.
    paint(560, 1060, 40, 1, background);
    assert.equal(match(true, true).end, 1152);
    paint(560, 1060, 40, 2, line);
    assert.equal(match(true, true).end, 1152);
}

for (const columns of [240, 96]) {
    for (const bg of [0, 255]) checkFeed(columns, bg);
}
