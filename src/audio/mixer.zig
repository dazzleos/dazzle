//! Mixing the apps' sound (the sound manager's, see stream.zig): each
//! app's frames wait in a `Source`, at the app's rate, and are made the
//! device's rate (linearly) as they are mixed.

const std = @import("std");

/// Frames a source holds (about 20 ms at 48 kHz): an app can be no
/// further ahead of what is heard than this, its socket's buffer and the
/// card's.
pub const ring_frames = 1024;

pub const Source = struct {
    /// The app's rate.
    rate: u32,
    ring: [ring_frames][2]i16 = undefined,
    head: usize = 0,
    len: usize = 0,
    /// Where it is between the next frame and the one after (16.16).
    frac: u32 = 0,
    /// No more is coming: its last frame is played too (otherwise the
    /// last is kept until the next comes, to blend with).
    ended: bool = false,

    pub fn room(s: *const Source) usize {
        return ring_frames - s.len;
    }

    /// Adds `frames` (as many as there is room for); how many.
    pub fn push(s: *Source, frames: []const [2]i16) usize {
        const n = @min(frames.len, s.room());
        for (frames[0..n], 0..) |f, i| s.ring[(s.head + s.len + i) % ring_frames] = f;
        s.len += n;
        return n;
    }

    fn at(s: *const Source, i: usize) [2]i16 {
        return s.ring[(s.head + i) % ring_frames];
    }

    /// Adds its frames, made `out_rate`, to `out` (from its start); how
    /// many it had (the rest of `out` is left as it was).
    pub fn mixInto(s: *Source, out: [][2]i32, out_rate: u32) usize {
        const step: u64 = if (s.rate == out_rate or s.rate == 0 or out_rate == 0) 1 << 16 else (@as(u64, s.rate) << 16) / out_rate;
        // The frame after the last is needed to blend with, unless it is
        // the end.
        const usable = if (s.ended) s.len else s.len -| 1;
        var pos: u64 = s.frac;
        var n: usize = 0;
        while (n < out.len) : (n += 1) {
            const i: usize = @intCast(pos >> 16);
            if (i >= usable) break;
            const a = s.at(i);
            const b = if (i + 1 < s.len) s.at(i + 1) else a;
            const w: i32 = @intCast(pos & 0xffff);
            inline for (0..2) |c| out[n][c] += (@as(i32, a[c]) * (65536 - w) + @as(i32, b[c]) * w) >> 16;
            pos += step;
        }
        const used: usize = @intCast(@min(pos >> 16, s.len));
        s.head = (s.head + used) % ring_frames;
        s.len -= used;
        s.frac = @intCast(pos - (@as(u64, used) << 16));
        if (s.len == 0) s.frac = 0;
        return n;
    }
};

/// `mixed`, made 16-bit (clipped).
pub fn clip(mixed: []const [2]i32, out: [][2]i16) void {
    for (mixed, out[0..mixed.len]) |m, *o| {
        inline for (0..2) |c| o[c] = @intCast(std.math.clamp(m[c], std.math.minInt(i16), std.math.maxInt(i16)));
    }
}

const testing = std.testing;

test "a source at the device's rate is mixed as it is" {
    var s: Source = .{ .rate = 48000 };
    _ = s.push(&.{ .{ 1, -1 }, .{ 2, -2 }, .{ 3, -3 } });
    var out: [4][2]i32 = @splat(.{ 0, 0 });
    // The last is kept to blend with what comes next.
    try testing.expectEqual(@as(usize, 2), s.mixInto(&out, 48000));
    try testing.expectEqual([2]i32{ 2, -2 }, out[1]);
    try testing.expectEqual(@as(usize, 1), s.len);
    s.ended = true;
    out = @splat(.{ 0, 0 });
    try testing.expectEqual(@as(usize, 1), s.mixInto(&out, 48000));
    try testing.expectEqual([2]i32{ 3, -3 }, out[0]);
}

test "a source at half the rate is blended up to it" {
    var s: Source = .{ .rate = 24000, .ended = true };
    _ = s.push(&.{ .{ 0, 0 }, .{ 1000, -1000 }, .{ 2000, -2000 } });
    var out: [8][2]i32 = @splat(.{ 0, 0 });
    const n = s.mixInto(&out, 48000);
    try testing.expectEqual(@as(usize, 6), n);
    try testing.expectEqual([2]i32{ 500, -500 }, out[1]);
    try testing.expectEqual([2]i32{ 1000, -1000 }, out[2]);
    try testing.expectEqual(@as(usize, 0), s.len);
}

test "two sources add, and clip" {
    var a: Source = .{ .rate = 48000, .ended = true };
    var b: Source = .{ .rate = 48000, .ended = true };
    _ = a.push(&.{ .{ 30000, 100 }, .{ 10, 10 } });
    _ = b.push(&.{ .{ 30000, 200 }, .{ 20, 20 } });
    var mixed: [2][2]i32 = @splat(.{ 0, 0 });
    _ = a.mixInto(&mixed, 48000);
    _ = b.mixInto(&mixed, 48000);
    var out: [2][2]i16 = undefined;
    clip(&mixed, &out);
    try testing.expectEqual([2]i16{ 32767, 300 }, out[0]);
    try testing.expectEqual([2]i16{ 30, 30 }, out[1]);
}

test "a full source takes no more" {
    var s: Source = .{ .rate = 48000 };
    const many: [ring_frames + 10][2]i16 = @splat(.{ 1, 1 });
    try testing.expectEqual(@as(usize, ring_frames), s.push(&many));
    try testing.expectEqual(@as(usize, 0), s.room());
}
