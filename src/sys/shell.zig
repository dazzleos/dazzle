//! The shell's service (see `sys.ipc`): one app can send the user to
//! another (the Data Logger to Settings' GPIO page), and an app can ask
//! about the screen. It is service "shell", on /os/sockets/shell:
//!
//!     open `Open`         opens the app (by its program's name,
//!                         "dazzle-settings"), showing `what` if given (an
//!                         argument it understands: "gpio"). One not
//!                         running is started with it as its argument; one
//!                         running is brought to the front and told it,
//!                         by its own socket (below). Fails "not_found"
//!                         for an app there is not.
//!     screen              the screen the desktop is on: answered `Screen`.
//!     playing `Playing`   (one-way) the app calling has started playing
//!                         (or stopped). The media keys (play/pause, next,
//!                         ...) are the shell's: they go to the app that
//!                         last started playing (while it runs), whichever
//!                         window is in front, as datagrams to its
//!                         `mediaKeysSocket` (see `MediaKeys`).
//!
//! An app that can be told what to show listens as service "app" on
//! /os/sockets/app-<name> (`appSocket`), for one-way calls:
//!
//!     show `Show`         shows `what`.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");
const ipc = sys.ipc;

pub const service = "shell";
pub const socket_path = "/os/sockets/shell";

/// An app's own service, at `appSocket`.
pub const app_service = "app";

/// `open`'s arguments.
pub const Open = struct {
    app: []const u8,
    what: ?[]const u8 = null,

    /// Whether its names are plain: letters, digits, '-' and '_'.
    pub fn valid(o: Open) bool {
        if (!validWord(o.app)) return false;
        if (o.what) |w| if (!validWord(w)) return false;
        return true;
    }
};

/// `show`'s arguments.
pub const Show = struct { what: []const u8 };

/// `playing`'s arguments.
pub const Playing = struct { playing: bool };

/// A media key, as an app is told it.
pub const MediaKey = enum(u8) {
    play_pause,
    play,
    pause,
    stop,
    next,
    previous,
    fast_forward,
    rewind,

    /// The media key a Linux key code is, if it is one.
    pub fn of(code: u32) ?MediaKey {
        return switch (code) {
            164 => .play_pause,
            200, 207 => .play,
            // KEY_PAUSECD; and KEY_PAUSE, which a consumer control's
            // Pause (a Bluetooth speaker's button) is made.
            201, 119 => .pause,
            166 => .stop,
            163 => .next,
            165 => .previous,
            208 => .fast_forward,
            168 => .rewind,
            else => null,
        };
    }
};

/// The socket an app is sent media keys at: /os/sockets/media-keys-<name>.
pub fn mediaKeysSocket(buf: []u8, name: []const u8) ?[:0]const u8 {
    return std.mem.printSentinel(buf, "/os/sockets/media-keys-{s}", .{name}, 0) catch null;
}

/// Sends `key` to the app listening at `path` (false if none is).
pub fn sendMediaKey(path: [:0]const u8, key: MediaKey) bool {
    const fd: linux.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)) catch return false);
    defer sys.close(fd);
    var addr: linux.sockaddr.un = .{ .path = @splat(0) };
    if (path.len >= addr.path.len) return false;
    @memcpy(addr.path[0..path.len], path);
    const byte = [1]u8{@intFromEnum(key)};
    return linux.errno(linux.sendto(fd, &byte, 1, linux.MSG.NOSIGNAL, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) == .SUCCESS;
}

/// An app's end of the media keys: it listens (`fd` to poll), takes the
/// keys sent (`next`), and tells the shell when it starts or stops
/// playing (`playing`).
pub const MediaKeys = struct {
    fd: linux.fd_t,
    path_buf: [96]u8 = undefined,
    path_len: usize = 0,

    /// Listens as the app `name` (its program's name).
    pub fn listen(name: []const u8) !MediaKeys {
        var m: MediaKeys = .{ .fd = -1 };
        const path = mediaKeysSocket(&m.path_buf, name) orelse return error.NameTooLong;
        m.path_len = path.len;
        m.fd = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)));
        errdefer sys.close(m.fd);
        _ = linux.unlink(path);
        var addr: linux.sockaddr.un = .{ .path = @splat(0) };
        @memcpy(addr.path[0..path.len], path);
        _ = try sys.check(linux.bind(m.fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
        _ = linux.fchmodat(linux.AT.FDCWD, path, 0o600);
        return m;
    }

    pub fn deinit(m: *MediaKeys) void {
        sys.close(m.fd);
        var buf: [96]u8 = undefined;
        @memcpy(buf[0..m.path_len], m.path_buf[0..m.path_len]);
        buf[m.path_len] = 0;
        _ = linux.unlink(buf[0..m.path_len :0]);
    }

    /// The next key sent, if one has been.
    pub fn next(m: *MediaKeys) ?MediaKey {
        while (true) {
            var byte: [1]u8 = undefined;
            const rc = linux.recvfrom(m.fd, &byte, 1, 0, null, null);
            if (linux.errno(rc) != .SUCCESS or rc != 1) return null;
            return std.enums.fromInt(MediaKey, byte[0]) orelse continue;
        }
    }

    /// Tells the shell that this app has started playing (and so takes
    /// the media keys), or stopped.
    pub fn playing(m: *const MediaKeys, on: bool) void {
        _ = m;
        const fd = ipc.connectTo(socket_path) catch return;
        defer sys.close(fd);
        _ = ipc.onewayNow(fd, "playing", Playing{ .playing = on });
    }
};

