//! The media manager's protocol (see `sys.ipc`). Init runs the manager
//! (src/init/media.zig), which mounts USB drives as they are plugged in,
//! each in a folder of /media named by its label, and unmounts them when
//! they are ejected (or pulled out). It is service "media", on a socket,
//! /os/sockets/media, that only the Dazzle user can connect to.
//!
//! Its one method:
//!
//!     eject `Eject`          writes everything to the drive in that folder,
//!                            and unmounts it: it can be pulled out. Errors:
//!                            "busy" (a file on it is open), "not_found"
//!                            (no drive is mounted there), "bad_arguments"
//!                            (not a folder's name), "failed".

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");
const ipc = sys.ipc;

/// The service's name, and its socket.
pub const service = "media";
pub const socket_path = "/os/sockets/media";

/// Where drives are mounted: /media/<label>.
pub const media_dir = "/media";

/// `eject`'s arguments: the drive's folder in /media.
pub const Eject = struct { folder: []const u8 };

/// How ejecting went, as Files says it.
pub const Answer = enum {
    /// Everything is written, and it can be pulled out.
    ejected,
    /// Something has a file on it open.
    busy,
    /// No drive is mounted there.
    unknown,
    failed,

    /// An eject's error code as an answer.
    pub fn ofError(error_code: []const u8) Answer {
        if (std.mem.eql(u8, error_code, "busy")) return .busy;
        if (std.mem.eql(u8, error_code, "not_found")) return .unknown;
        return .failed;
    }

    /// The error code (none: ejected) it is sent as.
    pub fn code(a: Answer) ?[]const u8 {
        return switch (a) {
            .ejected => null,
            .busy => "busy",
            .unknown => "not_found",
            .failed => "failed",
        };
    }
};

/// Whether `name` can be a drive's folder in /media (a name, not a path).
pub fn validFolder(name: []const u8) bool {
    return name.len > 0 and std.mem.indexOfScalar(u8, name, '/') == null and !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..");
}

/// Asks the manager to eject the drive at /media/<name>; null if it
/// cannot be reached, or does not answer within `timeout_ms` (writing what
/// is left to a slow drive can take a while).
pub fn eject(name: []const u8, timeout_ms: u64) ?Answer {
    return ejectAt(socket_path, name, timeout_ms);
}

fn ejectAt(path: []const u8, name: []const u8, timeout_ms: u64) ?Answer {
    var mem: [16 * 1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&mem);
    const gpa = fba.allocator();
    var client = ipc.Client.connect(gpa, path, service) catch return null;
    defer client.deinit();
    const result = client.callWait(void, "eject", Eject{ .folder = name }, gpa, timeout_ms) catch return null;
    return switch (result) {
        .ok => .ejected,
        .err => |e| Answer.ofError(e.code),
    };
}

test "eject's folder names and answers" {
    try std.testing.expect(validFolder("My stick"));
    try std.testing.expect(!validFolder(""));
    try std.testing.expect(!validFolder(".."));
    try std.testing.expect(!validFolder("a/b"));
    for (std.enums.values(Answer)) |a| {
        try std.testing.expectEqual(a, if (a.code()) |c| Answer.ofError(c) else .ejected);
    }
    try std.testing.expectEqual(Answer.failed, Answer.ofError("denied"));
}

test "ejecting, through a manager as init's answers" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-media-test-{d}", .{linux.getpid()}, 0);
    var server = try ipc.Server.listen(std.testing.allocator, path, service, 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    // The manager's side, as src/init/media.zig answers: three calls.
    const Manager = struct {
        fn run(s: *ipc.Server) void {
            var answered: usize = 0;
            while (answered < 3) {
                var fds: [1 + ipc.Server.max_clients]linux.pollfd = undefined;
                const n = s.pollFds(&fds);
                _ = linux.poll(&fds, n, 1000);
                s.ready(fds[0..n]);
                while (s.next()) |call| {
                    answered += 1;
                    var scratch: [64]u8 = undefined;
                    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
                    const args = call.frame.as(Eject, fba.allocator()) catch {
                        s.fail(call, "bad_arguments", "");
                        continue;
                    };
                    // As a log would show it.
                    var text: [64]u8 = undefined;
                    if (std.mem.eql(u8, args.folder, "USB Stick")) std.debug.assert(std.mem.eql(u8, ipc.format(Eject, call.frame.payload, &text), ".{ .folder = \"USB Stick\" }"));
                    const a: Answer = if (std.mem.eql(u8, args.folder, "USB Stick")) .ejected else if (std.mem.eql(u8, args.folder, "Busy")) .busy else .unknown;
                    if (a.code()) |c| s.fail(call, c, "") else s.reply(call, {});
                }
            }
        }
    };
    const thread = try std.Thread.spawn(.{}, Manager.run, .{&server});
    try std.testing.expectEqual(@as(?Answer, .ejected), ejectAt(path, "USB Stick", 2000));
    try std.testing.expectEqual(@as(?Answer, .busy), ejectAt(path, "Busy", 2000));
    try std.testing.expectEqual(@as(?Answer, .unknown), ejectAt(path, "Gone", 2000));
    thread.join();
    // No manager: no answer.
    try std.testing.expectEqual(@as(?Answer, null), ejectAt("/tmp/dazzle-media-test-none", "USB Stick", 200));
}
