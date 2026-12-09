//! Makes src/shell/input_method/zhuyin_table.zig from the pinyin table
//! (see gen_pinyin.zig) and the Unicode Han database (Unihan): each
//! syllable as Zhuyin (Bopomofo) spells it, without tones, and the
//! Traditional Chinese characters read so, most used first: each of the
//! pinyin table's characters as Traditional Chinese writes it
//! (kTraditionalVariant: 发 is 發 and 髮), in its order, those of Big5
//! (kBigFive), Taiwan's characters (台 and 臺, but not 时). A character's
//! Traditional ones are ordered by the school grade they are taught in
//! (kGradeLevel, Hong Kong's): 家 before 傢, 後 before 后. Unihan comes
//! compressed; unpack it first:
//!
//!     bzcat /usr/share/unicode/Unihan_Variants.txt.bz2 > /tmp/Unihan_Variants.txt
//!     bzcat /usr/share/unicode/Unihan_OtherMappings.txt.bz2 > /tmp/Unihan_OtherMappings.txt
//!     bzcat /usr/share/unicode/Unihan_DictionaryLikeData.txt.bz2 > /tmp/Unihan_DictionaryLikeData.txt
//!     zig run tools/gen_zhuyin.zig -- src/shell/input_method/pinyin_table.zig /tmp/Unihan_Variants.txt /tmp/Unihan_OtherMappings.txt /tmp/Unihan_DictionaryLikeData.txt src/shell/input_method/zhuyin_table.zig

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 6) {
        std.debug.print("usage: gen_zhuyin <pinyin_table.zig> <Unihan_Variants.txt> <Unihan_OtherMappings.txt> <Unihan_DictionaryLikeData.txt> <out.zig>\n", .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    const pinyin_text = try cwd.readFileAlloc(init.io, args[1], arena, .limited(4 << 20));
    const variants_text = try cwd.readFileAlloc(init.io, args[2], arena, .limited(64 << 20));
    const mappings_text = try cwd.readFileAlloc(init.io, args[3], arena, .limited(64 << 20));
    const like_text = try cwd.readFileAlloc(init.io, args[4], arena, .limited(64 << 20));

    // Big5's characters.
    var big5: std.AutoHashMapUnmanaged(u21, void) = .empty;
    var lines = std.mem.tokenizeAny(u8, mappings_text, "\r\n");
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "U+")) continue;
        var it = std.mem.splitScalar(u8, line, '\t');
        const cp_text = it.next() orelse continue;
        if (!std.mem.eql(u8, it.next() orelse continue, "kBigFive")) continue;
        try big5.put(arena, std.fmt.parseInt(u21, cp_text[2..], 16) catch continue, {});
    }

    // School grade by character.
    var grades: std.AutoHashMapUnmanaged(u21, u8) = .empty;
    lines = std.mem.tokenizeAny(u8, like_text, "\r\n");
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "U+")) continue;
        var it = std.mem.splitScalar(u8, line, '\t');
        const cp_text = it.next() orelse continue;
        if (!std.mem.eql(u8, it.next() orelse continue, "kGradeLevel")) continue;
        const cp = std.fmt.parseInt(u21, cp_text[2..], 16) catch continue;
        try grades.put(arena, cp, std.fmt.parseInt(u8, it.next() orelse continue, 10) catch 9);
    }

    // Each Simplified character's Traditional ones, the earliest taught
    // first.
    var traditional: std.AutoHashMapUnmanaged(u21, []const u21) = .empty;
    lines = std.mem.tokenizeAny(u8, variants_text, "\r\n");
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "U+")) continue;
        var it = std.mem.splitScalar(u8, line, '\t');
        const cp_text = it.next() orelse continue;
        if (!std.mem.eql(u8, it.next() orelse continue, "kTraditionalVariant")) continue;
        const cp = std.fmt.parseInt(u21, cp_text[2..], 16) catch continue;
        var forms: std.ArrayList(u21) = .empty;
        var values = std.mem.tokenizeScalar(u8, it.next() orelse continue, ' ');
        while (values.next()) |v| try forms.append(arena, std.fmt.parseInt(u21, v[2..], 16) catch continue);
        const Grades = @TypeOf(grades);
        std.sort.insertion(u21, forms.items, &grades, struct {
            fn lessThan(g: *const Grades, a: u21, b: u21) bool {
                return (g.get(a) orelse 9) < (g.get(b) orelse 9);
            }
        }.lessThan);
        try traditional.put(arena, cp, forms.items);
    }

    // The pinyin table's rows: `    .{ "nan", "难男南…" },`.
    const Row = struct { zhuyin: []const u8, chars: std.ArrayList(u21) };
    var rows: std.ArrayList(Row) = .empty;
    var skipped: usize = 0;
    lines = std.mem.tokenizeAny(u8, pinyin_text, "\n");
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "    .{ \"")) continue;
        var parts = std.mem.splitScalar(u8, line, '"');
        _ = parts.next();
        const syllable = parts.next() orelse continue;
        _ = parts.next();
        const chars = parts.next() orelse continue;
        const zhuyin = try spell(arena, syllable) orelse {
            skipped += 1;
            continue;
        };
        // Syllables spelt alike ("lve" and "lue") are one.
        const row = for (rows.items) |*r| {
            if (std.mem.eql(u8, r.zhuyin, zhuyin)) break r;
        } else blk: {
            try rows.append(arena, .{ .zhuyin = zhuyin, .chars = .empty });
            break :blk &rows.items[rows.items.len - 1];
        };
        var it = (try std.unicode.Utf8View.init(chars)).iterator();
        while (it.nextCodepoint()) |c| {
            const forms = traditional.get(c) orelse &[_]u21{c};
            for (forms) |f| {
                if (!big5.contains(f) or std.mem.indexOfScalar(u21, row.chars.items, f) != null) continue;
                try row.chars.append(arena, f);
            }
        }
    }
    std.mem.sort(Row, rows.items, {}, struct {
        fn lessThan(_: void, a: Row, b: Row) bool {
            return std.mem.order(u8, a.zhuyin, b.zhuyin) == .lt;
        }
    }.lessThan);

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena,
        \\//! Made by tools/gen_zhuyin.zig from the pinyin table and the Unicode
        \\//! Han database: each syllable as Zhuyin (Bopomofo) spells it, without
        \\//! tones, and the Traditional Chinese characters read so, most used
        \\//! first. Sorted by syllable.
        \\
        \\pub const syllables = [_]struct { []const u8, []const u8 }{
        \\
    );
    var n_chars: usize = 0;
    for (rows.items) |r| {
        try out.print(arena, "    .{{ \"{s}\", \"", .{r.zhuyin});
        for (r.chars.items) |c| {
            var buf: [4]u8 = undefined;
            try out.appendSlice(arena, buf[0..try std.unicode.utf8Encode(c, &buf)]);
        }
        try out.appendSlice(arena, "\" },\n");
        n_chars += r.chars.items.len;
    }
    try out.appendSlice(arena, "};\n");
    const file = try cwd.createFile(init.io, args[5], .{});
    defer file.close(init.io);
    try file.writeStreamingAll(init.io, out.items);
    std.debug.print("{d} syllables, {d} readings ({d} pinyin syllables without a spelling)\n", .{ rows.items.len, n_chars, skipped });
}