/// The screen the desktop is on: its size, and its display's port.
pub const Screen = struct {
    width: u32,
    height: u32,
    port: sys.system.Port,
};

/// Names and arguments are plain: letters, digits, '-' and '_'.
fn validWord(w: []const u8) bool {
    if (w.len == 0 or w.len > 64) return false;
    for (w) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    return true;
}

/// The socket an app listens on for what to show: /os/sockets/app-<name>.
pub fn appSocket(buf: []u8, name: []const u8) ?[:0]const u8 {
    return std.mem.printSentinel(buf, "/os/sockets/app-{s}", .{name}, 0) catch null;
}

/// Calls the shell, waiting up to a second for its answer.
fn ask(comptime Reply: type, method: []const u8, args: anytype) ?ipc.Client.Result(Reply) {
    var mem: [8 * 1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&mem);
    var client = ipc.Client.connect(fba.allocator(), socket_path, service) catch return null;
    defer client.deinit();
    return client.callWait(Reply, method, args, fba.allocator(), 1000) catch null;
}

/// Asks the shell to open `app`, showing `what`. Returns whether it did.
pub fn open(app: []const u8, what: ?[]const u8) bool {
    const r = ask(void, "open", Open{ .app = app, .what = what }) orelse return false;
    return r == .ok;
}

/// The screen the desktop is on (null: no shell to ask).
pub fn screen() ?Screen {
    const r = ask(Screen, "screen", {}) orelse return null;
    return switch (r) {
        .ok => |s| s,
        .err => null,
    };
}

/// Tells the app listening at `path` to show `what`, without waiting
/// (false if it could not be told).
pub fn show(path: []const u8, what: []const u8) bool {
    const fd = ipc.connectTo(path) catch return false;
    defer sys.close(fd);
    return ipc.onewayNow(fd, "show", Show{ .what = what });
}

const testing = std.testing;

test "media keys: the keys, and an app sent them" {
    try testing.expectEqual(MediaKey.play_pause, MediaKey.of(164).?);
    try testing.expectEqual(MediaKey.next, MediaKey.of(163).?);
    try testing.expectEqual(MediaKey.pause, MediaKey.of(119).?);
    try testing.expectEqual(MediaKey.play, MediaKey.of(207).?);
    try testing.expect(MediaKey.of(30) == null);
    var name_buf: [40]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "test-{d}", .{linux.getpid()});
    var m = MediaKeys.listen(name) catch |err| switch (err) {
        // No /os/sockets here (a build machine): nothing to try.
        error.NotFound, error.AccessDenied => return,
        else => return err,
    };
    defer m.deinit();
    var buf: [96]u8 = undefined;
    try testing.expect(sendMediaKey(mediaKeysSocket(&buf, name).?, .next));
    try testing.expectEqual(MediaKey.next, m.next().?);
    try testing.expect(m.next() == null);
}

test "opening an app, the screen, and showing a page in an app" {
    try testing.expect((Open{ .app = "dazzle-settings", .what = "gpio" }).valid());
    try testing.expect(!(Open{ .app = "../x" }).valid());
    try testing.expect(!(Open{ .app = "a", .what = "b c" }).valid());
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("/os/sockets/app-dazzle-settings", appSocket(&buf, "dazzle-settings").?);
    // An app's socket: shown a page, as the shell tells it.
    var path_buf: [64]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, "/tmp/dazzle-shell-test-{d}", .{linux.getpid()}, 0);
    var app = try ipc.Server.listen(testing.allocator, path, app_service, 0o600);
    defer {
        app.deinit();
        _ = linux.unlink(path);
    }
    // Told (it hangs up at once), it takes it in.
    try testing.expect(show(path, "gpio"));
    var fds: [1 + ipc.Server.max_clients]linux.pollfd = undefined;
    const n = app.pollFds(&fds);
    _ = linux.poll(&fds, n, 100);
    app.ready(fds[0..n]);
    const call = app.next().?;
    try testing.expectEqualStrings("show", call.frame.name);
    try testing.expectEqual(ipc.Kind.oneway, call.frame.kind);
    try testing.expectEqualStrings("gpio", (try call.frame.as(Show, testing.allocator)).what);
    try testing.expect(app.next() == null);
    try testing.expect(!show("/nonexistent/socket", "x"));
}
