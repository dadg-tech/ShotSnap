"""Regression checks for scoring. No macOS dependencies."""
import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest

from report import measure, write_report


def score(key, actual, *, plus=False, pixels=None, check_posts=False):
    fixture = dict(id=key, height=1200, previewBytes={'96': 7})
    if not key.startswith('empty'):
        fixture.update(content=[201, 859], post=[201, 910])
    sample = dict(bounds=actual, pixels=pixels, times=list(range(1, 21)))
    return measure([fixture], {key: sample}, plus, 96, check_posts=check_posts)


class ReportTests(unittest.TestCase):
    def test_positive_and_percentiles(self):
        m = score('short-dark', [201, 910], plus=True)
        self.assertEqual((m['p50_ms'], m['p95_ms']), (10.5, 19))
        self.assertEqual(m['median_base64_bytes'], 12)
        self.assertEqual((m['detected'], m['exact'], m['within']), (1, 1, 1))
        self.assertEqual(score('short-dark', [201, 910])['mae_px'], [0, 51])
        self.assertEqual(score('short-dark', [203, 858])['within'], 1)
        self.assertEqual(score('short-dark', [204, 858])['within'], 0)
        self.assertEqual(score('short-dark', None)['detected'], 0)
        with self.assertRaises(ValueError):
            score('short-dark', [1, 1201])

    def test_negative(self):
        self.assertEqual(score('empty-light', None)['false_positives'], 0)
        m = score('empty-light', [201, 910])
        self.assertEqual((m['positive'], m['negative'], m['false_positives']), (0, 1, 1))
        self.assertIsNone(m['mae_px'])

    def test_paragraph_with_matching_rows_is_not_a_post(self):
        fixture = dict(id='long-dark', width=600, height=1200, content=[200, 800])
        sample = dict(times=[1], bounds=[200, 800], columns=[90, 500], kind='paragraph')
        result = measure([fixture], {'long-dark': sample})
        self.assertEqual(result['within'], 0)
        self.assertEqual(result['cases'][0]['status'], 'wrong width')

    def test_check_complete_posts_in_stress_scenes(self):
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            for key in ('indicator-light', 'indicator-dark'):
                previous = score(key, [201, 1102], plus=True)
                results = {'JS Fast Plus': previous}
                self.assertFalse(write_report(Path(folder), {}, results, False))
                for bottom, fails in [(1102, True), (910, False)]:
                    results['JS Fast Plus v2'] = score(key, [201, bottom], plus=True, check_posts=True)
                    self.assertEqual(write_report(Path(folder), {}, results, False), fails)

    def test_exit_policy_and_files(self):
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            out = Path(folder)
            results = {'JS Auto': score('scroll-light', [5, 910])}
            self.assertFalse(write_report(out, {}, results, False))
            self.assertTrue(write_report(out, {}, results, True))
            self.assertIn('scroll-light', (out / 'report.md').read_text())
            self.assertEqual(json.loads((out / 'report.json').read_text())['results'], results)
            self.assertTrue(write_report(out, {}, {'CLI auto': score('scroll-light', None, pixels=False)}, False))
            self.assertTrue(write_report(out, {}, {'Swift': score('short-dark', None)}, False))


if __name__ == '__main__':
    unittest.main()
