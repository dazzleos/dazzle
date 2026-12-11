//! SBC, the codec every Bluetooth audio device takes (A2DP's mandatory
//! one): an encoder, of 8 subbands and 16 blocks (128 samples a frame),
//! loudness allocation, in mono or stereo. The analysis filter is the
//! specification's.

const std = @import("std");

pub const subbands = 8;
pub const blocks = 16;
/// The samples (of each channel) in a frame.
pub const frame_samples = subbands * blocks;

pub const Rate = enum(u2) {
    @"16000",
    @"32000",
    @"44100",
    @"48000",

    pub fn hz(r: Rate) u32 {
        return switch (r) {
            .@"16000" => 16000,
            .@"32000" => 32000,
            .@"44100" => 44100,
            .@"48000" => 48000,
        };
    }
};

pub const Mode = enum(u2) { mono, dual, stereo, joint };

/// The specification's prototype filter, for 8 subbands.
const proto = [80]f32{
    0.00000000E+00,  1.56575398E-04,  3.43256425E-04,  5.54620202E-04,  8.23919506E-04,  1.13992507E-03,  1.47640169E-03,  1.78371725E-03,
    2.01182542E-03,  2.10371989E-03,  1.99454554E-03,  1.61656283E-03,  9.02154502E-04,  -1.78805361E-04, -1.64973098E-03, -3.49717454E-03,
    5.65949473E-03,  8.02941163E-03,  1.04584443E-02,  1.27472335E-02,  1.46525263E-02,  1.59045603E-02,  1.62208471E-02,  1.53184106E-02,
    1.29371806E-02,  8.85757540E-03,  2.92408442E-03,  -4.91578024E-03, -1.46404076E-02, -2.61098752E-02, -3.90751381E-02, -5.31873032E-02,
    6.79989431E-02,  8.29847578E-02,  9.75753918E-02,  1.11196689E-01,  1.23264548E-01,  1.33264415E-01,  1.40753505E-01,  1.45389847E-01,
    1.46955068E-01,  1.45389847E-01,  1.40753505E-01,  1.33264415E-01,  1.23264548E-01,  1.11196689E-01,  9.75753918E-02,  8.29847578E-02,
    -6.79989431E-02, -5.31873032E-02, -3.90751381E-02, -2.61098752E-02, -1.46404076E-02, -4.91578024E-03, 2.92408442E-03,  8.85757540E-03,
    1.29371806E-02,  1.53184106E-02,  1.62208471E-02,  1.59045603E-02,  1.46525263E-02,  1.27472335E-02,  1.04584443E-02,  8.02941163E-03,
    -5.65949473E-03, -3.49717454E-03, -1.64973098E-03, -1.78805361E-04, 9.02154502E-04,  1.61656283E-03,  1.99454554E-03,  2.10371989E-03,
    2.01182542E-03,  1.78371725E-03,  1.47640169E-03,  1.13992507E-03,  8.23919506E-04,  5.54620202E-04,  3.43256425E-04,  1.56575398E-04,
};

/// The analysis's cosines: cos((i + 0.5)(k - 4)π/8).
const matrix: [subbands][16]f32 = blk: {
    @setEvalBranchQuota(10000);
    var m: [subbands][16]f32 = undefined;
    for (0..subbands) |i| for (0..16) |k| {
        const a = (@as(f64, @floatFromInt(i)) + 0.5) * (@as(f64, @floatFromInt(k)) - 4) * std.math.pi / 8;
        m[i][k] = @floatCast(@cos(a));
    };
    break :blk m;
};

/// Loudness allocation's offsets, by rate.
const offset8 = [4][8]i8{
    .{ -2, 0, 0, 0, 0, 0, 0, 1 },
    .{ -3, 0, 0, 0, 0, 0, 1, 2 },
    .{ -4, 0, 0, 0, 0, 0, 1, 2 },
    .{ -4, 0, 0, 0, 0, 0, 1, 2 },
};

