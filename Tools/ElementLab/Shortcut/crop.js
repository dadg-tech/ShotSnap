// Local calculation for an X feed. All coordinates are original screenshot pixels.
function card(rgba, w, h, columns, keepReactions = false, recoverFooter = false) {
    if (w < 240 || h <= w || h > w * 4) return null;
    function gray(x, y) {
        const i = 4 * (columns * y + Math.floor(x * columns / w));
        return (rgba[i] + rgba[i + 1] + rgba[i + 2]) / 3;
    }
    const median = list => list.sort((a, b) => a - b)[list.length >> 1];
    const edge = [];
    for (let y = 0; y < h; y += 10) edge.push(gray(0, y));
    const bg = median(edge);
    const full = [], inset = [];
    // Compare thin rules, ignoring buttons overlaid on part of the row.
    const step = Math.max(1, Math.floor(w / 300));
    for (let y = 1; y < h - 1; y++) {
        const tone = median([gray(w / 4, y), gray(w / 2, y), gray(w * 0.75, y)]);
        if (Math.abs(tone - bg) < 14 || Math.abs(tone - bg) > 95) continue;
        let match = 0, above = 0, below = 0;
        for (let x = 0; x < w; x += step) {
            if (Math.abs(gray(x, y) - tone) > 2) continue;
            match++;
            if (Math.abs(gray(x, y - 1) - tone) <= 2) above++;
            if (Math.abs(gray(x, y + 1) - tone) <= 2) below++;
        }
        if (match * step < w / 2 || Math.min(above, below) * step > w / 5) continue;
        // Narrow previews can blend the scrollbar into the rightmost column.
        // Confirm the same thin line just inside that edge, still requiring the left edge.
        const right = Math.abs(gray(w - 2, y) - tone) < 3 ||
            (columns <= 96 && Math.abs(gray(w * 0.96, y) - tone) < 3);
        const rows = Math.abs(gray(1, y) - tone) < 3 && right ? full : inset;
        if (!rows.length || y - rows[rows.length - 1] > 2) rows.push(y);
    }
    // The floating navigation bar can obscure the middle of a divider just
    // below an attachment. Require a thin matching rule on both exposed ends.
    const minFooter = Math.floor(w * 0.06);
    function footerDivider(edge, stop = h - 1) {
        const limit = Math.min(stop, edge + w * 0.15);
        for (let y = edge + minFooter; y < limit; y++) {
            const tone = gray(1, y);
            const contrast = Math.abs(tone - bg);
            if (contrast < 14 || contrast > 95) continue;
            if ([1, w - 2].every(x => Math.abs(gray(x, y) - tone) < 4 &&
                Math.abs(gray(x, y - 1) - bg) < 14 && Math.abs(gray(x, y + 1) - bg) < 14)) {
                return y;
            }
        }
        return null;
    }
    const choices = [];
    full.forEach((line, i) => {
        const start = line + 1;
        let divider = full[i + 1];
        let end = divider || h;
        if (end - start < w / 4) return;
        let author = 0;
        for (let y = start + Math.floor(w / 28); y < start + w / 7; y++) {
            for (let x = w / 30; x < w / 8; x += 5) {
                if (Math.abs(gray(x, y) - bg) > 20) { author++; break; }
            }
        }
        if (author < w / 38) return;
        if (end === h) {
            const edges = inset.filter(y => y > start + w / 14);
            const last = edges[edges.length - 1];
            if (edges.length < 2 || last - edges[0] < w / 7 ||
                edges[0] >= h - w / 3 || last <= h - w / 2) return;
            end = Math.min(h, last + Math.floor(w / 50));
            if (keepReactions) divider = footerDivider(last);
            // A floating bar can contribute inset edges below the real attachment.
            // Retry earlier plausible edges only to shorten the original fallback.
            if (keepReactions && recoverFooter && !divider) {
                let stop = last;
                for (let j = edges.length - 2; j > 0; j--) {
                    const edge = edges[j];
                    if (edge <= h - w / 2 || edge - edges[0] < w / 7) break;
                    divider = footerDivider(edge, stop);
                    if (divider) break;
                    stop = Math.min(stop, edge + minFooter);
                }
            }
        } else {
            // A row of sparse, widely separated clusters indicates reactions.
            let left = w, right = -1, gaps = 0, top = end;
            for (let x = 0; x < w; x++) {
                for (let y = end - Math.floor(w * 0.09); y < end - w / 60; y++) {
                    if (Math.abs(gray(x, y) - bg) <= 20) continue;
                    if (right >= 0 && x - right > w / 35) gaps++;
                    left = Math.min(left, x);
                    right = x;
                    if (x > w / 6 && x < w * 0.75) top = Math.min(top, y);
                    break;
                }
            }
            if (gaps >= 3 && right - left > w / 2 && top < end) end = top - Math.floor(w / 100);
        }
        // Rank by content in both versions so including the footer never changes the selected post.
        const distance = start <= h / 2 && end > h / 2 ? 0 : Math.abs(start + end - h);
        choices.push({start, end: keepReactions && divider ? divider : end, distance});
    });
    return choices.sort((a, b) => a.distance - b.distance)[0] || null;
}

function crop(image, keepReactions = false, recoverFooter = false) {
    const w = Number(image.dataset.width.replace(/[^0-9]/g, ''));
    const columns = image.naturalWidth, h = image.naturalHeight;
    if (!w || w > 10000 || columns * h > 8000000) return;
    const canvas = document.createElement('canvas');
    canvas.width = columns;
    canvas.height = h;
    const ctx = canvas.getContext('2d');
    ctx.drawImage(image, 0, 0);
    const bounds = card(ctx.getImageData(0, 0, columns, h).data, w, h, columns, keepReactions, recoverFooter);
    // Return two small integers. Shortcuts crops the original, full-size PNG.
    if (bounds) document.body.textContent = bounds.start + '|' + (bounds.end - bounds.start);
}
