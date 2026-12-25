//! Unpacking what is downloaded: an xz-compressed tar archive of one
//! folder (an app's, or an OS slot's). Only the folder's own files and
//! folders are taken, nothing outside it and no links, so an archive cannot
//! write anywhere else.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

/// The most an archive may hold, unpacked.
pub const max_unpacked = 512 * 1024 * 1024;

/// Unpacks `archive` (the folder `root`, as tar compressed with xz) into
/// `dest`, which must be there: `root/a/b` becomes `dest/a/b`. Files are
/// 0755 if they can be run in the archive, else 0644 (as far as the
/// filesystem keeps modes), and written to the card before this returns.
pub fn extract(gpa: std.mem.Allocator, archive: []const u8, root: []const u8, dest: []const u8) !void {
    var input: std.Io.Reader = .fixed(archive);
    var xz = std.compress.xz.Decompress.init(&input, gpa, &.{}) catch return error.BadArchive;
    defer xz.deinit();

    var tar_buf: [1024]u8 = undefined;
    var xz_reader: XzReader = .{
        .xz = &xz,
        .interface = .{
            .vtable = &.{ .stream = XzReader.stream, .discard = XzReader.discard },
            .buffer = &tar_buf,
            .seek = 0,
            .end = 0,
        },
    };
    var dest_buf: [512]u8 = undefined;
    const dest_z = std.mem.printSentinel(&dest_buf, "{s}", .{dest}, 0) catch return error.BadArchive;
    const dest_fd = try sys.open(dest_z, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true });
    defer sys.close(dest_fd);

    var file_name_buf: [256]u8 = undefined;
    var link_name_buf: [256]u8 = undefined;
    var it: std.tar.Iterator = .init(&xz_reader.interface, .{ .file_name_buffer = &file_name_buf, .link_name_buffer = &link_name_buf });
    while (it.next() catch return xzError(&xz)) |f| {
        const name = std.mem.trimEnd(u8, f.name, "/");
        const rel = inside(name, root) orelse return error.BadArchive;
        if (rel.len == 0) {
            if (f.kind != .directory) return error.BadArchive;
            continue;
        }
        const at = try entryDir(dest_fd, rel);
        defer if (at.fd != dest_fd) sys.close(at.fd);
        var base_buf: [256]u8 = undefined;
        const base = std.mem.printSentinel(&base_buf, "{s}", .{at.name}, 0) catch return error.BadArchive;
        switch (f.kind) {
            .directory => switch (linux.errno(linux.mkdirat(at.fd, base, 0o755))) {
                .SUCCESS, .EXIST => {},
                else => |e| return sys.errorFromErrno(e),
            },
            .file => {
                const fd = try openBeneath(at.fd, base, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o644);
                defer sys.close(fd);
                _ = linux.fchmod(fd, if (f.mode & 0o100 != 0) 0o755 else 0o644);
                var w_buf: [16 * 1024]u8 = undefined;
                var fw: FdWriter = .{ .fd = fd, .interface = .{ .vtable = &.{ .drain = FdWriter.drain }, .buffer = &w_buf } };
                it.streamRemaining(f, &fw.interface) catch return if (fw.failed) error.WriteFailed else xzError(&xz);
                fw.interface.flush() catch return error.WriteFailed;
                _ = try sys.check(linux.fsync(fd));
            },
            // No links: what is downloaded is plain files.
            else => return error.BadArchive,
        }
    }
}

fn xzError(xz: *const std.compress.xz.Decompress) error{ OutOfMemory, BadArchive } {
    if (xz.err) |e| if (e == error.OutOfMemory) return error.OutOfMemory;
    return error.BadArchive;
}

