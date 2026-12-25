"""Build only the local Shortcuts template. No image, path or personal data is included."""
from pathlib import Path
from uuid import uuid4
import argparse
import plistlib

root = Path(__file__).resolve().parent
dest = root.parent / ".build" / "Shortcuts"
dest.mkdir(parents=True, exist_ok=True)
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--batch', action='store_true', help='Return the image without opening Quick Look')
options = parser.parse_args()
actions = []


def action(name, **params):
    ident = str(uuid4()).upper()
    actions.append(dict(WFWorkflowActionIdentifier='is.workflow.actions.' + name,
                        WFWorkflowActionParameters=dict(UUID=ident, **params)))
    return dict(Type='ActionOutput', OutputUUID=ident)


def token(value):
    return dict(WFSerializationType='WFTextTokenAttachment', Value=value)


def template(prefix, attachment, suffix=''):
    offset = len(prefix.encode('utf-16-le')) // 2
    return dict(WFSerializationType='WFTextTokenString', Value=dict(
        string=prefix + '\ufffc' + suffix, attachmentsByRange={'{%d, 1}' % offset: attachment}))


def encode(source):
    return action('base64encode', WFInput=token(source), WFEncodeMode='Encode', WFBase64LineBreakMode='None')


def branch(variable, *, separator=None):
    group = str(uuid4()).upper()
    comparison = dict(WFCondition=100)  # Has any value
    if separator is not None:
        comparison = dict(WFCondition=99, WFConditionalActionString=dict(  # Contains
            WFSerializationType='WFTextTokenString', Value=dict(string=separator, attachmentsByRange={})))
    action('conditional', GroupingIdentifier=group, WFControlFlowMode=0, **comparison,
           WFInput=dict(Type='Variable', Variable=token(variable)))
    return group


def otherwise(group):
    action('conditional', GroupingIdentifier=group, WFControlFlowMode=1)


def end(group):
    return action('conditional', GroupingIdentifier=group, WFControlFlowMode=2)


incoming = dict(Type='ExtensionInput')
source = branch(incoming)
action('detect.images', WFInput=token(incoming))
otherwise(source)
action('takescreenshot', WFTakeScreenshotCaptureMainDisplayOnly=True)
image = end(source)
original = action('getitemfromlist', WFInput=token(image), WFItemSpecifier='First Item')
width = action('properties.images', WFInput=token(original), WFContentItemPropertyName='Width')
height = action('properties.images', WFInput=token(original), WFContentItemPropertyName='Height')
# Compress columns only. A one-pixel horizontal rule must remain one row high.
small = action('image.resize', WFImage=token(original), WFImageResizeWidth=240,
               WFImageResizeHeight=token(height))
encoded = encode(small)
script = (root / 'crop.js').read_text()
markup = f"""<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy"
content="default-src 'none'; img-src data:; script-src 'unsafe-inline'">
<body><script>{script}</script><img hidden onload="crop(this)" data-width=""" + '"'
content = template(markup, width, '" src="data:image/png;base64,')
text = content['Value']
offset = len(text['string'].encode('utf-16-le')) // 2
text['attachmentsByRange']['{%d, 1}' % offset] = encoded
text['string'] += '\ufffc">'
html = action('gettext', WFTextActionText=content)
uri = action('url', WFURLActionURL=template('data:text/html;base64,', encode(html)))
# Interpret the local data URI as rich text, not as a network request.
uri['Aggrandizements'] = [dict(Type='WFCoercionVariableAggrandizement',
                               CoercionItemClass='WFRichTextContentItem')]
value = action('detect.text', WFInput=token(uri))
# An HTML render without a match can leave an invisible attachment character.
found = branch(value, separator='|')
parts = action('text.split', text=token(value), WFTextSeparator='Custom', WFTextCustomSeparator='|')
top = action('getitemfromlist', WFInput=token(parts), WFItemSpecifier='First Item')
size = action('getitemfromlist', WFInput=token(parts), WFItemSpecifier='Last Item')
action('image.crop', WFInput=token(original), WFImageCropPosition='Custom', WFImageCropX='0',
       WFImageCropY=token(top), WFImageCropWidth=token(width), WFImageCropHeight=token(size))
otherwise(found)
action('detect.images', WFInput=token(original))
output = end(found)
result = action('detect.images', WFInput=token(output))
if not options.batch:
    action('previewdocument', WFInput=token(result))

workflow = dict(WFWorkflowActions=actions, WFWorkflowTypes=['ActionExtension'],
                WFWorkflowInputContentItemClasses=['WFImageContentItem'],
                WFWorkflowOutputContentItemClasses=['WFImageContentItem'] if options.batch else [],
                WFWorkflowIcon=dict(WFWorkflowIconGlyphNumber=59724, WFWorkflowIconStartColor=463140863),
                WFWorkflowMinimumClientVersion=900, WFWorkflowMinimumClientVersionString='900')
source_file = dest / 'template.shortcut'
source_file.write_bytes(plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY))
print(source_file)
