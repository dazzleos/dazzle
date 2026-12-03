//! Makes the font Dazzle keeps for Chinese and Japanese: Droid Sans
//! Fallback cut down to the characters Dazzle's own text has (its Chinese
//! and Japanese words, and the languages' names), so they show on every
//! computer. All of them come with the Chinese and Japanese language packs.
//!
//!     subset_font <font.ttf> <out.ttf> <source.zig>...
//!
//! It keeps the font's Han, kana and full-width characters the sources
//! have (the others are other fonts').

const std = @import("std");
const font = @import("font");
const subset = @import("ttf_subset.zig").subset;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 4) {
        std.debug.print("usage: subset_font <font.ttf> <out.ttf> <source.zig>...\n", .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    const data = try cwd.readFileAlloc(init.io, args[1], arena, .limited(32 << 20));
    const f = try font.Font.init(data);

    var seen: std.AutoArrayHashMapUnmanaged(u21, void) = .empty;
    for (args[3..]) |path| {
        const text = try cwd.readFileAlloc(init.io, path, arena, .limited(16 << 20));
        var it = (try std.unicode.Utf8View.init(text)).iterator();
        while (it.nextCodepoint()) |c| {
            if (cjk(c) and f.glyphIndex(c) != 0) try seen.put(arena, c, {});
        }
    }
    const out = try subset(arena, data, seen.keys());
    const ttf = try cwd.createFile(init.io, args[2], .{});
    defer ttf.close(init.io);
    try ttf.writeStreamingAll(init.io, out);
}

/// Whether `c` is Chinese's or Japanese's: CJK punctuation, kana, Han
/// characters, or full-width forms.
fn cjk(c: u21) bool {
    return switch (c) {
        0x2e80...0x9fff, 0xf900...0xfaff, 0xfe30...0xfe4f, 0xff00...0xffef, 0x20000...0x2ffff => true,
        else => false,
    };
}
