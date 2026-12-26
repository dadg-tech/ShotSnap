"""Metrics for half-open source image row ranges [top, bottom)."""
import json
from math import ceil
from statistics import mean, median

CORE = {'photo', 'quote', 'long', 'short', 'empty', 'partial'}
TOLERANCE = 2


def fraction(n, d):
    return f'{n}/{d}' if d else '—'


def measure(fixtures, samples, plus=False, width=None, *, check_posts=False):
    rows = []
    times = []
    for fixture in fixtures:
        key = fixture['id']
        target = fixture.get('post' if plus else 'content')
        sample = samples[key]
        bounds = sample['bounds']
        if bounds is not None and not (0 <= bounds[0] < bounds[1] <= fixture['height']):
            raise ValueError(f'Invalid bounds for {key}: {bounds}')
        times.extend(sample['times'])
        pixels = sample.get('pixels')
        errors = None
        if pixels is False:
            status = 'pixels changed'
        elif target is None:
            status = 'false positive' if bounds else 'rejected'
        elif bounds is None:
            status = 'miss'
        else:
            errors = [abs(a - b) for a, b in zip(target, bounds)]
            if 'columns' in sample and sample['columns'] != [0, fixture['width']]:
                status = 'wrong width'
            else:
                status = 'exact' if max(errors) == 0 else 'near' if max(errors) <= TOLERANCE else 'wrong bounds'
        row = dict(id=key, expected=target, actual=bounds, errors=errors, status=status,
                   core=key.split('-')[0] in CORE, pixels=pixels, times_ms=sample['times'])
        if 'kind' in sample:
            row.update(kind=sample['kind'], columns=sample['columns'])
        if width:
            size = fixture['previewBytes'][str(width)]
            row.update(png_bytes=size, base64_bytes=4 * ceil(size / 3))
        rows.append(row)

    positives = [r for r in rows if r['expected']]
    detected = [r for r in positives if r['actual']]
    checked = [r for r in rows if r['pixels'] is not None]
    return dict(samples=len(times), p50_ms=median(times), p95_ms=sorted(times)[ceil(len(times) * .95) - 1],
                positive=len(positives), detected=len(detected),
                exact=sum(r['status'] == 'exact' for r in positives),
                within=sum(r['status'] in ('exact', 'near') for r in positives),
                negative=len(rows) - len(positives),
                false_positives=sum(r['status'] == 'false positive' for r in rows),
                mae_px=[mean(r['errors'][i] for r in detected) for i in (0, 1)] if detected else None,
                pixel_matches=sum(r['pixels'] for r in checked), pixel_checks=len(checked),
                preview_width=width, median_base64_bytes=median(r['base64_bytes'] for r in rows) if width else None,
                check_posts=check_posts, cases=rows)


def write_report(output, environment, results, strict):
    headers = ['Mode', 'Median ms', 'P95 ms', 'vs Auto', 'Found', 'Exact', f'±{TOLERANCE} px', 'FP',
               'Top / bottom MAE px', 'Same pixels', 'Base64 KiB']
    lines = ['# Element Lab benchmarks', '', ' · '.join(f'{k} {v}' for k, v in environment.items()), '',
             '| ' + ' | '.join(headers) + ' |', '|' + '---|' * len(headers)]
    failures = []
    passed = {'rejected', 'near', 'exact'}
    for name, m in results.items():
        reference = {'JS': 'JS Auto', 'CLI': 'CLI auto'}.get(name.split()[0])
        baseline = results.get(reference)
        ratio = baseline['p50_ms'] / m['p50_ms'] if baseline and m['p50_ms'] else None
        m['speedup_vs_auto'] = ratio
        row = [name, f"{m['p50_ms']:.3f}", f"{m['p95_ms']:.3f}", f'{ratio:.2f}×' if ratio else '—',
               *(fraction(m[k], m['positive']) for k in ('detected', 'exact', 'within')),
               fraction(m['false_positives'], m['negative']),
               ' / '.join(f'{v:.2f}' for v in m['mae_px']) if m['mae_px'] else '—',
               fraction(m['pixel_matches'], m['pixel_checks']),
               f"{m['median_base64_bytes'] / 1024:.1f}" if m['preview_width'] else '—']
        lines.append('| ' + ' | '.join(row) + ' |')
        for case in m['cases']:
            if case['status'] not in passed:
                failures.append((name, case))
    print('\n'.join(lines))
    lines += ['', 'JS and Swift measure detection only. CLI includes Shortcuts and PNG I/O.',
              'Found counts any crop on a positive case. Exact and ±2 px require both edges.',
              'FP counts crops on negatives. Base64 is the estimated preview payload only.',
              'Pixel equality is checked only for returned CLI images.', '', '## Outside tolerance', '']
    if not failures:
        lines.append('No mismatches.')
    for name, case in failures:
        group = 'core' if case['core'] else 'stress'
        kind = f" ({case['kind']})" if 'kind' in case else ''
        lines.append(f"- {name} · {case['id']} ({group}) · {case['status']} · "
                     f"expected {case['expected']}, got {case['actual']}{kind}")
    (output / 'report.json').write_text(json.dumps(dict(environment=environment, results=results),
                                                    indent=2, allow_nan=False) + '\n')
    (output / 'report.md').write_text('\n'.join(lines) + '\n')
    blocking = [f"{name}/{case['id']}" for name, case in failures
                if strict or case['core'] or case['pixels'] is False
                or (results[name]['check_posts'] and case['expected'] is not None)]
    print(f'{len(failures)} outside tolerance, {len(blocking)} fail the selected checks.')
    if blocking:
        print(', '.join(blocking))
    return bool(blocking)
