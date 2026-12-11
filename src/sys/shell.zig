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
