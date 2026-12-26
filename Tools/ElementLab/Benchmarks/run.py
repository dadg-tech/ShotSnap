"""Generate synthetic feeds and benchmark local detectors and optional batch shortcuts."""
import argparse
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import time

from report import measure, write_report

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
WIDTHS = [240, 192, 144, 120, 96, 80, 64, 48]
PLUS = {'plus': 'Fast Plus', 'plus-v2': 'Fast Plus v2'}


def build():
    env = dict(os.environ)
    xcode = '/Applications/Xcode.app/Contents/Developer'
    if Path(xcode).is_dir():
        env.setdefault('DEVELOPER_DIR', xcode)
    command = ['swift', 'build', '-c', 'release']
    subprocess.run(command + ['--product', 'FeedBench'], cwd=ROOT, env=env, check=True)
    path = subprocess.check_output(command + ['--show-bin-path'], cwd=ROOT, env=env, text=True)
    return Path(path.strip()) / 'FeedBench'


def batch_sample(binary, name, source, destination, height):
    start = time.perf_counter_ns()
    subprocess.run(['shortcuts', 'run', name, '--input-path', source,
                    '--output-path', destination, '--output-type', 'public.png'],
                   check=True, timeout=120)
    duration = (time.perf_counter_ns() - start) / 1e6
    # Decode and compare outside the timed section.
    bounds = json.loads(subprocess.check_output([binary, 'locate', source, destination]))
    return duration, None if bounds == [0, height] else bounds, bounds is not None


def shortcuts(binary, variants, fixtures, output, runs):
    # Warm up once per shortcut, then alternate which one runs first.
    results = {variant: {} for variant, _ in variants}
    for variant, name in variants:
        folder = output / variant
        folder.mkdir()
        first = fixtures[0]
        batch_sample(binary, name, output / (first['id'] + '.png'), folder / 'warmup.png', first['height'])
    for index, case in enumerate(fixtures):
        key = case['id']
        for i in range(runs):
            for variant, name in (variants[::-1] if (i + index) % 2 else variants):
                dest = output / variant / f'{key}-{i}.png'
                ms, bounds, pixels = batch_sample(binary, name, output / (key + '.png'), dest, case['height'])
                sample = results[variant].setdefault(key, dict(times=[], bounds=bounds, pixels=pixels))
                if (bounds, pixels) != (sample['bounds'], sample['pixels']):
                    raise ValueError(f'Unstable output for {variant} on {key}')
                sample['times'].append(ms)
                print(f'{variant} {key} {ms:.1f} ms', flush=True)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--iterations', type=int, default=5, help='timed calls per detector and image')
    parser.add_argument('--ocr', action='store_true', help='include Vision in the Swift measurement')
    parser.add_argument('--shortcut', nargs=2, metavar=('MODE', 'NAME'), action='append', default=[],
                        help='installed --batch workflow, MODE is auto, fast, plus or plus-v2')
    parser.add_argument('--runs', type=int, default=1, help='timed calls per batch shortcut and image')
    parser.add_argument('--only', nargs='+', help='limit the measured cases, e.g. photo-light empty-dark')
    parser.add_argument('--check', action='store_true', help='check core cases and every complete post in Fast Plus v2')
    parser.add_argument('--strict', action='store_true', help='also enforce difficult cases')
    parser.add_argument('--skip-build', action='store_true', help='use the existing release FeedBench')
    args = parser.parse_args()
    if min(args.iterations, args.runs) <= 0:
        parser.error('Iteration counts must be positive')
    modes = [mode for mode, _ in args.shortcut]
    if set(modes) - {'auto', 'fast', *PLUS} or len(modes) != len(set(modes)):
        parser.error('Choose each of auto, fast, plus and plus-v2 at most once')
    node = subprocess.check_output(['node', '-v'], text=True).strip()
    binary = ROOT / '.build/release/FeedBench' if args.skip_build else build()
    directory = ROOT / '.build/benchmarks'
    directory.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix=time.strftime('%Y%m%d-%H%M%S-'), dir=directory))
    print('Results:', output, flush=True)
    manifest = output / 'fixtures.json'
    with tempfile.TemporaryDirectory(dir=output) as scratch:
        subprocess.run([binary, 'prepare', output, scratch, ','.join(map(str, WIDTHS)),
                        str(args.iterations), 'ocr' if args.ocr else 'pixels'], check=True)
        fixtures = json.loads(manifest.read_text())
        if args.only:
            missing = set(args.only) - {f['id'] for f in fixtures}
            if missing:
                parser.error('Unknown case(s): ' + ', '.join(sorted(missing)))
            fixtures = [f for f in fixtures if f['id'] in args.only]
            manifest.write_text(json.dumps(fixtures, indent=2))
        js = json.loads(subprocess.check_output(['node', HERE / 'benchmark.js', manifest,
                                                scratch, str(args.iterations)]))

    results = {}
    for key in [*map(str, WIDTHS), *PLUS]:
        label = {'240': 'Auto', '96': 'Fast', **PLUS}.get(key, key)
        samples = {f['id']: js[f['id']][key] for f in fixtures}
        results['JS ' + label] = measure(fixtures, samples, key in PLUS, 96 if key in PLUS else int(key),
                                         check_posts=key == 'plus-v2')
    swift = {f['id']: dict(times=f['swiftMS'], bounds=f.get('detected'),
                           columns=f['swiftColumns'], kind=f['swiftKind']) for f in fixtures}
    results['Swift + Vision' if args.ocr else 'Swift'] = measure(fixtures, swift)
    if args.shortcut:
        native = shortcuts(binary, args.shortcut, fixtures, output, args.runs)
        for mode, samples in native.items():
            results['CLI ' + mode] = measure(fixtures, samples, mode in PLUS, check_posts=mode == 'plus-v2')
    environment = dict(macOS=platform.mac_ver()[0], architecture=platform.machine(), node=node,
                       iterations=args.iterations, runs=args.runs if args.shortcut else 0)
    failed = write_report(output, environment, results, args.strict)
    return int((args.check or args.strict) and failed)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f'Benchmark failed: {error}')