pub const Encoder = struct {
    rate: Rate = .@"48000",
    /// Mono or stereo.
    mode: Mode = .stereo,
    /// How many bits a block has (2 to 250; 53 is "high quality" stereo).
    bitpool: u8 = 53,
    /// Each channel's last 80 samples, newest first.
    x: [2][80]f32 = @splat(@splat(0)),

    pub fn channels(e: *const Encoder) usize {
        return if (e.mode == .mono) 1 else 2;
    }

    /// The bytes of a frame.
    pub fn frameLen(e: *const Encoder) usize {
        return 4 + 4 * subbands * e.channels() / 8 + (blocks * @as(usize, e.bitpool) + 7) / 8;
    }

    /// A frame of `pcm` (128 frames; the first channel only, in mono),
    /// into `out` (at least `frameLen` bytes); its length.
    pub fn encode(e: *Encoder, pcm: *const [frame_samples][2]i16, out: []u8) usize {
        std.debug.assert(e.mode == .mono or e.mode == .stereo);
        const ch_n = e.channels();
        var sb: [blocks][2][subbands]f32 = undefined;
        for (0..blocks) |blk| for (0..ch_n) |ch| {
            const x = &e.x[ch];
            std.mem.copyBackwards(f32, x[8..], x[0..72]);
            for (0..8) |i| x[7 - i] = @floatFromInt(pcm[blk * 8 + i][ch]);
            var y: [16]f32 = @splat(0);
            for (0..16) |i| {
                var s: f32 = 0;
                for (0..5) |j| s += proto[i + 16 * j] * x[i + 16 * j];
                y[i] = s;
            }
            for (0..subbands) |i| {
                var s: f32 = 0;
                for (0..16) |k| s += matrix[i][k] * y[k];
                sb[blk][ch][i] = s;
            }
        };

        // Scale factors: each subband's samples within ±2^(sf + 1).
        var sf: [2][subbands]u4 = @splat(@splat(0));
        for (0..ch_n) |ch| for (0..subbands) |i| {
            var peak: f32 = 0;
            for (0..blocks) |blk| peak = @max(peak, @abs(sb[blk][ch][i]));
            var f: u4 = 0;
            while (f < 15 and peak >= @as(f32, @floatFromInt(@as(u32, 2) << f))) f += 1;
            sf[ch][i] = f;
        };
        const bits = allocate(&sf, ch_n, e.rate, e.bitpool);

        @memset(out[0..e.frameLen()], 0);
        out[0] = 0x9c;
        out[1] = @as(u8, @intFromEnum(e.rate)) << 6 | 0b11 << 4 | @as(u8, @intFromEnum(e.mode)) << 2 | 0 << 1 | 1;
        out[2] = e.bitpool;
        var w: BitWriter = .{ .buf = out, .bit = 32 };
        for (0..ch_n) |ch| for (0..subbands) |i| w.put(sf[ch][i], 4);
        out[3] = crc8(out[1..3], out[4..][0 .. 4 * subbands * ch_n / 8]);
        for (0..blocks) |blk| for (0..ch_n) |ch| for (0..subbands) |i| {
            const b = bits[ch][i];
            if (b == 0) continue;
            const levels: f32 = @floatFromInt((@as(u32, 1) << b) - 1);
            const scale: f32 = @floatFromInt(@as(u32, 2) << sf[ch][i]);
            const q = @floor((sb[blk][ch][i] / scale + 1) * levels / 2);
            w.put(@intFromFloat(std.math.clamp(q, 0, levels)), b);
        };
        return (w.bit + 7) / 8;
    }
};

