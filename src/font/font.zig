//! Dazzle's font renderer: OpenType fonts with TrueType outlines,
//! rasterized with exact-area anti-aliasing and laid out with kerning.
//!
//! * `opentype`: parsing the font (character map, metrics, outlines, GPOS
//!   kerning)
//! * `raster`: rasterizing outlines into coverage masks
//! * `text`: the glyph cache, layout, and drawing into 32-bit pixels
//!
//! Dazzle's apps use Fira Sans (SIL Open Font License); each app carries
//! its own copy, next to its executable.
//!
//!     const f = try font.Font.init(data);
//!     var cache = font.GlyphCache.init(gpa);
//!     _ = try font.draw(canvas, &cache, .{ .font = &f, .size = 32 }, x, baseline, "Hello");

pub const opentype = @import("opentype.zig");
pub const raster = @import("raster.zig");
pub const text = @import("text.zig");

pub const Font = opentype.Font;
pub const Canvas = text.Canvas;
pub const GlyphCache = text.GlyphCache;
pub const Style = text.Style;
pub const Layout = text.Layout;
pub const Run = text.Run;
pub const RunCache = text.RunCache;
pub const Bitmap = text.Bitmap;
pub const GlyphBounds = text.GlyphBounds;
pub const glyphBounds = text.glyphBounds;
pub const rasterizeGlyphWith = text.rasterizeGlyphWith;
pub const rasterizeGlyph = text.rasterizeGlyph;
pub const draw = text.draw;
pub const measure = text.measure;

/// The file name Fira Sans is under (in /os/fonts, see `sys.fontFile`).
pub const default_font_file = "FiraSans-Regular.ttf";

/// The system colour emoji font in /os/fonts.
pub const emoji_font_file = "TwemojiMozilla.ttf";

/// The font for Chinese and Japanese that every computer has: Droid Sans
/// Fallback cut down to the characters of Dazzle's own text (made by
/// tools/subset_font.zig). The whole of it comes with their language packs.
pub const cjk_font_file = "DroidSansFallbackDazzle.ttf";

/// The whole of Droid Sans Fallback, in these language packs (the first of
/// them installed is used, before the fonts in /os/fonts).
pub const cjk_pack_font_file = "DroidSansFallbackFull.ttf";
pub const cjk_packs = [_][]const u8{ "zh", "ja" };

/// The fonts in /os/fonts that text falls back to after the emoji font,
/// in order, for scripts Fira Sans lacks: Chinese and Japanese, Arabic, and
/// India's.
pub const fallback_font_files = [_][]const u8{
    cjk_font_file,
    "NotoSansArabic-Regular.ttf",
    "NotoSansDevanagari-Regular.ttf",
    "NotoSansBengali-Regular.ttf",
    "NotoSansGurmukhi-Regular.ttf",
    "NotoSansGujarati-Regular.ttf",
    "NotoSansTelugu-Regular.ttf",
    "NotoSansTamil-Regular.ttf",
};

/// The fallback fonts' licences, beside them.
pub const fallback_licence_files = [_][]const u8{
    "DroidSansFallback-LICENSE.txt",
    "NotoSansArabic-LICENSE.txt",
    "NotoSansDevanagari-LICENSE.txt",
    "NotoSansBengali-LICENSE.txt",
    "NotoSansGurmukhi-LICENSE.txt",
    "NotoSansGujarati-LICENSE.txt",
    "NotoSansTelugu-LICENSE.txt",
    "NotoSansTamil-LICENSE.txt",
};

test {
    _ = opentype;
    _ = raster;
    _ = text;
}
