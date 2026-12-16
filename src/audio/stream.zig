//! Playing sound: through the sound manager, which init runs (see
//! src/init/sound.zig), so that apps play at once, each its own stream,
//! mixed. The manager alone opens the sound card; it follows the sound
//! settings (the output, the volume, muting) and makes each stream the
//! card's rate.
//!
//! An app calls the manager's "play" (service "sound", at
//! /os/sockets/sound, over sys.ipc) with its rate, and how soon its sound
//! must be heard (`Play`). The answer
//! (`Playing`) is a socket of the stream's own, which takes its sound:
//! stereo frames, 16 bit little endian, at that rate. It is heard soon
//! after (the card's buffer is a few hundredths of a second); an app
//! ahead of it waits, the socket full, so what it sends is never far
//! ahead of what is heard. Closing the socket ends the stream (what was
//! sent is played out).

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");

pub const socket_path = "/os/sockets/sound";
pub const service = "sound";

/// How soon a stream's sound must be heard, which the manager plays to
/// the output as: Bluetooth headphones and speakers, especially, can be
/// heard late or with breaks, as the radio is busy.
pub const Latency = enum {
    /// Smoothly, even if a moment late: music, speech, a video's sound.
    smooth,
    /// At once, even if it breaks up now and then: an instrument played,
    /// a game's sounds.
    low,
};

/// "play"'s arguments.
pub const Play = struct {
    /// Frames a second.
    rate: u32,
    latency: Latency = .smooth,

    pub fn valid(p: Play) bool {
        return p.rate >= 4000 and p.rate <= 192_000;
    }
};

/// "play"'s answer: the stream's socket.
pub const Playing = struct { socket: sys.ipc.Fd };

/// What a stream's socket holds, at most, waiting for the manager: the
/// manager sets it. Room for a fifth of a second or more (the kernel
/// doubles it, and counts a little more than the bytes themselves), so
/// that an app held up for a while (drawing, say) does not leave the
/// manager without, and its sound is not choppy. An app whose sound must
/// be heard at once sends only as far ahead as it needs to (as `Player`
/// does), not as much as the socket takes.
pub const send_buffer = 32 * 1024;

/// How long an app waits for "play" to be answered.
const timeout_ms = 2000;

/// A stream of sound to the manager.
pub const Stream = struct {
    fd: linux.fd_t,
    /// Its frames' rate.
    rate: u32,
    latency: Latency = .smooth,
    /// The bytes of a frame sent in part (the rest still to send).
    partial: [4]u8 = undefined,
    partial_len: u8 = 0,

    /// A stream at `rate` (frames a second), heard smoothly, or null if the
    /// manager cannot be reached.
    pub fn open(rate: u32) ?Stream {
        return openAt(socket_path, .{ .rate = rate });
    }

    /// A stream as `play` asks, or null if the manager cannot be reached.
    pub fn openWith(play: Play) ?Stream {
        return openAt(socket_path, play);
    }

    pub fn openAt(path: []const u8, play: Play) ?Stream {
        var c = sys.ipc.Client.connect(std.heap.page_allocator, path, service) catch return null;
        defer c.deinit();
        var scratch: [256]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&scratch);
        const result = c.callWait(Playing, "play", play, fba.allocator(), timeout_ms) catch return null;
        const playing = switch (result) {
            .ok => |p| p,
            .err => return null,
        };
        if (playing.socket.fd < 0) return null;
        return .{ .fd = playing.socket.fd, .rate = play.rate, .latency = play.latency };
    }

    pub fn close(s: *Stream) void {
        sys.close(s.fd);
        s.fd = -1;
    }

    /// Sends what of `frames` it can now (without waiting); how many. Its
    /// fd is writable when it can take more.
    pub fn write(s: *Stream, frames: []const [2]i16) usize {
        if (s.fd < 0) return 0;
        if (s.partial_len > 0) {
            const sent = s.send(s.partial[4 - s.partial_len ..]);
            s.partial_len -= @intCast(sent);
            if (s.partial_len > 0) return 0;
        }
        var bytes: [1024 * 4]u8 = undefined;
        // usize: @min with a constant narrows its type to the constant's.
        const n: usize = @min(frames.len, bytes.len / 4);
        for (frames[0..n], 0..) |f, i| {
            std.mem.writeInt(i16, bytes[4 * i ..][0..2], f[0], .little);
            std.mem.writeInt(i16, bytes[4 * i + 2 ..][0..2], f[1], .little);
        }
        const sent = s.send(bytes[0 .. 4 * n]);
        // A frame sent in part: its rest goes first next time.
        const part = sent % 4;
        if (part > 0) {
            @memcpy(&s.partial, bytes[sent - part ..][0..4]);
            s.partial_len = @intCast(4 - part);
        }
        return (sent + 3) / 4;
    }

    /// Drops what has been sent and not yet heard (a seek): the stream
    /// starts again.
    pub fn drop(s: *Stream) void {
        const rate = s.rate;
        s.close();
        s.* = openWith(.{ .rate = rate, .latency = s.latency }) orelse .{ .fd = -1, .rate = rate, .latency = s.latency };
    }

    fn send(s: *Stream, bytes: []const u8) usize {
        if (bytes.len == 0) return 0;
        const rc = linux.sendto(s.fd, bytes.ptr, bytes.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
        return switch (linux.errno(rc)) {
            .SUCCESS => rc,
            .AGAIN, .INTR => 0,
            else => blk: {
                // The manager went: nothing more is heard.
                s.close();
                break :blk 0;
            },
        };
    }
};