/// Streams decompressed XZ blocks one at a time into `std.tar.Iterator`,
/// reusing `xz.reader.buffer` across blocks and implementing `discard`.
const XzReader = struct {
    xz: *std.compress.xz.Decompress,
    unpacked: usize = 0,
    interface: std.Io.Reader,

    fn fillBlock(self: *XzReader) std.Io.Reader.Error![]const u8 {
        const r = &self.xz.reader;
        while (r.seek == r.end) {
            r.seek = 0;
            r.end = 0;
            _ = try r.vtable.readVec(r, &.{});
            self.unpacked +|= r.end;
            if (self.unpacked > max_unpacked) return error.ReadFailed;
        }
        return r.buffer[r.seek..r.end];
    }

    fn stream(r: *std.Io.Reader, w: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
        const self: *XzReader = @alignCast(@fieldParentPtr("interface", r));
        const avail = try self.fillBlock();
        const slice = limit.sliceConst(avail);
        const n = try w.write(slice);
        self.xz.reader.seek += n;
        return n;
    }

    fn discard(r: *std.Io.Reader, limit: std.Io.Limit) std.Io.Reader.Error!usize {
        const self: *XzReader = @alignCast(@fieldParentPtr("interface", r));
        const avail = try self.fillBlock();
        const n = limit.minInt(avail.len);
        self.xz.reader.seek += n;
        return n;
    }
};

/// openat2's `struct open_how`: how to open a name, and how far the
/// kernel may go looking for it.
const How = extern struct {
    flags: u64 align(8) = 0,
    mode: u64 = 0,
    resolve: u64 = 0,
};

/// Not out of the folder the search starts in, and not through a
/// symbolic link at all. Together they make the folder a bound the
/// kernel keeps, rather than one the names are trusted to respect.
const resolve_beneath = 0x08 | 0x04;

/// Opens `name`, a single name and never a path, in `dir`. The kernel
/// refuses it if it is a symbolic link, or would lead anywhere but
/// inside `dir`, so nothing an archive names can reach out of the folder
/// being unpacked into — not even by a link that was there first.
fn openBeneath(dir: linux.fd_t, name: [*:0]const u8, flags: linux.O, mode: u64) sys.Error!linux.fd_t {
    var how: How = .{ .flags = @as(u32, @bitCast(flags)), .mode = mode, .resolve = resolve_beneath };
    const rc = linux.syscall4(.openat2, @bitCast(@as(isize, dir)), @intFromPtr(name), @intFromPtr(&how), @sizeOf(How));
    return @intCast(try sys.check(rc));
}

/// Where an entry goes: the folder its last name sits in, making the
/// folders on the way, and that name. Each step opens one name in the
/// folder before it, so a symbolic link anywhere along the way stops the
/// unpacking instead of leading it somewhere else. The folder is `root`
/// itself when the entry sits straight in it, and otherwise is the
/// caller's to close.
fn entryDir(root: linux.fd_t, rel: []const u8) sys.Error!struct { fd: linux.fd_t, name: []const u8 } {
    var dir = root;
    errdefer if (dir != root) sys.close(dir);
    var rest = rel;
    while (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
        var name_buf: [256]u8 = undefined;
        const part = std.mem.printSentinel(&name_buf, "{s}", .{rest[0..slash]}, 0) catch return error.InvalidArgument;
        switch (linux.errno(linux.mkdirat(dir, part, 0o755))) {
            .SUCCESS, .EXIST => {},
            else => |e| return sys.errorFromErrno(e),
        }
        const sub_fd = try openBeneath(dir, part, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
        if (dir != root) sys.close(dir);
        dir = sub_fd;
        rest = rest[slash + 1 ..];
    }
    return .{ .fd = dir, .name = rest };
}

/// `name` relative to the folder `root` ("" for the folder itself); null
/// if it is not in it, or has "." or ".." in it.
fn inside(name: []const u8, root: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, name, root)) return null;
    if (name.len == root.len) return "";
    if (name[root.len] != '/') return null;
    const rel = name[root.len + 1 ..];
    var parts = std.mem.splitScalar(u8, rel, '/');
    while (parts.next()) |p| if (p.len == 0 or std.mem.eql(u8, p, ".") or std.mem.eql(u8, p, "..")) return null;
    return rel;
}

