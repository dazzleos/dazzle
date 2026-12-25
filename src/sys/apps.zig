//! Apps and the kinds of files they open. An app (in /data/apps/<name>/)
//! says which it opens in <name>.handles: MIME types, one a line
//! ("text/plain"). It is started with the file's path as its argument.
//! Files tells what kind a file is (`mimeOf`), asks which app opens that
//! kind (`handler`), offers what it can do with it only if one does, and
//! starts it (`launch`).

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

/// The MIME type of plain text.
pub const text_plain = "text/plain";

/// The kind of a file: by what it holds, where that says plainly what it
/// is (`head`, its first bytes), and otherwise by the end of its name.
/// Null for a file of a kind no app is asked about.
pub fn mimeOf(name: []const u8, head: []const u8) ?[]const u8 {
    if (byContents(head)) |mime| return mime;
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    const ext = name[dot + 1 ..];
    for (by_extension) |pair| {
        if (std.ascii.eqlIgnoreCase(ext, pair[0])) return pair[1];
    }
    return null;
}

/// What a file says it is in its first bytes.
fn byContents(head: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, head, "MThd")) return "audio/midi";
    if (std.mem.startsWith(u8, head, "\x89PNG\r\n\x1a\n")) return "image/png";
    if (std.mem.startsWith(u8, head, "\xff\xd8\xff")) return "image/jpeg";
    if (std.mem.startsWith(u8, head, "GIF87a") or std.mem.startsWith(u8, head, "GIF89a")) return "image/gif";
    if (std.mem.startsWith(u8, head, "%PDF-")) return "application/pdf";
    if (std.mem.startsWith(u8, head, "OggS")) return "audio/ogg";
    if (std.mem.startsWith(u8, head, "ID3") or std.mem.startsWith(u8, head, "\xff\xfb")) return "audio/mpeg";
    if (head.len >= 12 and std.mem.startsWith(u8, head, "RIFF")) {
        if (std.mem.eql(u8, head[8..12], "WAVE")) return "audio/wav";
        if (std.mem.eql(u8, head[8..12], "WEBP")) return "image/webp";
    }
    return null;
}

/// The kinds told by the end of a file's name, for those that nothing in
/// the file itself says.
const by_extension = [_][2][]const u8{
    .{ "mid", "audio/midi" },
    .{ "midi", "audio/midi" },
    .{ "wav", "audio/wav" },
    .{ "mp3", "audio/mpeg" },
    .{ "ogg", "audio/ogg" },
    .{ "png", "image/png" },
    .{ "jpg", "image/jpeg" },
    .{ "jpeg", "image/jpeg" },
    .{ "gif", "image/gif" },
    .{ "webp", "image/webp" },
    .{ "pdf", "application/pdf" },
    .{ "mp4", "video/mp4" },
    .{ "txt", text_plain },
    .{ "md", text_plain },
    .{ "csv", text_plain },
    .{ "json", text_plain },
    .{ "log", text_plain },
};

/// The name an app is shown by, in `buf`: its program's name without
/// Dazzle's prefix, with a capital ("dazzle-piano" is "Piano").
pub fn shownName(program: []const u8, buf: []u8) []const u8 {
    const prefix = "dazzle-";
    const base = std.fs.path.basename(program);
    const without = if (std.mem.startsWith(u8, base, prefix) and base.len > prefix.len) base[prefix.len..] else base;
    const len = @min(without.len, buf.len);
    if (len == 0) return "";
    @memcpy(buf[0..len], without[0..len]);
    buf[0] = std.ascii.toUpper(buf[0]);
    return buf[0..len];
}

/// The program (its path, in `buf`) of an app in /data/apps that opens
/// files of type `mime`, if one does.
pub fn handler(buf: []u8, mime: []const u8) ?[:0]const u8 {
    return handlerIn(sys.system.apps_dir, buf, mime);
}

pub fn handlerIn(dir_path: []const u8, buf: []u8, mime: []const u8) ?[:0]const u8 {
    var dir_buf: [256]u8 = undefined;
    const dir_z = std.mem.printSentinel(&dir_buf, "{s}", .{dir_path}, 0) catch return null;
    const dir = sys.open(dir_z, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }) catch return null;
    defer sys.close(dir);
    var dents: [2048]u8 align(8) = undefined;
    // The first by name, so the same app is chosen each time.
    var best: ?[64]u8 = null;
    var best_len: usize = 0;
    while (true) {
        const n = sys.check(linux.getdents64(dir, &dents, dents.len)) catch break;
        if (n == 0) break;
        var at: usize = 0;
        while (at < n) {
            const reclen = std.mem.readInt(u16, dents[at + 16 ..][0..2], .little);
            const name = std.mem.sliceTo(dents[at + 19 .. at + reclen], 0);
            at += reclen;
            if (name.len == 0 or name[0] == '.' or name.len > 64) continue;
            if (!handles(dir_path, name, mime)) continue;
            if (best != null and std.mem.order(u8, name, best.?[0..best_len]) != .lt) continue;
            best = undefined;
            @memcpy(best.?[0..name.len], name);
            best_len = name.len;
        }
    }
    const b = best orelse return null;
    const name = b[0..best_len];
    return std.mem.printSentinel(buf, "{s}/{s}/{s}", .{ dir_path, name, name }, 0) catch null;
}

