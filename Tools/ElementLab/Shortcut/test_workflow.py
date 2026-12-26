"""Check local templates without invoking Apple Shortcuts or signing."""
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from urllib.parse import unquote


def build(*flags):
    source = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory() as tmp:
        scripts = Path(tmp) / 'Shortcut'
        scripts.mkdir()
        for name in ('build.py', 'crop.js'):
            (scripts / name).write_bytes((source / name).read_bytes())
        path = subprocess.check_output([sys.executable, scripts / 'build.py', *flags], text=True).strip()
        if '--fast-plus' in flags and Path(path).name != 'fast-plus.shortcut':
            raise AssertionError('Fast Plus must have its own output file')
        if '--fast-plus-v2' in flags and Path(path).name != 'fast-plus-v2.shortcut':
            raise AssertionError('Fast Plus v2 must have its own output file')
        return plistlib.loads(Path(path).read_bytes())['WFWorkflowActions']


class WorkflowTests(unittest.TestCase):
    def test_fast_url(self):
        actions = build('--fast')
        params = {a['WFWorkflowActionIdentifier'].split('actions.')[-1]: a['WFWorkflowActionParameters']
                  for a in actions}
        self.assertEqual(sum(a['WFWorkflowActionIdentifier'].endswith('.base64encode') for a in actions), 1)
        url = params['url']['WFURLActionURL']['Value']
        text = url['string']
        references = {a['WFWorkflowActionParameters']['UUID']: a for a in actions}
        tokens = [references[url['attachmentsByRange']['{%d, 1}' % i]['OutputUUID']]
                  for i, char in enumerate(text) if char == '\ufffc']
        self.assertEqual(tokens[0]['WFWorkflowActionParameters']['WFContentItemPropertyName'], 'Width')
        self.assertEqual(tokens[1]['WFWorkflowActionParameters'], params['base64encode'])
        self.assertTrue(text.startswith('data:text/html;charset=utf-8,'))
        html = unquote(text.split(',', 1)[1])
        self.assertIn('<script>' + Path(__file__).with_name('crop.js').read_text() + '</script>', html)
        self.assertIn('data-width="\ufffc" src="data:image/png;base64,\ufffc"', html)

    def test_fast_plus_only_changes_the_crop_mode(self):
        fast = build('--fast')
        plus = build('--fast-plus')
        self.assertEqual([a['WFWorkflowActionIdentifier'] for a in fast],
                         [a['WFWorkflowActionIdentifier'] for a in plus])

        def markup(actions):
            url = next(a['WFWorkflowActionParameters']['WFURLActionURL'] for a in actions
                       if a['WFWorkflowActionIdentifier'].endswith('.url'))
            return unquote(url['Value']['string'])

        self.assertIn('onload="crop(this)"', markup(fast))
        self.assertEqual(markup(plus), markup(fast).replace('onload="crop(this)"', 'onload="crop(this, true)"'))
        v2 = build('--fast-plus-v2')
        self.assertEqual([a['WFWorkflowActionIdentifier'] for a in v2],
                         [a['WFWorkflowActionIdentifier'] for a in plus])
        self.assertEqual(markup(v2), markup(plus).replace('crop(this, true)', 'crop(this, true, true)'))

    def test_crop_original_and_preview_result(self):
        for flags, columns in [((), 240), (('--fast',), 96), (('--fast-plus',), 96), (('--fast-plus-v2',), 96)]:
            actions = build(*flags)
            def params(suffix):
                return next(a['WFWorkflowActionParameters'] for a in actions
                            if a['WFWorkflowActionIdentifier'].endswith(suffix))
            resize = params('.image.resize')
            self.assertEqual(resize['WFImageResizeWidth'], columns)
            self.assertEqual(resize['WFImage']['Value']['OutputUUID'], params('.getitemfromlist')['UUID'])
            self.assertEqual(params('.image.crop')['WFInput'], resize['WFImage'])
            self.assertEqual(params('.previewdocument')['WFInput']['Value']['OutputUUID'],
                             actions[-2]['WFWorkflowActionParameters']['UUID'])
            self.assertFalse(any(a['WFWorkflowActionIdentifier'].endswith('.previewdocument')
                                 for a in build(*flags, '--batch')))


if __name__ == '__main__':
    unittest.main()
