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

/// A font every computer has only part of: cut down to the characters of
/// Dazzle's own text (`part`, in /os/fonts, made at build by
/// tools/subset_font.zig from `sources`), the whole of it (`whole`) coming
/// with language packs (the first of `packs` installed is used, before the
/// fonts in /os/fonts).
pub const PartFont = struct {
    whole: []const u8,
    part: []const u8,
    licence: []const u8,
    packs: []const []const u8,
    sources: []const []const u8,
};

pub const part_fonts = [_]PartFont{
    // Chinese and Japanese.
    .{
        .whole = "DroidSansFallbackFull.ttf",
        .part = "DroidSansFallbackDazzle.ttf",
        .licence = "DroidSansFallback-LICENSE.txt",
        .packs = &.{ "zh", "ja" },
        .sources = &.{ "src/locale/chinese.zig", "src/locale/chinese_traditional.zig", "src/locale/japanese.zig", "src/locale/locale.zig" },
    },
    // Korean: Noto Sans CJK KR's Hangul, as TrueType (see
    // tools/make_korean_font.py).
    .{
        .whole = "NotoSansKR-Hangul.ttf",
        .part = "NotoSansKRDazzle.ttf",
        .licence = "NotoSansKR-Hangul-LICENSE.txt",
        .packs = &.{"ko"},
        .sources = &.{ "src/locale/korean.zig", "src/locale/locale.zig" },
    },
};

/// The fonts in /os/fonts that text falls back to after the emoji font,
/// in order, for scripts Fira Sans lacks: Chinese and Japanese, Korean,
/// Arabic, India's, and Thai.
pub const fallback_font_files = [_][]const u8{
    part_fonts[0].part,
    part_fonts[1].part,
    "NotoSansArabic-Regular.ttf",
    "NotoSansDevanagari-Regular.ttf",
    "NotoSansBengali-Regular.ttf",
    "NotoSansGurmukhi-Regular.ttf",
    "NotoSansGujarati-Regular.ttf",
    "NotoSansTelugu-Regular.ttf",
    "NotoSansTamil-Regular.ttf",
    "NotoSansKannada-Regular.ttf",
    "NotoSansMalayalam-Regular.ttf",
    "NotoSansOriya-Regular.ttf",
    "NotoSansThai-Regular.ttf",
};

/// The fallback fonts' licences, beside them.
pub const fallback_licence_files = [_][]const u8{
    "DroidSansFallback-LICENSE.txt",
    "NotoSansKR-Hangul-LICENSE.txt",
    "NotoSansArabic-LICENSE.txt",
    "NotoSansDevanagari-LICENSE.txt",
    "NotoSansBengali-LICENSE.txt",
    "NotoSansGurmukhi-LICENSE.txt",
    "NotoSansGujarati-LICENSE.txt",
    "NotoSansTelugu-LICENSE.txt",
    "NotoSansTamil-LICENSE.txt",
    "NotoSansKannada-LICENSE.txt",
    "NotoSansMalayalam-LICENSE.txt",
    "NotoSansOriya-LICENSE.txt",
    "NotoSansThai-LICENSE.txt",
};

test {
    _ = opentype;
    _ = raster;
    _ = text;
}
