"""Noto Sans CJK KR (Regular) as a TrueType font of Hangul alone, for kete
(which reads TrueType outlines, not CFF): Hangul syllables, jamo and
compatibility jamo, and the CJK symbols and punctuation Korean uses; each
outline converted to quadratic curves (fontTools' cu2qu)."""
import sys
from fontTools.ttLib import TTFont, newTable
from fontTools.ttLib.ttCollection import TTCollection
from fontTools import subset
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.ttGlyphPen import TTGlyphPen

src, out = sys.argv[1], sys.argv[2]
font = TTCollection(src).fonts[1]  # Noto Sans CJK KR
assert font['name'].getDebugName(4) == 'Noto Sans CJK KR'

wanted = set(range(0xAC00, 0xD7A4)) | set(range(0x1100, 0x1200)) | set(range(0x3130, 0x3190)) \
    | set(range(0x3000, 0x3040)) | set(range(0xFF01, 0xFF5F))
opts = subset.Options()
opts.layout_features = ['*']
opts.name_IDs = ['*']
opts.notdef_outline = True
opts.hinting = False
s = subset.Subsetter(opts)
s.populate(unicodes=wanted & set(font.getBestCmap()))
s.subset(font)

# CFF to glyf: each glyph drawn through cu2qu into a TrueType glyph.
order = font.getGlyphOrder()
gs = font.getGlyphSet()
glyf = newTable('glyf')
glyf.glyphOrder = order
glyf.glyphs = {}
for name in order:
    pen = TTGlyphPen(gs)
    gs[name].draw(Cu2QuPen(pen, max_err=1.0, reverse_direction=True))
    glyf.glyphs[name] = pen.glyph()
font['glyf'] = glyf
font['loca'] = newTable('loca')
del font['CFF ']
if 'VORG' in font: del font['VORG']
maxp = font['maxp']
maxp.tableVersion = 0x00010000
for attr in ('maxZones', 'maxTwilightPoints', 'maxStorage', 'maxFunctionDefs', 'maxInstructionDefs',
             'maxStackElements', 'maxSizeOfInstructions', 'maxComponentElements', 'maxComponentDepth',
             'maxPoints', 'maxContours', 'maxCompositePoints', 'maxCompositeContours'):
    setattr(maxp, attr, 0)
maxp.maxZones = 1
font['head'].indexToLocFormat = 1
font['head'].glyphDataFormat = 0
font['post'].formatType = 3.0
font.sfntVersion = '\x00\x01\x00\x00'
font.save(out)
print(len(order), 'glyphs')
