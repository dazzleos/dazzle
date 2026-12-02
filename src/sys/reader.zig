//! The screen reader: the shell says what is on the screen (with the
//! speech service, see `speech`) while it is turned on (Super+Alt+S, as
//! GNOME has it; kept in `settings_file`). Apps tell it what to say, as
//! kete_vc4 does from each window's accessibility tree: what has the
//! focus, and what changes in it.
//!
//! It listens on /os/sockets/reader. An app connects and sends lines:
//!
//!     interrupt <text>    say it now, stopping what is being said (the
//!                         focus moved, a value changed, a key typed);
//!                         only the app with the keyboard is heard
//!     queue <text>        say it once what is being said is said (an
//!                         announcement); any app is heard
//!
//! Nothing is answered.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

pub const socket_path = "/os/sockets/reader";
pub const settings_file = sys.system.apps_dir ++ "/.reader";

/// The longest line it takes.
pub const max_line = 1024;

pub const Kind = enum { interrupt, queue };

/// A line, read.
pub const Message = struct {
    kind: Kind,
    text: []const u8,

    pub fn parse(line: []const u8) ?Message {
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
        const kind = std.meta.stringToEnum(Kind, line[0..space]) orelse return null;
        const text = std.mem.trim(u8, line[space + 1 ..], " \r");
        if (text.len == 0) return null;
        return .{ .kind = kind, .text = text };
    }
};

/// Whether it is on.
pub fn load() bool {
    var buf: [16]u8 = undefined;
    const text = sys.readFile(settings_file, &buf) orelse return false;
    return std.mem.eql(u8, std.mem.trim(u8, text, " \n"), "on");
}

pub fn save(on: bool) void {
    _ = linux.unlink(settings_file);
    sys.files.writeNew(settings_file, if (on) "on\n" else "off\n") catch {};
}

/// An app's connection: lines sent as they come, the connection made (or
/// made again, after the shell restarts) when one is to be sent.
pub const Client = struct {
    path: []const u8 = socket_path,
    fd: ?linux.fd_t = null,
    /// When it last could not connect (it waits a while to try again).
    failed_ns: u64 = 0,

    pub fn close(c: *Client) void {
        if (c.fd) |fd| sys.close(fd);
        c.fd = null;
    }

    /// Sends `text` (its line breaks made spaces, cut to `max_line`), or
    /// drops it if the shell cannot be reached.
    pub fn send(c: *Client, kind: Kind, text: []const u8) void {
        var line: [max_line]u8 = undefined;
        const head = @tagName(kind);
        @memcpy(line[0..head.len], head);
        line[head.len] = ' ';
        var n = head.len + 1;
        for (text[0..@min(text.len, line.len - n - 1)]) |ch| {
            line[n] = if (ch == '\n' or ch == '\r') ' ' else ch;
            n += 1;
        }
        line[n] = '\n';
        n += 1;
        for (0..2) |_| {
            const fd = c.connected() orelse return;
            const rc = linux.sendto(fd, &line, n, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
            if (linux.errno(rc) == .SUCCESS) return;
            // The shell went (and may be back): once more, connecting again.
            c.close();
        }
    }

    fn connected(c: *Client) ?linux.fd_t {
        if (c.fd) |fd| return fd;
        const now = sys.nowNs();
        if (c.failed_ns != 0 and now - c.failed_ns < 5 * std.time.ns_per_s) return null;
        const fd: linux.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)) catch return null);
        var addr: linux.sockaddr.un = .{ .path = @splat(0) };
        if (c.path.len >= addr.path.len) {
            sys.close(fd);
            return null;
        }
        @memcpy(addr.path[0..c.path.len], c.path);
        _ = sys.check(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) catch {
            sys.close(fd);
            c.failed_ns = now;
            return null;
        };
        c.failed_ns = 0;
        c.fd = fd;
        return fd;
    }
};

test "lines" {
    const m = Message.parse("interrupt OK, button").?;
    try std.testing.expectEqual(Kind.interrupt, m.kind);
    try std.testing.expectEqualStrings("OK, button", m.text);
    try std.testing.expectEqual(Kind.queue, Message.parse("queue Saved\r").?.kind);
    try std.testing.expect(Message.parse("queue  ") == null);
    try std.testing.expect(Message.parse("shout hello") == null);
    try std.testing.expect(Message.parse("interrupt") == null);
}

test "an app's lines reach the shell" {
    var fds: [2]i32 = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds));
    defer sys.close(fds[1]);
    var c: Client = .{ .fd = fds[0] };
    defer c.close();
    c.send(.interrupt, "Name, edit text,\nAda");
    var buf: [64]u8 = undefined;
    const n = linux.read(fds[1], &buf, buf.len);
    try std.testing.expectEqualStrings("interrupt Name, edit text, Ada\n", buf[0..n]);
}
