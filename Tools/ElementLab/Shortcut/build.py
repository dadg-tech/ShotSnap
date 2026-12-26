"""Build only the local Shortcuts template. No image, path or personal data is included."""
from pathlib import Path
from uuid import uuid4
from urllib.parse import quote
import argparse
import plistlib

root = Path(__file__).resolve().parent
dest = root.parent / ".build" / "Shortcuts"
dest.mkdir(parents=True, exist_ok=True)
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--batch', action='store_true', help='Return the image without opening Quick Look')
variant = parser.add_mutually_exclusive_group()
variant.add_argument('--fast', action='store_true', help='Build the separate Fast variant')
variant.add_argument('--fast-plus', action='store_true', help='Build Fast Plus with the reaction row')
variant.add_argument('--fast-plus-v2', action='store_true', help='Build the separate Fast Plus v2 with overlay recovery')
options = parser.parse_args()
fast = options.fast or options.fast_plus or options.fast_plus_v2
actions = []


def action(name, **params):
    ident = str(uuid4()).upper()
    actions.append(dict(WFWorkflowActionIdentifier='is.workflow.actions.' + name,
                        WFWorkflowActionParameters=dict(UUID=ident, **params)))
    return dict(Type='ActionOutput', OutputUUID=ident)


def token(value):
    return dict(WFSerializationType='WFTextTokenAttachment', Value=value)


def template(*parts):
    text = ''
    attachments = {}
    for part in parts:
        if isinstance(part, str):
            text += part
        else:
            offset = len(text.encode('utf-16-le')) // 2
            attachments['{%d, 1}' % offset] = part
            text += '\ufffc'
    return dict(WFSerializationType='WFTextTokenString',
                Value=dict(string=text, attachmentsByRange=attachments))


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
small = action('image.resize', WFImage=token(original), WFImageResizeWidth=96 if fast else 240,
               WFImageResizeHeight=token(height))
encoded = encode(small)
script = (root / 'crop.js').read_text()
onload = 'crop(this, true)' if options.fast_plus else 'crop(this)'
if options.fast_plus_v2:
    onload = 'crop(this, true, true)'
markup = f"""<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy"
content="default-src 'none'; img-src data:; script-src 'unsafe-inline'">
<body><script>{script}</script><img hidden onload="{onload}" data-width=""" + '"'
middle = '" src="data:image/png;base64,'
suffix = '">'
if fast:
    # Only two runtime values: decimal width and unwrapped Base64. Both are
    # safe in a data URI. Percent-encode the constant pieces once at build time.
    content = template('data:text/html;charset=utf-8,' + quote(markup, safe=''), width,
                       quote(middle, safe=''), encoded, quote(suffix, safe=''))
    uri = action('url', WFURLActionURL=content)
else:
    content = template(markup, width, middle, encoded, suffix)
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
result = output if fast else action('detect.images', WFInput=token(output))
if not options.batch:
    action('previewdocument', WFInput=token(result))

if options.fast_plus_v2:
    filename, color = 'fast-plus-v2.shortcut', 4251333119
elif options.fast_plus:
    filename, color = 'fast-plus.shortcut', 431817727
elif options.fast:
    filename, color = 'fast.shortcut', 946986751
else:
    filename, color = 'template.shortcut', 463140863

workflow = dict(WFWorkflowActions=actions, WFWorkflowTypes=['ActionExtension'],
                WFWorkflowInputContentItemClasses=['WFImageContentItem'],
                WFWorkflowOutputContentItemClasses=['WFImageContentItem'] if options.batch else [],
                WFWorkflowIcon=dict(WFWorkflowIconGlyphNumber=59724, WFWorkflowIconStartColor=color),
                WFWorkflowMinimumClientVersion=900, WFWorkflowMinimumClientVersionString='900')
source_file = dest / filename
source_file.write_bytes(plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY))
print(source_file)
