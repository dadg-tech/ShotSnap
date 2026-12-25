// Run with Node. The shortcut itself does not depend on Node.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const detector = {};
vm.runInNewContext(fs.readFileSync(__dirname + '/crop.js', 'utf8'), detector);

const width = 600, height = 1200, columns = 240;
for (const background of [0, 255]) {
    const foreground = 255 - background;
    const line = Math.abs(50 - background);
    const image = new Uint8ClampedArray(columns * height * 4).fill(background);
    function paint(x, y, w, h, color) {
        for (let i = y; i < y + h; i++) {
            image.fill(color, (i * columns + x) * 4, (i * columns + x + w) * 4);
        }
    }
    const match = () => detector.card(image, width, height, columns);
    assert.equal(match(), null);
    paint(0, 200, columns, 1, line);
    paint(0, 910, columns, 1, line);
    assert.equal(match(), null);
    paint(6, 220, 24, 60, foreground);
    assert.equal(match().start, 201);
    assert.equal(match().end, 910);
    for (const x of [40, 82, 124, 168, 220]) paint(x, 865, 6, 15, foreground);
    assert.equal(match().end, 859);
    assert.equal(detector.card(image, 1400, height, columns), null);
}