test "rates played" {
    try std.testing.expect((Play{ .rate = 22050 }).valid());
    try std.testing.expect(!(Play{ .rate = 10 }).valid());
    try std.testing.expect(!(Play{ .rate = 1_000_000 }).valid());
}

test "a stream asked for, and the socket it is answered with" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-sound-test-{d}", .{linux.getpid()}, 0);
    var server = try sys.ipc.Server.listen(std.testing.allocator, path, service, 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    const Opener = struct {
        fn run(at: []const u8, out: *?Stream) void {
            out.* = Stream.openAt(at, .{ .rate = 22050, .latency = .low });
        }
    };
    var opened: ?Stream = null;
    const thread = try std.Thread.spawn(.{}, Opener.run, .{ path, &opened });
    var kept: ?linux.fd_t = null;
    while (kept == null) {
        var fds: [1 + sys.ipc.Server.max_clients]linux.pollfd = undefined;
        const n = server.pollFds(&fds);
        try std.testing.expect(linux.poll(&fds, n, 2000) > 0);
        server.ready(fds[0..n]);
        while (server.next()) |call| {
            var scratch: [64]u8 = undefined;
            var fba: std.heap.FixedBufferAllocator = .init(&scratch);
            const play = try call.frame.as(Play, fba.allocator());
            try std.testing.expectEqualStrings("play", call.frame.name);
            try std.testing.expectEqual(@as(u32, 22050), play.rate);
            try std.testing.expectEqual(Latency.low, play.latency);
            var pair: [2]linux.fd_t = undefined;
            _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &pair));
            server.reply(call, Playing{ .socket = .{ .fd = pair[1] } });
            sys.close(pair[1]);
            kept = pair[0];
        }
    }
    defer sys.close(kept.?);
    thread.join();
    var s = opened orelse return error.NotOpened;
    defer s.close();
    try std.testing.expectEqual(@as(usize, 1), s.write(&.{.{ 3, 4 }}));
    var buf: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), linux.read(kept.?, &buf, buf.len));
    try std.testing.expectEqualSlices(u8, &.{ 3, 0, 4, 0 }, &buf);
}

test "frames reach the other end, little endian" {
    var fds: [2]i32 = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds));
    defer sys.close(fds[1]);
    var s: Stream = .{ .fd = fds[0], .rate = 48000 };
    defer s.close();
    try std.testing.expectEqual(@as(usize, 2), s.write(&.{ .{ 1, -1 }, .{ 256, 0 } }));
    var buf: [8]u8 = undefined;
    const n = linux.read(fds[1], &buf, buf.len);
    try std.testing.expectEqualSlices(u8, &.{ 1, 0, 0xff, 0xff, 0, 1, 0, 0 }, buf[0..n]);
}

test "a stream's socket holds a fifth of a second at 48 kHz, sent as an app sends" {
    var fds: [2]i32 = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0, &fds));
    defer sys.close(fds[0]);
    defer sys.close(fds[1]);
    const size: i32 = send_buffer;
    _ = linux.setsockopt(fds[0], linux.SOL.SOCKET, linux.SO.SNDBUF, std.mem.asBytes(&size), @sizeOf(i32));
    var s: Stream = .{ .fd = fds[0], .rate = 48000 };
    // A decoded frame at a time (as a radio, say, sends).
    const frames: [1152][2]i16 = @splat(.{ 0, 0 });
    var held: usize = 0;
    while (true) {
        const n = s.write(&frames);
        if (n == 0) break;
        held += n;
    }
    try std.testing.expect(held >= 48000 / 5);
}

test "a full socket takes nothing more, and frames sent in part are finished first" {
    var fds: [2]i32 = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds));
    defer sys.close(fds[1]);
    const size: i32 = send_buffer;
    _ = linux.setsockopt(fds[0], linux.SOL.SOCKET, linux.SO.SNDBUF, std.mem.asBytes(&size), @sizeOf(i32));
    var s: Stream = .{ .fd = fds[0], .rate = 48000 };
    defer s.close();
    // As many as audio.Player sends at a time.
    const frames: [512][2]i16 = @splat(.{ 1, 2 });
    var total: usize = 0;
    var rounds: usize = 0;
    while (rounds < 1000) : (rounds += 1) {
        const n = s.write(&frames);
        try std.testing.expect(n <= frames.len);
        total += n;
        if (n == 0) break;
    }
    try std.testing.expect(total > 0 and rounds < 1000);
}