/// A writer to a file descriptor.
const FdWriter = struct {
    fd: linux.fd_t,
    interface: std.Io.Writer,
    failed: bool = false,

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *FdWriter = @fieldParentPtr("interface", w);
        try self.writeAll(w.buffered());
        w.end = 0;
        var n: usize = 0;
        for (data[0 .. data.len - 1]) |d| {
            try self.writeAll(d);
            n += d.len;
        }
        for (0..splat) |_| try self.writeAll(data[data.len - 1]);
        return n + data[data.len - 1].len * splat;
    }

    fn writeAll(self: *FdWriter, bytes: []const u8) std.Io.Writer.Error!void {
        var at: usize = 0;
        while (at < bytes.len) at += sys.check(linux.write(self.fd, bytes[at..].ptr, bytes.len - at)) catch {
            self.failed = true;
            return error.WriteFailed;
        };
    }
};

/// Whether `data`'s SHA-256 is `hex` (in hex, either case).
pub fn sha256Is(data: []const u8, hex: []const u8) bool {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    var mine: [64]u8 = undefined;
    _ = std.fmt.bufPrint(&mine, "{x}", .{&digest}) catch unreachable;
    return std.ascii.eqlIgnoreCase(&mine, hex);
}

const testing = std.testing;

test "only what is in the archive's folder" {
    try testing.expectEqualStrings("", inside("os", "os").?);
    try testing.expectEqualStrings("zImage", inside("os/zImage", "os").?);
    try testing.expectEqualStrings("overlays/imx219.dtbo", inside("os/overlays/imx219.dtbo", "os").?);
    try testing.expect(inside("osx/zImage", "os") == null);
    try testing.expect(inside("other/zImage", "os") == null);
    try testing.expect(inside("os/../etc", "os") == null);
    try testing.expect(inside("os//x", "os") == null);
    try testing.expect(inside("os/./x", "os") == null);
}

test "nothing is unpacked through a link that was put there first" {
    var root_buf: [64]u8 = undefined;
    const root_path = try std.fmt.bufPrintSentinel(&root_buf, "/tmp/dazzle-archive-test-{d}", .{linux.getpid()}, 0);
    sys.files.removeTree(root_path);
    _ = try sys.check(linux.mkdir(root_path, 0o755));
    defer sys.files.removeTree(root_path);
    const root = try sys.open(root_path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true });
    defer sys.close(root);

    // Somewhere else entirely, and a link in the folder pointing at it:
    // what another program running as the user could leave there while
    // an app is being unpacked.
    var away_buf: [64]u8 = undefined;
    const away = try std.fmt.bufPrintSentinel(&away_buf, "/tmp/dazzle-archive-away-{d}", .{linux.getpid()}, 0);
    sys.files.removeTree(away);
    _ = try sys.check(linux.mkdir(away, 0o755));
    defer sys.files.removeTree(away);
    _ = try sys.check(linux.symlinkat(away, root, "elsewhere"));

    // Through the link: refused, as a folder on the way and as the name
    // being written.
    try testing.expectError(error.SymbolicLink, entryDir(root, "elsewhere/taken"));
    try testing.expectError(error.Exists, openBeneath(root, "elsewhere", .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o644));

    // A folder of its own: made, stepped into, and written in.
    const at = try entryDir(root, "its own/deeper/file");
    defer sys.close(at.fd);
    try testing.expectEqualStrings("file", at.name);
    const fd = try openBeneath(at.fd, "file", .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o644);
    sys.close(fd);
    var made_buf: [128]u8 = undefined;
    const made = try std.fmt.bufPrintSentinel(&made_buf, "{s}/its own/deeper/file", .{root_path}, 0);
    try testing.expect(linux.errno(linux.access(made, linux.F_OK)) == .SUCCESS);

    // And nothing reached the place the link pointed at.
    var taken_buf: [128]u8 = undefined;
    const taken = try std.fmt.bufPrintSentinel(&taken_buf, "{s}/taken", .{away}, 0);
    try testing.expect(linux.errno(linux.access(taken, linux.F_OK)) != .SUCCESS);
}