/// The bits each subband's samples have, as loudness allocation gives
/// them (for stereo, both channels' together).
fn allocate(sf: *const [2][subbands]u4, ch_n: usize, rate: Rate, bitpool: u8) [2][subbands]u5 {
    var need: [2][subbands]i32 = undefined;
    var max_need: i32 = 0;
    for (0..ch_n) |ch| for (0..subbands) |i| {
        const f: i32 = sf[ch][i];
        need[ch][i] = if (f == 0) -5 else blk: {
            const loud = f - offset8[@intFromEnum(rate)][i];
            break :blk if (loud > 0) @divTrunc(loud, 2) else loud;
        };
        max_need = @max(max_need, need[ch][i]);
    };
    const pool: i32 = bitpool;
    var count: i32 = 0;
    var slices: i32 = 0;
    var slice = max_need + 1;
    while (true) {
        slice -= 1;
        count += slices;
        slices = 0;
        for (0..ch_n) |ch| for (0..subbands) |i| {
            const n = need[ch][i];
            if (n > slice + 1 and n < slice + 16) {
                slices += 1;
            } else if (n == slice + 1) slices += 2;
        };
        if (count + slices >= pool) break;
    }
    if (count + slices == pool) {
        count += slices;
        slice -= 1;
    }
    var bits: [2][subbands]u5 = @splat(@splat(0));
    for (0..ch_n) |ch| for (0..subbands) |i| {
        const n = need[ch][i];
        bits[ch][i] = if (n < slice + 2) 0 else @intCast(@min(n - slice, 16));
    };
    // What is left: first to those given some (and to those just short),
    // then to any, lowest subbands first, the channels in turn.
    var pass: u8 = 0;
    while (pass < 2) : (pass += 1) {
        var i: usize = 0;
        while (count < pool and i < subbands) : (i += 1) for (0..ch_n) |ch| {
            if (count >= pool) break;
            const b = &bits[ch][i];
            if (pass == 0) {
                if (b.* >= 2 and b.* < 16) {
                    b.* += 1;
                    count += 1;
                } else if (need[ch][i] == slice + 1 and pool > count + 1) {
                    b.* = 2;
                    count += 2;
                }
            } else if (b.* < 16) {
                b.* += 1;
                count += 1;
            }
        };
    }
    return bits;
}

const BitWriter = struct {
    buf: []u8,
    bit: usize,

    fn put(w: *BitWriter, value: u32, n: u5) void {
        var i: u5 = n;
        while (i > 0) {
            i -= 1;
            if (value >> i & 1 != 0) w.buf[w.bit / 8] |= @as(u8, 0x80) >> @intCast(w.bit % 8);
            w.bit += 1;
        }
    }
};

/// The frame's check: of its second and third bytes, then the scale factors.
fn crc8(header: []const u8, factors: []const u8) u8 {
    var crc: u8 = 0x0f;
    for ([_][]const u8{ header, factors }) |part| for (part) |byte| {
        crc ^= byte;
        for (0..8) |_| crc = if (crc & 0x80 != 0) crc << 1 ^ 0x1d else crc << 1;
    };
    return crc;
}

const testing = std.testing;

test "a frame of SBC: its header, length and check" {
    var e: Encoder = .{};
    var pcm: [frame_samples][2]i16 = undefined;
    for (&pcm, 0..) |*f, i| {
        const t: f32 = @floatFromInt(i);
        f.* = .{ @intFromFloat(@sin(t * 0.1) * 12000), @intFromFloat(@sin(t * 0.03) * 8000) };
    }
    var out: [512]u8 = undefined;
    const n = e.encode(&pcm, &out);
    try testing.expectEqual(e.frameLen(), n);
    try testing.expectEqual(@as(usize, 118), n);
    try testing.expectEqualSlices(u8, &.{ 0x9c, 0xf9, 53 }, out[0..3]);
    try testing.expectEqual(crc8(out[1..3], out[4..12]), out[3]);
}

test "loudness allocation spends the whole bitpool" {
    var sf: [2][subbands]u4 = .{ .{ 9, 8, 7, 6, 5, 4, 3, 2 }, .{ 8, 8, 6, 6, 4, 4, 2, 0 } };
    for ([_]u8{ 20, 35, 53 }) |pool| {
        const bits = allocate(&sf, 2, .@"48000", pool);
        var sum: u32 = 0;
        for (bits) |ch| for (ch) |b| {
            sum += b;
        };
        try testing.expectEqual(@as(u32, pool), sum);
    }
    try testing.expectEqual(@as(u5, 0), allocate(&sf, 2, .@"48000", 53)[1][7]);
}

test "the same block in, the same frame out, mono" {
    var a: Encoder = .{ .mode = .mono, .bitpool = 31 };
    var b: Encoder = .{ .mode = .mono, .bitpool = 31 };
    var pcm: [frame_samples][2]i16 = @splat(.{ 1000, 0 });
    var x: [256]u8 = undefined;
    var y: [256]u8 = undefined;
    const n = a.encode(&pcm, &x);
    try testing.expectEqual(@as(usize, 4 + 4 + 62), n);
    try testing.expectEqualSlices(u8, x[0..n], y[0..b.encode(&pcm, &y)]);
}