/// Whether the app `name` in `dir_path` says it opens `mime`.
fn handles(dir_path: []const u8, name: []const u8, mime: []const u8) bool {
    var path_buf: [384]u8 = undefined;
    const path = std.mem.printSentinel(&path_buf, "{s}/{s}/{s}.handles", .{ dir_path, name, name }, 0) catch return false;
    var buf: [1024]u8 = undefined;
    const text = sys.readFile(path, &buf) orelse return false;
    var lines = std.mem.tokenizeAny(u8, text, "\n\r");
    while (lines.next()) |line| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, line, " \t"), mime)) return true;
    return false;
}

/// Starts `program` with `arg`, and the environment `env` ("NAME=value"),
/// on its own: it is not the caller's child, so it goes on if the caller
/// stops (and init collects it when it ends).
pub fn launch(program: [:0]const u8, arg: [:0]const u8, env: []const [*:0]const u8) !void {
    var envp: [8:null]?[*:0]const u8 = @splat(null);
    for (env[0..@min(env.len, envp.len)], 0..) |e, i| envp[i] = e;
    const argv = [_:null]?[*:0]const u8{ program.ptr, arg.ptr };
    const rc = linux.fork();
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        else => |e| return sys.errorFromErrno(e),
    }
    if (rc == 0) {
        // The child starts the program in a child of its own, and goes.
        _ = linux.setsid();
        const rc2 = linux.fork();
        if (linux.errno(rc2) == .SUCCESS and rc2 == 0) {
            const err = linux.errno(linux.execve(program, &argv, &envp));
            sys.print(sys.log_warning ++ "cannot run {s} ({s})\n", .{ program, @tagName(err) });
            linux.exit(127);
        }
        linux.exit(0);
    }
    var status: u32 = 0;
    _ = linux.wait4(@intCast(rc), @ptrCast(&status), 0, null);
}

const testing = std.testing;

test "the app that opens a kind of file" {
    var dir_buf: [64]u8 = undefined;
    const dir = try std.mem.printSentinel(&dir_buf, "/tmp/dazzle-apps-test-{d}", .{linux.getpid()}, 0);
    _ = linux.mkdir(dir, 0o755);
    defer sys.files.removeTree(dir);
    var buf: [256]u8 = undefined;
    for ([_][]const u8{ "viewer", "editor", "camera" }) |name| _ = linux.mkdir(try std.mem.printSentinel(&buf, "{s}/{s}", .{ dir, name }, 0), 0o755);
    try sys.files.writeNew(try std.mem.printSentinel(&buf, "{s}/editor/editor.handles", .{dir}, 0), "text/plain\ntext/markdown\n");
    try sys.files.writeNew(try std.mem.printSentinel(&buf, "{s}/viewer/viewer.handles", .{dir}, 0), "image/png\nText/Plain\n");
    var out: [256]u8 = undefined;
    // Two do: the first by name.
    try testing.expect(std.mem.endsWith(u8, handlerIn(dir, &out, text_plain).?, "/editor/editor"));
    try testing.expect(std.mem.endsWith(u8, handlerIn(dir, &out, "image/png").?, "/viewer/viewer"));
    try testing.expect(handlerIn(dir, &out, "audio/ogg") == null);
    try testing.expect(handlerIn("/nonexistent", &out, text_plain) == null);
}

test "what kind a file is, by what it holds or what it is called" {
    try testing.expectEqualStrings("audio/midi", mimeOf("Tune 1.mid", "MThd\x00\x00\x00\x06").?);
    // The name alone, for a file not read (or read as nothing).
    try testing.expectEqualStrings("audio/midi", mimeOf("Tune 1.MIDI", "").?);
    try testing.expectEqualStrings("image/png", mimeOf("whatever", "\x89PNG\r\n\x1a\n").?);
    try testing.expectEqualStrings("audio/wav", mimeOf("a", "RIFF\x24\x08\x00\x00WAVEfmt ").?);
    try testing.expectEqualStrings("image/webp", mimeOf("a", "RIFF\x24\x08\x00\x00WEBPVP8 ").?);
    try testing.expectEqualStrings(text_plain, mimeOf("notes.txt", "hello").?);
    // What it holds comes first: a MIDI file called .txt is still one.
    try testing.expectEqualStrings("audio/midi", mimeOf("tune.txt", "MThd\x00\x00\x00\x06").?);
    try testing.expectEqual(null, mimeOf("program", "\x7fELF"));
    try testing.expectEqual(null, mimeOf("no-extension", ""));
    try testing.expectEqual(null, mimeOf("", ""));
}

test "an app is shown by its name, without Dazzle's prefix" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("Piano", shownName("/data/apps/dazzle-piano/dazzle-piano", &buf));
    try testing.expectEqualStrings("Notes", shownName("notes", &buf));
    try testing.expectEqualStrings("", shownName("", &buf));
    var small: [3]u8 = undefined;
    try testing.expectEqualStrings("Pia", shownName("dazzle-piano", &small));
}