/// A pinyin syllable (without tones, ü as v) as Zhuyin spells it: "zhong"
/// is "ㄓㄨㄥ", "ju" "ㄐㄩ", "shi" "ㄕ". Null for those it has no letters
/// for (the interjections "hm" and "ng").
fn spell(a: std.mem.Allocator, syllable: []const u8) !?[]const u8 {
    // Without an initial, y and w are i, u and v (ü).
    var s = syllable;
    if (std.mem.startsWith(u8, s, "yu")) {
        s = try std.mem.concat(a, u8, &.{ "v", s[2..] });
    } else if (std.mem.startsWith(u8, s, "yi") or std.mem.startsWith(u8, s, "wu")) {
        s = s[1..];
    } else if (s.len > 0 and s[0] == 'y') {
        s = try std.mem.concat(a, u8, &.{ "i", s[1..] });
    } else if (s.len > 0 and s[0] == 'w') {
        s = try std.mem.concat(a, u8, &.{ "u", s[1..] });
    }
    const initials = [_]struct { []const u8, []const u8 }{
        .{ "zh", "ㄓ" }, .{ "ch", "ㄔ" }, .{ "sh", "ㄕ" }, .{ "b", "ㄅ" }, .{ "p", "ㄆ" },
        .{ "m", "ㄇ" },  .{ "f", "ㄈ" },  .{ "d", "ㄉ" },  .{ "t", "ㄊ" }, .{ "n", "ㄋ" },
        .{ "l", "ㄌ" },  .{ "g", "ㄍ" },  .{ "k", "ㄎ" },  .{ "h", "ㄏ" }, .{ "j", "ㄐ" },
        .{ "q", "ㄑ" },  .{ "x", "ㄒ" },  .{ "r", "ㄖ" },  .{ "z", "ㄗ" }, .{ "c", "ㄘ" },
        .{ "s", "ㄙ" },
    };
    var initial: []const u8 = "";
    var final = s;
    for (initials) |i| if (std.mem.startsWith(u8, s, i[0])) {
        initial = i[1];
        final = s[i[0].len..];
        break;
    };
    // After j, q and x, u is ü; after zh, ch, sh, r, z, c and s, i is none.
    if (std.mem.eql(u8, initial, "ㄐ") or std.mem.eql(u8, initial, "ㄑ") or std.mem.eql(u8, initial, "ㄒ")) {
        if (final.len > 0 and final[0] == 'u') final = try std.mem.concat(a, u8, &.{ "v", final[1..] });
    }
    const buzzing = [_][]const u8{ "ㄓ", "ㄔ", "ㄕ", "ㄖ", "ㄗ", "ㄘ", "ㄙ" };
    for (buzzing) |b| if (std.mem.eql(u8, initial, b) and std.mem.eql(u8, final, "i")) {
        final = "";
    };
    const finals = [_]struct { []const u8, []const u8 }{
        .{ "", "" },          .{ "a", "ㄚ" },      .{ "o", "ㄛ" },      .{ "e", "ㄜ" },
        .{ "ai", "ㄞ" },      .{ "ei", "ㄟ" },     .{ "ao", "ㄠ" },     .{ "ou", "ㄡ" },
        .{ "an", "ㄢ" },      .{ "en", "ㄣ" },     .{ "ang", "ㄤ" },    .{ "eng", "ㄥ" },
        .{ "er", "ㄦ" },      .{ "ong", "ㄨㄥ" },  .{ "i", "ㄧ" },      .{ "ia", "ㄧㄚ" },
        .{ "ie", "ㄧㄝ" },    .{ "iao", "ㄧㄠ" },  .{ "iu", "ㄧㄡ" },   .{ "iou", "ㄧㄡ" },
        .{ "ian", "ㄧㄢ" },   .{ "in", "ㄧㄣ" },   .{ "iang", "ㄧㄤ" }, .{ "ing", "ㄧㄥ" },
        .{ "iong", "ㄩㄥ" },  .{ "io", "ㄧㄛ" },   .{ "u", "ㄨ" },      .{ "ua", "ㄨㄚ" },
        .{ "uo", "ㄨㄛ" },    .{ "uai", "ㄨㄞ" },  .{ "ui", "ㄨㄟ" },   .{ "uei", "ㄨㄟ" },
        .{ "uan", "ㄨㄢ" },   .{ "un", "ㄨㄣ" },   .{ "uen", "ㄨㄣ" },  .{ "uang", "ㄨㄤ" },
        .{ "ueng", "ㄨㄥ" },  .{ "v", "ㄩ" },      .{ "ve", "ㄩㄝ" },   .{ "ue", "ㄩㄝ" },
        .{ "van", "ㄩㄢ" },   .{ "vn", "ㄩㄣ" },
    };
    for (finals) |f| if (std.mem.eql(u8, final, f[0])) {
        const both = try std.mem.concat(a, u8, &.{ initial, f[1] });
        return if (both.len == 0) null else both;
    };
    return null;
}
