//! Playing sound: through the sound manager, which init runs (see
//! src/init/sound.zig), so that apps play at once, each its own stream,
//! mixed. The manager alone opens the sound card; it follows the sound
//! settings (the output, the volume, muting) and makes each stream the
//! card's rate.
//!
//! An app connects to /os/sockets/sound and sends a line,
//!
//!     play <rate>
//!
//! then its sound: stereo frames, 16 bit little endian, at that rate.
//! Nothing is answered. It is heard soon after (the card's buffer is a
//! few hundredths of a second); an app ahead of it waits, its socket
//! full, so what it sends is never far ahead of what is heard. Hanging up
//! ends the stream (what was sent is played out).

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");

pub const socket_path = "/os/sockets/sound";

/// The longest a "play" line is.
pub const max_line = 32;

/// What an app's socket holds, at most, waiting for the manager (with its
/// own buffer, how far ahead of what is heard an app can be).
const send_buffer = 4096;

/// The rate in a "play" line, or null if it is not one.
pub fn parsePlay(line: []const u8) ?u32 {
    const rest = std.mem.trimEnd(u8, line, "\r\n");
    if (!std.mem.startsWith(u8, rest, "play ")) return null;
    const rate = std.fmt.parseInt(u32, rest["play ".len..], 10) catch return null;
    return if (rate >= 4000 and rate <= 192_000) rate else null;
}

/// A stream of sound to the manager.
pub const Stream = struct {
    fd: linux.fd_t,
    /// Its frames' rate.
    rate: u32,
    /// The bytes of a frame sent in part (the rest still to send).
    partial: [4]u8 = undefined,
    partial_len: u8 = 0,

    /// A stream at `rate` (frames a second), or null if the manager cannot
    /// be reached.
    pub fn open(rate: u32) ?Stream {
        return openAt(socket_path, rate);
    }

    pub fn openAt(path: []const u8, rate: u32) ?Stream {
        const fd: linux.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)) catch return null);
        var addr: linux.sockaddr.un = .{ .path = @splat(0) };
        if (path.len >= addr.path.len) {
            sys.close(fd);
            return null;
        }
        @memcpy(addr.path[0..path.len], path);
        const size: i32 = send_buffer;
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.SNDBUF, std.mem.asBytes(&size), @sizeOf(i32));
        _ = sys.check(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) catch {
            sys.close(fd);
            return null;
        };
        var line: [max_line]u8 = undefined;
        const text = std.fmt.bufPrint(&line, "play {d}\n", .{rate}) catch unreachable;
        _ = sys.check(linux.sendto(fd, text.ptr, text.len, linux.MSG.NOSIGNAL, null, 0)) catch {
            sys.close(fd);
            return null;
        };
        return .{ .fd = fd, .rate = rate };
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
        s.* = open(rate) orelse .{ .fd = -1, .rate = rate };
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

test "play lines" {
    try std.testing.expectEqual(@as(?u32, 22050), parsePlay("play 22050\n"));
    try std.testing.expect(parsePlay("play 10\n") == null);
    try std.testing.expect(parsePlay("record 48000\n") == null);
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
