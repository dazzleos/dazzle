//! Makes Dazzle's icon font: the Material Icons font cut down to the icons
//! Dazzle uses (`Icon`, in src/icons/names.zig), as Flutter leaves out the
//! icons an app does not use. The full font has over 2000 (350 KB); a
//! few dozen are a few kilobytes.
//!
//!     subset_icons <font.ttf> <font.codepoints> <out.ttf> <out.zig>
//!
//! The codepoints file names each icon's codepoint ("folder e2c7"); an
//! icon it does not name is an error. out.zig lists the codepoints, in the
//! order of `Icon`. out.ttf has the icons' glyphs (and those they are made
//! of), with the tables Dazzle's font reader needs: TrueType outlines,
//! metrics and a character map. The ligatures that let the full font
//! draw "folder" as the icon are left out: icons are drawn by codepoint.

const std = @import("std");
const Icon = @import("icon_names").Icon;
const subset = @import("ttf_subset.zig").subset;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 5) {
        std.debug.print("usage: subset_icons <font.ttf> <font.codepoints> <out.ttf> <out.zig>\n", .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    const data = try cwd.readFileAlloc(init.io, args[1], arena, .limited(16 << 20));
    const names = try cwd.readFileAlloc(init.io, args[2], arena, .limited(1 << 20));

    const field_names = @typeInfo(Icon).@"enum".field_names;
    var codepoints: [field_names.len]u21 = undefined;
    inline for (field_names, &codepoints) |name, *cp| {
        cp.* = lookup(names, name) orelse {
            std.debug.print("subset_icons: no icon called \"{s}\" in {s}\n", .{ name, args[2] });
            std.process.exit(1);
        };
    }

    const out = try subset(arena, data, &codepoints);
    const ttf = try cwd.createFile(init.io, args[3], .{});
    defer ttf.close(init.io);
    try ttf.writeStreamingAll(init.io, out);

    var zig: std.ArrayList(u8) = .empty;
    try zig.appendSlice(arena, "//! Made by tools/subset_icons.zig: each icon's codepoint, in the order of `Icon`.\n\npub const codepoints = [_]u21{\n");
    for (codepoints) |cp| try zig.print(arena, "    0x{x},\n", .{cp});
    try zig.appendSlice(arena, "};\n");
    const z = try cwd.createFile(init.io, args[4], .{});
    defer z.close(init.io);
    try z.writeStreamingAll(init.io, zig.items);
}

/// The codepoint the codepoints file gives `name`.
fn lookup(names: []const u8, name: []const u8) ?u21 {
    var lines = std.mem.tokenizeScalar(u8, names, '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        if (!std.mem.eql(u8, f.next() orelse continue, name)) continue;
        return std.fmt.parseInt(u21, f.next() orelse return null, 16) catch null;
    }
    return null;
}
