//! The screen reader: the shell says what is on the screen (with the
//! speech service, see `speech`) while it is turned on (Super+R; kept in
//! `settings_file`). Apps tell it what to say, as
//! kete_vc4 does from each window's accessibility tree: what has the
//! focus, and what changes in it.
//!
//! It is service "reader" (see `sys.ipc`), on /os/sockets/reader. An app
//! connects and makes one-way calls (nothing is answered), each `Say`:
//!
//!     interrupt           say it now, stopping what is being said (the
//!                         focus moved, a value changed, a key typed);
//!                         only the app with the keyboard is heard
//!     queue               say it once what is being said is said (an
//!                         announcement); any app is heard
//!     current             where the focus is, in full (the window, the
//!                         page, what has it), each time that changes:
//!                         not said, but kept, and said when the reader is
//!                         turned on (the app with the keyboard's)

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

pub const socket_path = "/os/sockets/reader";
pub const settings_file = sys.system.apps_dir ++ "/.reader";

/// The longest line it takes.
pub const max_line = 1024;

pub const Kind = enum { interrupt, queue, current };

/// What `interrupt`, `queue` and `current` take: the text to say.
pub const Say = struct { text: []const u8 };

pub const service = "reader";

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

    /// Sends `text` (cut to `max_line`), or drops it if the shell cannot
    /// be reached, or is behind: an app is never held up by it.
    pub fn send(c: *Client, kind: Kind, text: []const u8) void {
        const say: Say = .{ .text = text[0..@min(text.len, max_line)] };
        for (0..2) |_| {
            const fd = c.connected() orelse return;
            if (sys.ipc.onewayNow(fd, @tagName(kind), say)) return;
            // The shell went (and may be back), or is behind (and part of
            // it may have gone): once more, connecting again.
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

test "an app's words reach the shell" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-reader-test-{d}", .{linux.getpid()}, 0);
    var server = try sys.ipc.Server.listen(std.testing.allocator, path, service, 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    var c: Client = .{ .path = path };
    defer c.close();
    c.send(.interrupt, "Name, edit text,\nAda");
    c.send(.queue, "Saved");
    var fds: [1 + sys.ipc.Server.max_clients]linux.pollfd = undefined;
    var got: usize = 0;
    var tries: usize = 0;
    while (got < 2 and tries < 5) : (tries += 1) {
        const n = server.pollFds(&fds);
        _ = linux.poll(&fds, n, 100);
        server.ready(fds[0..n]);
        while (server.next()) |call| {
            const say = try call.frame.as(Say, std.testing.allocator);
            if (got == 0) {
                try std.testing.expectEqualStrings("interrupt", call.frame.name);
                try std.testing.expectEqualStrings("Name, edit text,\nAda", say.text);
            } else try std.testing.expectEqualStrings("queue", call.frame.name);
            got += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), got);
    // No shell: dropped, not waited for.
    var none: Client = .{ .path = "/nonexistent/reader" };
    none.send(.queue, "x");
}
