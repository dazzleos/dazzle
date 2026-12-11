//! MP3 (MPEG-1, MPEG-2 and MPEG-2.5 Audio Layer III) decoding: a frame at
//! a time (`Decoder.decodeFrame`, frames found with `Header` and
//! `findFrame`), into stereo 16 bit PCM (mono is given to both sides).
//!
//! Made to be quick on a Pi Zero (an ARM11, whose floating point is
//! scalar): what is silent is skipped (the subbands above a granule's last
//! sound, in the inverse MDCT), the inverse MDCT uses its symmetries (half
//! the work), and the synthesis filterbank's matrixing is a fast 32 point
//! DCT (80 multiplies where it was 2048).

const std = @import("std");

/// The most frames (samples of each channel) a frame decodes to.
pub const max_samples = 1152;

pub const Version = enum { mpeg1, mpeg2, mpeg25 };
pub const Mode = enum(u2) { stereo = 0, joint_stereo = 1, dual_channel = 2, mono = 3 };

/// A frame's header (its first 4 bytes).
pub const Header = struct {
    version: Version,
    /// Kilobits a second.
    bitrate: u16,
    sample_rate: u32,
    /// Which of the nine sample rates (for the band tables).
    rate_index: u4,
    padding: bool,
    crc: bool,
    mode: Mode,
    mode_extension: u2,

    /// The header at `b`, or null if it is not one this decodes (another
    /// layer, free format, a reserved value).
    pub fn parse(b: []const u8) ?Header {
        if (b.len < 4) return null;
        if (b[0] != 0xff or b[1] & 0xe0 != 0xe0) return null;
        const version: Version = switch ((b[1] >> 3) & 3) {
            0 => .mpeg25,
            2 => .mpeg2,
            3 => .mpeg1,
            else => return null,
        };
        // Layer III only.
        if ((b[1] >> 1) & 3 != 1) return null;
        const bitrate_index = b[2] >> 4;
        const rate_bits = (b[2] >> 2) & 3;
        if (bitrate_index == 0 or bitrate_index == 15 or rate_bits == 3) return null;
        const rate_index: u4 = @intCast(rate_bits + @as(u4, switch (version) {
            .mpeg1 => 0,
            .mpeg2 => 3,
            .mpeg25 => 6,
        }));
        return .{
            .version = version,
            .bitrate = if (version == .mpeg1) bitrates_mpeg1[bitrate_index] else bitrates_mpeg2[bitrate_index],
            .sample_rate = sample_rates[rate_index],
            .rate_index = rate_index,
            .padding = (b[2] >> 1) & 1 == 1,
            .crc = b[1] & 1 == 0,
            .mode = @enumFromInt(b[3] >> 6),
            .mode_extension = @intCast((b[3] >> 4) & 3),
        };
    }

    /// The frame's length in bytes (its header's included).
    pub fn frameLen(h: Header) usize {
        const per: u32 = if (h.version == .mpeg1) 144_000 else 72_000;
        return per * h.bitrate / h.sample_rate + @intFromBool(h.padding);
    }

    /// Samples (of each channel) the frame decodes to.
    pub fn samples(h: Header) usize {
        return if (h.version == .mpeg1) 1152 else 576;
    }

    pub fn channels(h: Header) u2 {
        return if (h.mode == .mono) 1 else 2;
    }

    fn granules(h: Header) u2 {
        return if (h.version == .mpeg1) 2 else 1;
    }

    fn sideInfoLen(h: Header) usize {
        return if (h.version == .mpeg1)
            (if (h.mode == .mono) 17 else 32)
        else
            (if (h.mode == .mono) 9 else 17);
    }
};

const bitrates_mpeg1 = [15]u16{ 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 };
const bitrates_mpeg2 = [15]u16{ 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 };
const sample_rates = [9]u32{ 44100, 48000, 32000, 22050, 24000, 16000, 11025, 12000, 8000 };

/// Where the next frame in `bytes` starts: a header whose frame is
/// followed by another's header (or by the end of `bytes`, if all of it is
/// there), so that sound that merely looks like a header is passed over.
/// Null if there is none yet.
pub fn findFrame(bytes: []const u8) ?usize {
    var i: usize = 0;
    while (i + 4 <= bytes.len) : (i += 1) {
        const h = Header.parse(bytes[i..]) orelse continue;
        const next = i + h.frameLen();
        if (next + 4 > bytes.len) {
            // Not enough to check the next: taken if the frame is whole.
            if (next <= bytes.len) return i;
            // Wait for more (unless there is a later candidate that can
            // be checked: there cannot be, past this one's end).
            return null;
        }
        const n = Header.parse(bytes[next..]) orelse continue;
        if (n.version == h.version and n.sample_rate == h.sample_rate) return i;
    }
    return null;
}

pub const Error = error{ BadFrame, BadData };

pub const Decoder = struct {
    /// Main data of the frames before (the bit reservoir), and this one's
    /// after it.
    main: [max_reservoir + max_frame]u8 = undefined,
    main_len: usize = 0,
    /// Each channel's half of the last inverse MDCT, for the next.
    overlap: [2][32][18]f32 = @splat(@splat(@splat(0))),
    synth: [2]Synthesis = .{ .{}, .{} },

    const max_reservoir = 511;
    const max_frame = 1441;

    /// Decodes the frame `frame` (one whole frame, from its header) into
    /// `out`; returns how many samples (`Header.samples`). A frame whose
    /// bit reservoir is not here (the first after a seek or a gap) is
    /// silence.
    pub fn decodeFrame(d: *Decoder, frame: []const u8, out: *[max_samples][2]i16) Error!usize {
        const h = Header.parse(frame) orelse return error.BadFrame;
        if (frame.len < h.frameLen()) return error.BadFrame;
        fillPow43();
        const side_at: usize = if (h.crc) 6 else 4;
        const main_at = side_at + h.sideInfoLen();
        if (main_at > h.frameLen()) return error.BadFrame;
        var side = readSideInfo(h, frame[side_at..main_at]) orelse return error.BadFrame;

        // The main data: some from the frames before, then this one's.
        const this = frame[main_at..h.frameLen()];
        const have = d.main_len;
        @memcpy(d.main[have..][0..this.len], this);
        d.main_len += this.len;
        defer d.keepReservoir();
        const n = h.samples();
        if (side.main_data_begin > have) {
            @memset(out[0..n], .{ 0, 0 });
            return n;
        }
        var br: BitReader = .{ .data = d.main[have - side.main_data_begin .. d.main_len] };

        const channels = h.channels();
        var xr: [2][576]f32 = undefined;
        // Per channel, where the sound ends (lines after are zero).
        var ends: [2]usize = undefined;
        var scalefactors: [2]Scalefactors = .{ .{}, .{} };
        for (0..h.granules()) |gr| {
            for (0..channels) |ch| {
                const g = &side.granules[gr][ch];
                const start = br.pos;
                const previous = scalefactors[ch];
                scalefactors[ch] = readScalefactors(h, g, &br, ch, if (gr == 1) side.scfsi[ch] else 0, previous);
                ends[ch] = readSpectrum(h, g, &scalefactors[ch], &br, start + g.part2_3_length, &xr[ch]);
                br.pos = start + g.part2_3_length;
            }
            if (h.mode == .joint_stereo and channels == 2) stereo(h, &side.granules[gr], &scalefactors[1], &xr, &ends);
            for (0..channels) |ch| {
                const g = &side.granules[gr][ch];
                var bands: [32][18]f32 = undefined;
                reorderAndAlias(h, g, &xr[ch], ends[ch], &bands);
                const used = @min(32, (ends[ch] + 17) / 18 + 1);
                d.hybrid(g, &bands, used, ch);
                d.synth[ch].run(&bands, out[gr * 576 ..][0..576], ch);
            }
            if (channels == 1) for (out[gr * 576 ..][0..576]) |*s| {
                s[1] = s[0];
            };
        }
        return n;
    }

    /// The last of the main data kept for the next frame.
    fn keepReservoir(d: *Decoder) void {
        const keep = @min(d.main_len, max_reservoir);
        std.mem.copyForwards(u8, d.main[0..keep], d.main[d.main_len - keep .. d.main_len]);
        d.main_len = keep;
    }

    /// The inverse MDCT of each subband (of the first `used`; the rest are
    /// silent), windowed, overlapped with the last, and every other sample
    /// of the odd subbands inverted: `bands` becomes 18 time samples of
    /// each subband.
    fn hybrid(d: *Decoder, g: *const Granule, bands: *[32][18]f32, used: usize, ch: usize) void {
        for (bands, 0..) |*band, sb| {
            const ov = &d.overlap[ch][sb];
            if (sb >= used) {
                band.* = ov.*;
                ov.* = @splat(0);
            } else {
                var raw: [36]f32 = undefined;
                const block_type: u2 = if (g.mixed and sb < 2) 0 else g.block_type;
                if (block_type == 2) imdctShort(band, &raw) else imdctLong(band, &raw, block_type);
                for (band, ov, raw[0..18], raw[18..36]) |*o, *v, r0, r1| {
                    o.* = r0 + v.*;
                    v.* = r1;
                }
            }
            if (sb % 2 == 1) {
                var i: usize = 1;
                while (i < 18) : (i += 2) band[i] = -band[i];
            }
        }
    }
};

// --- Side information ---------------------------------------------------------

const Granule = struct {
    part2_3_length: usize = 0,
    big_values: u16 = 0,
    global_gain: u8 = 0,
    scalefac_compress: u16 = 0,
    block_type: u2 = 0,
    mixed: bool = false,
    table_select: [3]u5 = .{ 0, 0, 0 },
    subblock_gain: [3]u3 = .{ 0, 0, 0 },
    region0_count: u4 = 0,
    region1_count: u3 = 0,
    preflag: bool = false,
    scalefac_scale: bool = false,
    count1_table_b: bool = false,
};

const SideInfo = struct {
    main_data_begin: usize,
    scfsi: [2]u4 = .{ 0, 0 },
    granules: [2][2]Granule = @splat(@splat(.{})),
};

fn readSideInfo(h: Header, bytes: []const u8) ?SideInfo {
    var br: BitReader = .{ .data = bytes };
    const mpeg1 = h.version == .mpeg1;
    const channels = h.channels();
    var s: SideInfo = .{ .main_data_begin = br.read(if (mpeg1) 9 else 8) };
    br.skip(if (mpeg1) (if (channels == 1) 5 else 3) else (if (channels == 1) 1 else 2));
    if (mpeg1) for (0..channels) |ch| {
        s.scfsi[ch] = @intCast(br.read(4));
    };
    for (0..h.granules()) |gr| for (0..channels) |ch| {
        const g = &s.granules[gr][ch];
        g.part2_3_length = br.read(12);
        g.big_values = @intCast(br.read(9));
        if (g.big_values > 288) return null;
        g.global_gain = @intCast(br.read(8));
        g.scalefac_compress = @intCast(br.read(if (mpeg1) 4 else 9));
        if (br.read(1) == 1) {
            g.block_type = @intCast(br.read(2));
            if (g.block_type == 0) return null;
            g.mixed = br.read(1) == 1;
            for (g.table_select[0..2]) |*t| t.* = @intCast(br.read(5));
            for (&g.subblock_gain) |*sg| sg.* = @intCast(br.read(3));
            // Implied: the first region ends at the 36th line (see
            // `readSpectrum`), the second covers the rest.
            g.region0_count = if (g.block_type == 2 and !g.mixed) 8 else 7;
            g.region1_count = 7;
        } else {
            for (&g.table_select) |*t| t.* = @intCast(br.read(5));
            g.region0_count = @intCast(br.read(4));
            g.region1_count = @intCast(br.read(3));
        }
        if (mpeg1) g.preflag = br.read(1) == 1;
        g.scalefac_scale = br.read(1) == 1;
        g.count1_table_b = br.read(1) == 1;
    };
    return s;
}

// --- Scalefactors -------------------------------------------------------------

const Scalefactors = struct {
    long: [22]u8 = @splat(0),
    short: [13][3]u8 = @splat(@splat(0)),
};

const slen_table = [2][16]u8{
    .{ 0, 0, 0, 0, 3, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4 },
    .{ 0, 1, 2, 3, 0, 1, 2, 3, 1, 2, 3, 1, 2, 3, 2, 3 },
};

/// How many scalefactors each of the four parts has (MPEG-2): by how
/// scalefac_compress is split, then for long, short and mixed blocks.
const lsf_counts = [6][3][4]u8{
    .{ .{ 6, 5, 5, 5 }, .{ 9, 9, 9, 9 }, .{ 6, 9, 9, 9 } },
    .{ .{ 6, 5, 7, 3 }, .{ 9, 9, 12, 6 }, .{ 6, 9, 12, 6 } },
    .{ .{ 11, 10, 0, 0 }, .{ 18, 18, 0, 0 }, .{ 15, 18, 0, 0 } },
    .{ .{ 7, 7, 7, 0 }, .{ 12, 12, 12, 0 }, .{ 6, 15, 12, 0 } },
    .{ .{ 6, 6, 6, 3 }, .{ 12, 9, 9, 6 }, .{ 6, 12, 9, 6 } },
    .{ .{ 8, 8, 5, 0 }, .{ 15, 12, 9, 0 }, .{ 6, 18, 9, 0 } },
};

fn readScalefactors(h: Header, g: *Granule, br: *BitReader, ch: usize, scfsi: u4, previous: Scalefactors) Scalefactors {
    var sf: Scalefactors = .{};
    const long_end = longEnd(h, g);
    if (h.version == .mpeg1) {
        const slen1 = slen_table[0][g.scalefac_compress];
        const slen2 = slen_table[1][g.scalefac_compress];
        if (g.block_type == 2) {
            for (0..long_end) |sfb| sf.long[sfb] = @intCast(br.read(slen1));
            const first: usize = if (g.mixed) 3 else 0;
            for (first..12) |sfb| for (&sf.short[sfb]) |*v| {
                v.* = @intCast(br.read(if (sfb < 6) slen1 else slen2));
            };
        } else {
            const parts = [_][2]u8{ .{ 0, 6 }, .{ 6, 11 }, .{ 11, 16 }, .{ 16, 21 } };
            for (parts, 0..) |p, i| {
                const reuse = (scfsi >> @intCast(3 - i)) & 1 == 1;
                for (p[0]..p[1]) |sfb| sf.long[sfb] = if (reuse) previous.long[sfb] else @intCast(br.read(if (sfb < 11) slen1 else slen2));
            }
        }
        return sf;
    }

    // MPEG-2: scalefac_compress says how many bits each part's take.
    const kind: usize = if (g.block_type == 2) (if (g.mixed) 2 else 1) else 0;
    var slen: [4]u8 = undefined;
    var split: usize = undefined;
    var c: u16 = g.scalefac_compress;
    if (h.mode == .joint_stereo and h.mode_extension & 1 == 1 and ch == 1) {
        c >>= 1;
        if (c < 180) {
            slen = .{ @intCast(c / 36), @intCast(c % 36 / 6), @intCast(c % 6), 0 };
            split = 3;
        } else if (c < 244) {
            c -= 180;
            slen = .{ @intCast(c / 16), @intCast(c % 16 / 4), @intCast(c % 4), 0 };
            split = 4;
        } else {
            c -= 244;
            slen = .{ @intCast(c / 3), @intCast(c % 3), 0, 0 };
            split = 5;
        }
    } else if (c < 400) {
        slen = .{ @intCast(c / 80), @intCast(c / 16 % 5), @intCast(c % 16 / 4), @intCast(c % 4) };
        split = 0;
    } else if (c < 500) {
        c -= 400;
        slen = .{ @intCast(c / 20), @intCast(c / 4 % 5), @intCast(c % 4), 0 };
        split = 1;
    } else {
        c -= 500;
        slen = .{ @intCast(c / 3), @intCast(c % 3), 0, 0 };
        split = 2;
        g.preflag = true;
    }
    var values: [40]u8 = @splat(0);
    var n: usize = 0;
    for (lsf_counts[split][kind], slen) |count, bits| {
        for (0..count) |_| {
            values[n] = @intCast(br.read(bits));
            n += 1;
        }
    }
    // Long bands first (all of them, or a mixed block's), then the short
    // bands' three windows.
    var i: usize = 0;
    if (g.block_type == 2) {
        for (0..long_end) |sfb| {
            sf.long[sfb] = values[i];
            i += 1;
        }
        const first: usize = if (g.mixed) 3 else 0;
        for (first..12) |sfb| for (&sf.short[sfb]) |*v| {
            v.* = values[i];
            i += 1;
        };
    } else for (0..21) |sfb| {
        sf.long[sfb] = values[sfb];
    }
    return sf;
}

/// How many long bands a granule has: all, or a mixed block's first (the
/// first 36 lines), or none.
fn longEnd(h: Header, g: *const Granule) usize {
    if (g.block_type != 2) return 22;
    if (!g.mixed) return 0;
    var lines: usize = 0;
    for (band_long[h.rate_index], 0..) |w, sfb| {
        if (lines >= 36) return sfb;
        lines += w;
    }
    return 22;
}

// --- The spectrum -------------------------------------------------------------

/// Reads the granule's Huffman coded values (until bit `end`), requantized
/// into `xr`; returns where its sound ends (the lines after are zero).
fn readSpectrum(h: Header, g: *const Granule, sf: *const Scalefactors, br: *BitReader, end: usize, xr: *[576]f32) usize {
    var is: [576]i32 = @splat(0);
    const bands = &band_long[h.rate_index];
    // The big values' regions.
    var region1: usize = undefined;
    var region2: usize = undefined;
    if (g.block_type != 0) {
        // Implied: a short block's first region is its first 36 lines (72
        // at 8 kHz); a start or stop block's, its first 8 long bands.
        region1 = if (g.block_type != 2) bandStart(bands, 8) else if (h.rate_index == 8) 72 else 36;
        region2 = 576;
    } else {
        region1 = bandStart(bands, @as(usize, g.region0_count) + 1);
        region2 = bandStart(bands, @as(usize, g.region0_count) + g.region1_count + 2);
    }
    const big_end: usize = @min(576, @as(usize, g.big_values) * 2);
    var i: usize = 0;
    while (i < big_end) : (i += 2) {
        const region: usize = if (i < region1) 0 else if (i < region2) 1 else 2;
        const t = g.table_select[region];
        const info = huffman_info[t];
        if (info.table == 0) continue;
        const pair = decodePair(br, info.table - 1);
        is[i] = bigValue(br, pair >> 4, info.linbits);
        is[i + 1] = bigValue(br, pair & 15, info.linbits);
    }
    // The count1 region: quadruples of 0, 1 and -1.
    var last = i;
    while (i + 4 <= 576 and br.pos < end) {
        const quad = if (g.count1_table_b) @as(u4, @intCast(br.read(4))) ^ 15 else decodeQuadA(br);
        var q: [4]i32 = undefined;
        inline for (0..4) |k| {
            q[k] = 0;
            if ((quad >> (3 - k)) & 1 == 1) q[k] = if (br.read(1) == 1) -1 else 1;
        }
        // Read past the end: the last quadruple is not one.
        if (br.pos > end) break;
        is[i..][0..4].* = q;
        i += 4;
        last = i;
    }
    while (last > 0 and is[last - 1] == 0) last -= 1;

    // Requantized: |is|^(4/3), times 2 to the power of its gain.
    @memset(xr, 0);
    const scale_shift: i32 = if (g.scalefac_scale) 4 else 2;
    const base: i32 = @as(i32, g.global_gain) - 210;
    const long_end = longEnd(h, g);
    var line: usize = 0;
    for (0..long_end) |sfb| {
        const width = bands[sfb];
        const pre: i32 = if (g.preflag) pretab[sfb] else 0;
        const e = base - scale_shift * (@as(i32, sf.long[sfb]) + pre);
        requantize(is[line..][0..width], xr[line..][0..width], e);
        line += width;
        if (line >= last) return last;
    }
    if (g.block_type == 2) {
        const shorts = &band_short[h.rate_index];
        var sfb: usize = if (g.mixed) 3 else 0;
        while (sfb < 13) : (sfb += 1) {
            const width = shorts[sfb];
            for (0..3) |w| {
                const sfv: i32 = if (sfb < 12) sf.short[sfb][w] else 0;
                const e = base - 8 * @as(i32, g.subblock_gain[w]) - scale_shift * sfv;
                const n = @min(width, 576 - line);
                requantize(is[line..][0..n], xr[line..][0..n], e);
                line += n;
            }
            if (line >= last) break;
        }
    }
    return last;
}

fn bandStart(bands: *const [22]u8, sfb: usize) usize {
    var at: usize = 0;
    for (bands[0..@min(sfb, 22)]) |w| at += w;
    return @min(at, 576);
}

fn bigValue(br: *BitReader, v: u8, linbits: u4) i32 {
    if (v == 0) return 0;
    var x: i32 = v;
    if (v == 15 and linbits > 0) x += @intCast(br.read(linbits));
    return if (br.read(1) == 1) -x else x;
}

fn requantize(is: []const i32, xr: []f32, e: i32) void {
    const gain = pow2Quarter(e);
    for (is, xr) |v, *x| {
        if (v == 0) continue;
        const a: usize = @min(@abs(v), pow43.len - 1);
        x.* = if (v < 0) -pow43[a] * gain else pow43[a] * gain;
    }
}

/// 2^(e/4).
fn pow2Quarter(e: i32) f32 {
    const whole = @divFloor(e, 4);
    const frac: usize = @intCast(e - whole * 4);
    return std.math.ldexp(quarter_powers[frac], whole);
}

const quarter_powers = [4]f32{ 1.0, 1.189207115, 1.414213562, 1.681792831 };

const pretab = [22]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 3, 2, 0 };

/// |x|^(4/3), for every value a frame can have (15 plus 13 bits): filled
/// in by the first decoder (`fillPow43`).
var pow43: [8207]f32 = undefined;
/// Decoders on two threads at once may both fill it: with the same values.
var pow43_filled: std.atomic.Value(bool) = .init(false);

fn fillPow43() void {
    if (pow43_filled.load(.acquire)) return;
    for (&pow43, 0..) |*v, i| v.* = @floatCast(std.math.pow(f64, @floatFromInt(i), 4.0 / 3.0));
    pow43_filled.store(true, .release);
}

// --- Stereo -------------------------------------------------------------------

const sqrt_half: f32 = 0.70710678118654752;

fn stereo(h: Header, g: *const [2]Granule, sf_right: *const Scalefactors, xr: *[2][576]f32, ends: *[2]usize) void {
    const mid_side = h.mode_extension & 2 != 0;
    const intensity = h.mode_extension & 1 != 0;
    // Intensity stereo: above the right channel's last sound, the right
    // is the left, panned by its scalefactor.
    var is_from: usize = 576;
    if (intensity) {
        const g1 = &g[1];
        is_from = ends[1];
        if (g1.block_type == 2) {
            intensityShort(h, g1, sf_right, xr);
        } else {
            // From the long band the right's sound ends in.
            const bands = &band_long[h.rate_index];
            var line: usize = 0;
            var sfb: usize = 0;
            while (sfb < 22 and line + bands[sfb] <= ends[1]) : (sfb += 1) line += bands[sfb];
            if (line < ends[1]) {
                line += bands[sfb];
                sfb += 1;
            }
            is_from = line;
            while (sfb < 22) : (sfb += 1) {
                const width = bands[sfb];
                const pos = sf_right.long[if (sfb == 21) 20 else sfb];
                intensityBand(h, g1, pos, xr[0][line..][0..width], xr[1][line..][0..width]);
                line += width;
            }
        }
    }
    if (mid_side) {
        const n = @min(@max(ends[0], ends[1]), is_from);
        for (xr[0][0..n], xr[1][0..n]) |*m, *s| {
            const a = m.*;
            const b = s.*;
            m.* = (a + b) * sqrt_half;
            s.* = (a - b) * sqrt_half;
        }
    }
    if (intensity) {
        ends[1] = @max(ends[0], ends[1]);
        ends[0] = ends[1];
    } else {
        const n = @max(ends[0], ends[1]);
        ends.* = .{ n, n };
    }
}

/// Intensity stereo in a short block: each window from its own last sound.
fn intensityShort(h: Header, g1: *const Granule, sf: *const Scalefactors, xr: *[2][576]f32) void {
    const shorts = &band_short[h.rate_index];
    const first: usize = if (g1.mixed) 3 else 0;
    var start: usize = if (g1.mixed) 36 else 0;
    // Where each band starts, and each window's last sound (by band).
    var starts: [13]usize = undefined;
    for (first..13) |sfb| {
        starts[sfb] = start;
        start += 3 * @as(usize, shorts[sfb]);
    }
    for (0..3) |w| {
        var sound_to: usize = first;
        for (first..13) |sfb| {
            const width: usize = shorts[sfb];
            const at = starts[sfb] + w * width;
            if (at + width > 576) break;
            for (xr[1][at..][0..width]) |v| if (v != 0) {
                sound_to = sfb + 1;
                break;
            };
        }
        for (sound_to..13) |sfb| {
            const width: usize = shorts[sfb];
            const at = starts[sfb] + w * width;
            if (at + width > 576) break;
            const pos = sf.short[if (sfb == 12) 11 else sfb][w];
            intensityBand(h, g1, pos, xr[0][at..][0..width], xr[1][at..][0..width]);
        }
    }
}

fn intensityBand(h: Header, g1: *const Granule, pos: u8, left: []f32, right: []f32) void {
    var kl: f32 = undefined;
    var kr: f32 = undefined;
    if (h.version == .mpeg1) {
        // 7 is "not intensity".
        if (pos >= 7) return;
        const ratio = intensity_ratio[pos];
        kl = ratio / (1 + ratio);
        kr = 1 / (1 + ratio);
        if (pos == 6) {
            kl = 1;
            kr = 0;
        }
    } else {
        const io: f32 = if (g1.scalefac_compress & 1 == 1) sqrt_half else 0.840896415;
        const p: f32 = @floatFromInt((pos + 1) / 2);
        const k = std.math.pow(f32, io, p);
        if (pos % 2 == 1) {
            kl = k;
            kr = 1;
        } else {
            kl = 1;
            kr = k;
        }
    }
    for (left, right) |*l, *r| {
        const v = l.*;
        l.* = v * kl;
        r.* = v * kr;
    }
}

/// tan(pos * pi / 12).
const intensity_ratio = [7]f32{ 0, 0.267949192, 0.577350269, 1.0, 1.732050808, 3.732050808, 0 };

// --- Reordering, aliases ------------------------------------------------------

/// The spectrum as 32 subbands of 18 lines: a short block's windows
/// reordered (each subband's three windows of 6 together), a long block's
/// aliasing undone between its subbands.
fn reorderAndAlias(h: Header, g: *const Granule, xr: *const [576]f32, end: usize, bands: *[32][18]f32) void {
    const flat: *[576]f32 = @ptrCast(bands);
    if (g.block_type == 2) {
        const shorts = &band_short[h.rate_index];
        var sfb: usize = 0;
        var line: usize = 0;
        if (g.mixed) {
            @memcpy(flat[0..36], xr[0..36]);
            line = 36;
            sfb = 3;
        }
        // Lines below a mixed block's 36 are long; then each short band's
        // three windows, each `width` lines.
        @memset(flat[line..], 0);
        var freq: usize = line / 3;
        while (sfb < 13 and line < 576) : (sfb += 1) {
            const width: usize = shorts[sfb];
            for (0..3) |w| for (0..width) |j| {
                const f = freq + j;
                const src = line + w * width + j;
                if (src >= 576 or f >= 192) continue;
                flat[(f / 6) * 18 + w * 6 + f % 6] = xr[src];
            };
            line += 3 * width;
            freq += width;
        }
        if (g.mixed) antialias(bands, 2);
        return;
    }
    @memcpy(flat, xr);
    antialias(bands, @min(32, (end + 17) / 18 + 1));
}

fn antialias(bands: *[32][18]f32, used: usize) void {
    var sb: usize = 1;
    while (sb < used) : (sb += 1) {
        inline for (0..8) |i| {
            const a = bands[sb - 1][17 - i];
            const b = bands[sb][i];
            bands[sb - 1][17 - i] = a * alias_cs[i] - b * alias_ca[i];
            bands[sb][i] = b * alias_cs[i] + a * alias_ca[i];
        }
    }
}

const alias_coefficients = [8]f64{ -0.6, -0.535, -0.33, -0.185, -0.095, -0.041, -0.0142, -0.0037 };
const alias_cs: [8]f32 = blk: {
    var t: [8]f32 = undefined;
    for (&t, alias_coefficients) |*v, c| v.* = @floatCast(1.0 / @sqrt(1.0 + c * c));
    break :blk t;
};
const alias_ca: [8]f32 = blk: {
    var t: [8]f32 = undefined;
    for (&t, alias_coefficients) |*v, c| v.* = @floatCast(c / @sqrt(1.0 + c * c));
    break :blk t;
};

// --- Inverse MDCT -------------------------------------------------------------

/// The 36 point inverse MDCT of `in` (18 lines), windowed for its block
/// type. Of its outputs only 18 are worked out: x[17-i] = -x[i] and
/// x[53-i] = x[i].
fn imdctLong(in: *const [18]f32, out: *[36]f32, block_type: u2) void {
    var first: [9]f32 = @splat(0);
    var second: [9]f32 = @splat(0);
    for (in, 0..) |v, k| {
        if (v == 0) continue;
        for (0..9) |i| {
            first[i] += v * imdct_long_cos[i][k];
            second[i] += v * imdct_long_cos[18 + i][k];
        }
    }
    for (0..9) |i| {
        out[i] = first[i];
        out[17 - i] = -first[i];
        out[18 + i] = second[i];
        out[35 - i] = second[i];
    }
    const window = &windows[block_type];
    for (out, window) |*o, w| o.* *= w;
}

/// A short block's three 12 point inverse MDCTs, windowed and overlapped
/// in the 36 samples (from the 6th).
fn imdctShort(in: *const [18]f32, out: *[36]f32) void {
    out.* = @splat(0);
    for (0..3) |w| {
        for (0..12) |i| {
            var sum: f32 = 0;
            for (0..6) |k| sum += in[w * 6 + k] * imdct_short_cos[i][k];
            out[6 + 6 * w + i] += sum * windows[2][i];
        }
    }
}

const imdct_long_cos: [36][18]f32 = blk: {
    @setEvalBranchQuota(100_000);
    var t: [36][18]f32 = undefined;
    for (&t, 0..) |*row, i| for (row, 0..) |*v, k| {
        v.* = @floatCast(@cos(std.math.pi / 72.0 * @as(f64, @floatFromInt((2 * i + 19) * (2 * k + 1)))));
    };
    break :blk t;
};

const imdct_short_cos: [12][6]f32 = blk: {
    var t: [12][6]f32 = undefined;
    for (&t, 0..) |*row, i| for (row, 0..) |*v, k| {
        v.* = @floatCast(@cos(std.math.pi / 24.0 * @as(f64, @floatFromInt((2 * i + 7) * (2 * k + 1)))));
    };
    break :blk t;
};

/// The windows of block types 0 (normal), 1 (start), 2 (short: its first
/// 12) and 3 (stop).
const windows: [4][36]f32 = blk: {
    @setEvalBranchQuota(100_000);
    var t: [4][36]f32 = @splat(@splat(0));
    for (0..36) |i| {
        const x: f64 = @floatFromInt(i);
        const long: f32 = @floatCast(@sin(std.math.pi / 36.0 * (x + 0.5)));
        t[0][i] = long;
        t[1][i] = if (i < 18) long else if (i < 24) 1 else if (i < 30) @floatCast(@sin(std.math.pi / 12.0 * (x - 18 + 0.5))) else 0;
        t[3][i] = if (i < 6) 0 else if (i < 12) @floatCast(@sin(std.math.pi / 12.0 * (x - 6 + 0.5))) else if (i < 18) 1 else long;
        if (i < 12) t[2][i] = @floatCast(@sin(std.math.pi / 12.0 * (x + 0.5)));
    }
    break :blk t;
};

// --- Synthesis ----------------------------------------------------------------

/// The polyphase synthesis filterbank of a channel.
const Synthesis = struct {
    v: [1024]f32 = @splat(0),
    at: usize = 0,

    /// 18 times 32 subband samples (`bands`, by subband) into 576 PCM
    /// samples, channel `ch` of `out`.
    fn run(s: *Synthesis, bands: *const [32][18]f32, out: *[576][2]i16, ch: usize) void {
        for (0..18) |t| {
            var x: [32]f32 = undefined;
            for (&x, bands) |*v, b| v.* = b[t];
            dct32(&x);
            s.at = (s.at + 1024 - 64) % 1024;
            const v = s.v[s.at..][0..64];
            // V from the DCT: V[i] = X[i+16], V[16] = 0, V[17..48] =
            // -X[48-i], V[48..64] = -X[i-48].
            for (0..16) |i| v[i] = x[i + 16];
            v[16] = 0;
            for (17..48) |i| v[i] = -x[48 - i];
            for (48..64) |i| v[i] = -x[i - 48];
            for (0..32) |j| {
                var sum: f32 = 0;
                inline for (0..8) |i| {
                    sum += s.v[(s.at + i * 128 + j) % 1024] * synth_window[i * 64 + j];
                    sum += s.v[(s.at + i * 128 + 96 + j) % 1024] * synth_window[i * 64 + 32 + j];
                }
                out[t * 32 + j][ch] = toSample(sum);
            }
        }
    }
};

fn toSample(v: f32) i16 {
    const scaled = v * 32768.0;
    if (scaled >= 32767) return 32767;
    if (scaled <= -32768) return -32768;
    return @intFromFloat(@round(scaled));
}

/// The DCT-II of `x` (32 points), in place: X[m] = sum x[k] cos(pi m (2k+1)
/// / 64), split in two halves recursively.
fn dct32(x: *[32]f32) void {
    dct(32, x);
}

fn dct(comptime n: usize, x: *[n]f32) void {
    if (n == 1) return;
    const half = n / 2;
    var a: [half]f32 = undefined;
    var b: [half]f32 = undefined;
    const factors = comptime dctFactors(n);
    for (0..half) |k| {
        a[k] = x[k] + x[n - 1 - k];
        b[k] = (x[k] - x[n - 1 - k]) * factors[k];
    }
    dct(half, &a);
    dct(half, &b);
    for (0..half) |p| {
        x[2 * p] = a[p];
        x[2 * p + 1] = b[p] + if (p + 1 < half) b[p + 1] else 0;
    }
}

/// 1 / (2 cos((2k+1) pi / 2n)).
fn dctFactors(comptime n: usize) [n / 2]f32 {
    var t: [n / 2]f32 = undefined;
    for (&t, 0..) |*v, k| v.* = @floatCast(1.0 / (2.0 * @cos(@as(f64, @floatFromInt(2 * k + 1)) * std.math.pi / @as(f64, @floatFromInt(2 * n)))));
    return t;
}

/// The synthesis window (D in the standard), from its first half.
const synth_window: [512]f32 = blk: {
    var t: [512]f32 = undefined;
    for (0..257) |i| {
        var v: f32 = @as(f32, @floatFromInt(window_half[i])) / 65536.0;
        t[i] = v;
        if (i % 64 != 0) v = -v;
        if (i != 0) t[512 - i] = v;
    }
    break :blk t;
};

const window_half = [257]i32{
    0,      -1,     -1,     -1,     -1,     -1,     -1,     -2,     -2,     -2,     -2,     -3,     -3,     -4,     -4,     -5,
    -5,     -6,     -7,     -7,     -8,     -9,     -10,    -11,    -13,    -14,    -16,    -17,    -19,    -21,    -24,    -26,
    -29,    -31,    -35,    -38,    -41,    -45,    -49,    -53,    -58,    -63,    -68,    -73,    -79,    -85,    -91,    -97,
    -104,   -111,   -117,   -125,   -132,   -139,   -147,   -154,   -161,   -169,   -176,   -183,   -190,   -196,   -202,   -208,
    213,    218,    222,    225,    227,    228,    228,    227,    224,    221,    215,    208,    200,    189,    177,    163,
    146,    127,    106,    83,     57,     29,     -2,     -36,    -72,    -111,   -153,   -197,   -244,   -294,   -347,   -401,
    -459,   -519,   -581,   -645,   -711,   -779,   -848,   -919,   -991,   -1064,  -1137,  -1210,  -1283,  -1356,  -1428,  -1498,
    -1567,  -1634,  -1698,  -1759,  -1817,  -1870,  -1919,  -1962,  -2001,  -2032,  -2057,  -2075,  -2085,  -2087,  -2080,  -2063,
    2037,   2000,   1952,   1893,   1822,   1739,   1644,   1535,   1414,   1280,   1131,   970,    794,    605,    402,    185,
    -45,    -288,   -545,   -814,   -1095,  -1388,  -1692,  -2006,  -2330,  -2663,  -3004,  -3351,  -3705,  -4063,  -4425,  -4788,
    -5153,  -5517,  -5879,  -6237,  -6589,  -6935,  -7271,  -7597,  -7910,  -8209,  -8491,  -8755,  -8998,  -9219,  -9416,  -9585,
    -9727,  -9838,  -9916,  -9959,  -9966,  -9935,  -9863,  -9750,  -9592,  -9389,  -9139,  -8840,  -8492,  -8092,  -7640,  -7134,
    6574,   5959,   5288,   4561,   3776,   2935,   2037,   1082,   70,     -998,   -2122,  -3300,  -4533,  -5818,  -7154,  -8540,
    -9975,  -11455, -12980, -14548, -16155, -17799, -19478, -21189, -22929, -24694, -26482, -28289, -30112, -31947, -33791, -35640,
    -37489, -39336, -41176, -43006, -44821, -46617, -48390, -50137, -51853, -53534, -55178, -56778, -58333, -59838, -61289, -62684,
    -64019, -65290, -66494, -67629, -68692, -69679, -70590, -71420, -72169, -72835, -73415, -73908, -74313, -74630, -74856, -74992,
    75038,
};

// --- Bands --------------------------------------------------------------------

/// The long blocks' bands' widths, by sample rate (44.1, 48, 32, 22.05,
/// 24, 16, 11.025, 12 and 8 kHz).
const band_long = [9][22]u8{
    .{ 4, 4, 4, 4, 4, 4, 6, 6, 8, 8, 10, 12, 16, 20, 24, 28, 34, 42, 50, 54, 76, 158 },
    .{ 4, 4, 4, 4, 4, 4, 6, 6, 6, 8, 10, 12, 16, 18, 22, 28, 34, 40, 46, 54, 54, 192 },
    .{ 4, 4, 4, 4, 4, 4, 6, 6, 8, 10, 12, 16, 20, 24, 30, 38, 46, 56, 68, 84, 102, 26 },
    .{ 6, 6, 6, 6, 6, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 38, 46, 52, 60, 68, 58, 54 },
    .{ 6, 6, 6, 6, 6, 6, 8, 10, 12, 14, 16, 18, 22, 26, 32, 38, 46, 54, 62, 70, 76, 36 },
    .{ 6, 6, 6, 6, 6, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 38, 46, 52, 60, 68, 58, 54 },
    .{ 6, 6, 6, 6, 6, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 38, 46, 52, 60, 68, 58, 54 },
    .{ 6, 6, 6, 6, 6, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 38, 46, 52, 60, 68, 58, 54 },
    .{ 12, 12, 12, 12, 12, 12, 16, 20, 24, 28, 32, 40, 48, 56, 64, 76, 90, 2, 2, 2, 2, 2 },
};

/// The short blocks' bands' widths (of each window).
const band_short = [9][13]u8{
    .{ 4, 4, 4, 4, 6, 8, 10, 12, 14, 18, 22, 30, 56 },
    .{ 4, 4, 4, 4, 6, 6, 10, 12, 14, 16, 20, 26, 66 },
    .{ 4, 4, 4, 4, 6, 8, 12, 16, 20, 26, 34, 42, 12 },
    .{ 4, 4, 4, 6, 6, 8, 10, 14, 18, 26, 32, 42, 18 },
    .{ 4, 4, 4, 6, 8, 10, 12, 14, 18, 24, 32, 44, 12 },
    .{ 4, 4, 4, 6, 8, 10, 12, 14, 18, 24, 30, 40, 18 },
    .{ 4, 4, 4, 6, 8, 10, 12, 14, 18, 24, 30, 40, 18 },
    .{ 4, 4, 4, 6, 8, 10, 12, 14, 18, 24, 30, 40, 18 },
    .{ 8, 8, 8, 12, 16, 20, 24, 28, 36, 2, 2, 2, 26 },
};

// --- Huffman codes ------------------------------------------------------------

/// Each table_select's code table (1-based into `code_lengths`' tables; 0
/// for none) and how many more bits a 15 has.
const huffman_info = [32]struct { table: u8, linbits: u4 }{
    .{ .table = 0, .linbits = 0 },   .{ .table = 1, .linbits = 0 },   .{ .table = 2, .linbits = 0 },   .{ .table = 3, .linbits = 0 },
    .{ .table = 0, .linbits = 0 },   .{ .table = 4, .linbits = 0 },   .{ .table = 5, .linbits = 0 },   .{ .table = 6, .linbits = 0 },
    .{ .table = 7, .linbits = 0 },   .{ .table = 8, .linbits = 0 },   .{ .table = 9, .linbits = 0 },   .{ .table = 10, .linbits = 0 },
    .{ .table = 11, .linbits = 0 },  .{ .table = 12, .linbits = 0 },  .{ .table = 0, .linbits = 0 },   .{ .table = 13, .linbits = 0 },
    .{ .table = 14, .linbits = 1 },  .{ .table = 14, .linbits = 2 },  .{ .table = 14, .linbits = 3 },  .{ .table = 14, .linbits = 4 },
    .{ .table = 14, .linbits = 6 },  .{ .table = 14, .linbits = 8 },  .{ .table = 14, .linbits = 10 }, .{ .table = 14, .linbits = 13 },
    .{ .table = 15, .linbits = 4 },  .{ .table = 15, .linbits = 5 },  .{ .table = 15, .linbits = 6 },  .{ .table = 15, .linbits = 7 },
    .{ .table = 15, .linbits = 8 },  .{ .table = 15, .linbits = 9 },  .{ .table = 15, .linbits = 11 }, .{ .table = 15, .linbits = 13 },
};

/// The standard's 15 code tables for pairs (its tables 1, 2, 3, 5 to 13,
/// 15, 16 and 24), as each code's length and value (x << 4 | y), in the
/// codes' order: the first is all zeros, each next is the one after.
const table_sizes = [15]u16{ 4, 9, 9, 16, 16, 36, 36, 36, 64, 64, 64, 256, 256, 256, 256 };

const code_lengths = [_]u8{
    // 1
    3,  3,  2,  1,
    // 2
    6,  6,  5,  5,  5,  3,  3,  3,  1,
    // 3
    6,  6,  5,  5,  5,  3,  2,  2,  2,
    // 5
    8,  8,  7,  6,  7,  7,  7,  7,  6,  6,  6,  6,  3,  3,  3,  1,
    // 6
    7,  7,  6,  6,  6,  5,  5,  5,  5,  4,  4,  4,  3,  2,  3,  3,
    // 7
    10, 10, 10, 10, 9,  9,  9,  9,  8,  8,  9,  9,  8,  9,  9,  8,  8,  7,  7,
    7,  8,  8,  8,  8,  7,  7,  7,  7,  6,  5,  6,  6,  4,  3,  3,  1,
    // 8
    11, 11, 10, 9,  10, 10, 9,  9,  9,  8,  8,  9,  9,  9,  9,  8,  8,  8,  7,
    8,  8,  8,  8,  8,  8,  8,  8,  6,  6,  6,  4,  4,  2,  3,  3,  2,
    // 9
    9,  9,  8,  8,  9,  9,  8,  8,  8,  8,  7,  7,  7,  8,  8,  7,  7,  7,  7,
    6,  6,  6,  6,  5,  5,  6,  6,  5,  5,  4,  4,  4,  3,  3,  3,  3,
    // 10
    11, 11, 11, 11, 11, 11, 10, 10, 10, 10, 10, 10, 10, 11, 11, 10, 9,  9,  10,
    10, 9,  9,  10, 10, 9,  10, 10, 8,  8,  9,  9,  10, 10, 9,  9,  10, 10, 8,
    8,  8,  9,  9,  9,  9,  9,  9,  8,  8,  8,  8,  8,  8,  7,  7,  7,  7,  6,
    6,  6,  6,  4,  3,  3,  1,
    // 11
    10, 10, 10, 10, 10, 10, 10, 11, 11, 10, 10, 9,  9,  9,  10, 10, 10, 10, 8,
    8,  9,  9,  7,  8,  8,  8,  8,  8,  9,  9,  9,  9,  8,  7,  8,  8,  7,  7,
    8,  8,  8,  9,  9,  8,  8,  8,  8,  8,  8,  7,  7,  6,  6,  7,  7,  6,  5,
    4,  5,  5,  3,  3,  3,  2,
    // 12
    10, 10, 9,  9,  9,  9,  9,  9,  9,  8,  8,  9,  9,  8,  8,  8,  8,  8,  8,
    9,  9,  8,  8,  8,  8,  8,  9,  9,  7,  7,  7,  8,  8,  8,  8,  8,  8,  7,
    7,  7,  7,  8,  8,  7,  7,  7,  6,  6,  6,  6,  7,  7,  6,  5,  5,  5,  4,
    4,  5,  5,  4,  3,  3,  3,
    // 13
    19, 19, 18, 17, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 17, 17, 15, 15, 16,
    16, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 16, 16, 15, 16, 16, 14, 14, 15,
    15, 15, 15, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 15, 15, 14, 13, 14,
    14, 13, 13, 14, 14, 13, 14, 14, 13, 14, 14, 13, 14, 14, 13, 13, 14, 14, 12,
    12, 12, 13, 13, 13, 13, 13, 13, 12, 13, 13, 12, 12, 13, 13, 13, 13, 13, 13,
    13, 13, 13, 13, 13, 13, 12, 12, 13, 13, 12, 12, 12, 12, 13, 13, 13, 13, 12,
    13, 13, 12, 11, 12, 12, 12, 12, 12, 12, 12, 12, 11, 11, 11, 11, 12, 12, 11,
    11, 12, 12, 11, 12, 12, 12, 12, 11, 11, 12, 12, 11, 12, 12, 11, 12, 12, 11,
    12, 12, 10, 10, 10, 11, 11, 11, 11, 11, 11, 11, 11, 10, 10, 10, 10, 11, 11,
    10, 11, 11, 10, 11, 11, 11, 11, 10, 10, 11, 11, 10, 10, 11, 11, 11, 11, 11,
    11, 9,  9,  10, 10, 10, 10, 10, 11, 11, 9,  9,  9,  10, 10, 9,  9,  10, 10,
    10, 10, 10, 10, 10, 10, 10, 10, 8,  9,  9,  9,  9,  9,  9,  10, 10, 9,  9,
    9,  8,  8,  9,  9,  9,  9,  9,  9,  8,  7,  8,  8,  8,  8,  7,  7,  7,  7,
    7,  6,  6,  6,  6,  4,  4,  3,  1,
    // 15
    13, 13, 13, 13, 12, 13, 13, 13, 13, 13, 13, 12, 13, 13, 12, 12, 12, 12, 12,
    12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 13,
    13, 11, 11, 12, 12, 12, 12, 11, 11, 11, 11, 11, 11, 12, 12, 11, 11, 11, 11,
    11, 11, 11, 11, 12, 12, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
    11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 12, 12, 11, 11, 11, 11, 11,
    11, 10, 11, 11, 11, 11, 11, 11, 10, 10, 11, 11, 10, 10, 10, 10, 11, 11, 10,
    10, 10, 10, 10, 10, 10, 11, 11, 10, 10, 10, 10, 10, 11, 11, 9,  10, 10, 10,
    10, 10, 10, 10, 10, 10, 10, 10, 10, 9,  10, 10, 10, 10, 9,  10, 10, 9,  10,
    10, 10, 10, 10, 10, 10, 10, 9,  9,  9,  9,  9,  9,  9,  10, 10, 9,  9,  9,
    9,  9,  9,  10, 10, 9,  9,  9,  9,  9,  9,  8,  9,  9,  9,  9,  9,  9,  9,
    9,  9,  9,  8,  8,  8,  8,  9,  9,  9,  9,  9,  9,  9,  9,  8,  8,  8,  8,
    8,  8,  9,  9,  8,  8,  8,  8,  8,  8,  8,  9,  9,  8,  7,  8,  8,  7,  7,
    7,  7,  8,  8,  7,  7,  7,  7,  7,  6,  7,  7,  6,  6,  7,  7,  6,  6,  6,
    5,  5,  5,  5,  5,  3,  4,  4,  3,
    // 16
    11, 11, 11, 11, 11, 11, 11, 11, 10, 11, 11, 11, 11, 10, 10, 10, 10, 10, 8,
    10, 10, 9,  9,  9,  9,  10, 16, 17, 17, 15, 15, 16, 16, 14, 15, 15, 14, 14,
    15, 15, 14, 14, 15, 15, 15, 15, 14, 15, 15, 14, 13, 8,  9,  9,  8,  8,  13,
    14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 13, 13, 14, 14, 14, 14, 13, 14, 14,
    13, 13, 13, 14, 14, 14, 14, 13, 13, 14, 14, 13, 14, 14, 12, 13, 13, 13, 13,
    13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 12, 13, 13, 13, 13, 13, 13, 12, 13,
    13, 12, 12, 13, 13, 11, 12, 12, 12, 12, 12, 12, 12, 13, 13, 11, 12, 12, 12,
    12, 11, 12, 12, 12, 12, 12, 12, 12, 12, 11, 12, 12, 11, 11, 11, 11, 12, 12,
    12, 12, 12, 12, 12, 12, 11, 12, 12, 11, 12, 12, 11, 12, 12, 11, 12, 12, 11,
    10, 10, 11, 11, 11, 11, 11, 11, 10, 10, 11, 11, 10, 10, 11, 11, 11, 11, 11,
    11, 11, 11, 10, 11, 11, 10, 10, 10, 11, 11, 10, 10, 11, 11, 10, 10, 11, 11,
    10, 9,  9,  10, 10, 10, 10, 10, 10, 9,  9,  9,  10, 10, 9,  10, 10, 9,  9,
    8,  9,  9,  9,  9,  9,  9,  9,  9,  8,  8,  9,  9,  8,  8,  7,  7,  8,  8,
    7,  6,  6,  6,  6,  4,  4,  3,  1,
    // 24
    8,  8,  8,  8,  8,  8,  8,  8,  7,  8,  8,  7,  7,  8,  8,  7,  7,  7,  7,
    7,  7,  7,  7,  7,  7,  7,  7,  8,  8,  9,  11, 11, 11, 11, 11, 11, 11, 11,
    11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
    11, 4,  11, 11, 11, 11, 12, 12, 11, 10, 11, 11, 10, 10, 10, 10, 11, 11, 10,
    10, 10, 10, 11, 11, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10,
    10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10,
    10, 10, 10, 10, 10, 10, 11, 11, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10,
    10, 10, 11, 11, 10, 11, 11, 10, 9,  10, 10, 10, 10, 11, 11, 10, 9,  9,  10,
    10, 9,  10, 10, 10, 10, 9,  9,  10, 10, 9,  9,  9,  9,  9,  9,  9,  9,  9,
    9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,  9,
    9,  9,  9,  9,  9,  9,  9,  9,  10, 10, 9,  9,  9,  10, 10, 8,  9,  9,  8,
    8,  8,  8,  8,  8,  8,  8,  8,  8,  8,  8,  8,  9,  9,  8,  8,  8,  8,  8,
    8,  9,  9,  7,  8,  8,  7,  7,  7,  7,  7,  8,  8,  7,  7,  6,  6,  7,  7,
    6,  5,  5,  6,  6,  4,  4,  4,  4,
};

const code_values = [_]u8{
    // 1
    0x11, 0x01, 0x10, 0x00,
    // 2
    0x22, 0x02, 0x12, 0x21, 0x20, 0x11, 0x01, 0x10, 0x00,
    // 3
    0x22, 0x02, 0x12, 0x21, 0x20, 0x10, 0x11, 0x01, 0x00,
    // 5
    0x33, 0x23, 0x32, 0x31, 0x13, 0x03, 0x30, 0x22, 0x12, 0x21, 0x02, 0x20,
    0x11, 0x01, 0x10, 0x00,
    // 6
    0x33, 0x03, 0x23, 0x32, 0x30, 0x13, 0x31, 0x22, 0x02, 0x12, 0x21, 0x20,
    0x01, 0x11, 0x10, 0x00,
    // 7
    0x55, 0x45, 0x54, 0x53, 0x35, 0x44, 0x25, 0x52, 0x15, 0x51, 0x05, 0x34,
    0x50, 0x43, 0x33, 0x24, 0x42, 0x14, 0x41, 0x40, 0x04, 0x23, 0x32, 0x03,
    0x13, 0x31, 0x30, 0x22, 0x12, 0x21, 0x02, 0x20, 0x11, 0x01, 0x10, 0x00,
    // 8
    0x55, 0x54, 0x45, 0x53, 0x35, 0x44, 0x25, 0x52, 0x05, 0x15, 0x51, 0x34,
    0x43, 0x50, 0x33, 0x24, 0x42, 0x14, 0x41, 0x04, 0x40, 0x23, 0x32, 0x13,
    0x31, 0x03, 0x30, 0x22, 0x02, 0x20, 0x12, 0x21, 0x11, 0x01, 0x10, 0x00,
    // 9
    0x55, 0x45, 0x35, 0x53, 0x54, 0x05, 0x44, 0x25, 0x52, 0x15, 0x51, 0x34,
    0x43, 0x50, 0x04, 0x24, 0x42, 0x33, 0x40, 0x14, 0x41, 0x23, 0x32, 0x13,
    0x31, 0x03, 0x30, 0x22, 0x02, 0x12, 0x21, 0x20, 0x11, 0x01, 0x10, 0x00,
    // 10
    0x77, 0x67, 0x76, 0x57, 0x75, 0x66, 0x47, 0x74, 0x56, 0x65, 0x37, 0x73,
    0x46, 0x55, 0x54, 0x63, 0x27, 0x72, 0x64, 0x07, 0x70, 0x62, 0x45, 0x35,
    0x06, 0x53, 0x44, 0x17, 0x71, 0x36, 0x26, 0x25, 0x52, 0x15, 0x51, 0x34,
    0x43, 0x16, 0x61, 0x60, 0x05, 0x50, 0x24, 0x42, 0x33, 0x04, 0x14, 0x41,
    0x40, 0x23, 0x32, 0x03, 0x13, 0x31, 0x30, 0x22, 0x12, 0x21, 0x02, 0x20,
    0x11, 0x01, 0x10, 0x00,
    // 11
    0x77, 0x67, 0x76, 0x75, 0x66, 0x47, 0x74, 0x57, 0x55, 0x56, 0x65, 0x37,
    0x73, 0x46, 0x45, 0x54, 0x35, 0x53, 0x27, 0x72, 0x64, 0x07, 0x71, 0x17,
    0x70, 0x36, 0x63, 0x60, 0x44, 0x25, 0x52, 0x05, 0x15, 0x62, 0x26, 0x06,
    0x16, 0x61, 0x51, 0x34, 0x50, 0x43, 0x33, 0x24, 0x42, 0x14, 0x41, 0x04,
    0x40, 0x23, 0x32, 0x13, 0x31, 0x03, 0x30, 0x22, 0x21, 0x12, 0x02, 0x20,
    0x11, 0x01, 0x10, 0x00,
    // 12
    0x77, 0x67, 0x76, 0x57, 0x75, 0x66, 0x47, 0x74, 0x65, 0x56, 0x37, 0x73,
    0x55, 0x27, 0x72, 0x46, 0x64, 0x17, 0x71, 0x07, 0x70, 0x36, 0x63, 0x45,
    0x54, 0x44, 0x06, 0x05, 0x26, 0x62, 0x61, 0x16, 0x60, 0x35, 0x53, 0x25,
    0x52, 0x15, 0x51, 0x34, 0x43, 0x50, 0x04, 0x24, 0x42, 0x14, 0x33, 0x41,
    0x23, 0x32, 0x40, 0x03, 0x30, 0x13, 0x31, 0x22, 0x12, 0x21, 0x02, 0x20,
    0x00, 0x11, 0x01, 0x10,
    // 13
    0xFE, 0xFC, 0xFD, 0xED, 0xFF, 0xEF, 0xDF, 0xEE, 0xCF, 0xDE, 0xBF, 0xFB,
    0xCE, 0xDC, 0xAF, 0xE9, 0xEC, 0xDD, 0xFA, 0xCD, 0xBE, 0xEB, 0x9F, 0xF9,
    0xEA, 0xBD, 0xDB, 0x8F, 0xF8, 0xCC, 0xAE, 0x9E, 0x8E, 0x7F, 0x7E, 0xF7,
    0xDA, 0xAD, 0xBC, 0xCB, 0xF6, 0x6F, 0xE8, 0x5F, 0x9D, 0xD9, 0xF5, 0xE7,
    0xAC, 0xBB, 0x4F, 0xF4, 0xCA, 0xE6, 0xF3, 0x3F, 0x8D, 0xD8, 0x2F, 0xF2,
    0x6E, 0x9C, 0x0F, 0xC9, 0x5E, 0xAB, 0x7D, 0xD7, 0x4E, 0xC8, 0xD6, 0x3E,
    0xB9, 0x9B, 0xAA, 0x1F, 0xF1, 0xF0, 0xBA, 0xE5, 0xE4, 0x8C, 0x6D, 0xE3,
    0xE2, 0x2E, 0x0E, 0x1E, 0xE1, 0xE0, 0x5D, 0xD5, 0x7C, 0xC7, 0x4D, 0x8B,
    0xB8, 0xD4, 0x9A, 0xA9, 0x6C, 0xC6, 0x3D, 0xD3, 0x7B, 0x2D, 0xD2, 0x1D,
    0xB7, 0x5C, 0xC5, 0x99, 0x7A, 0xC3, 0xA7, 0x97, 0x4B, 0xD1, 0x0D, 0xD0,
    0x8A, 0xA8, 0x4C, 0xC4, 0x6B, 0xB6, 0x3C, 0x2C, 0xC2, 0x5B, 0xB5, 0x89,
    0x1C, 0xC1, 0x98, 0x0C, 0xC0, 0xB4, 0x6A, 0xA6, 0x79, 0x3B, 0xB3, 0x88,
    0x5A, 0x2B, 0xA5, 0x69, 0xA4, 0x78, 0x87, 0x94, 0x77, 0x76, 0xB2, 0x1B,
    0xB1, 0x0B, 0xB0, 0x96, 0x4A, 0x3A, 0xA3, 0x59, 0x95, 0x2A, 0xA2, 0x1A,
    0xA1, 0x0A, 0x68, 0xA0, 0x86, 0x49, 0x93, 0x39, 0x58, 0x85, 0x67, 0x29,
    0x92, 0x57, 0x75, 0x38, 0x83, 0x66, 0x47, 0x74, 0x56, 0x65, 0x73, 0x19,
    0x91, 0x09, 0x90, 0x48, 0x84, 0x72, 0x46, 0x64, 0x28, 0x82, 0x18, 0x37,
    0x27, 0x17, 0x71, 0x55, 0x07, 0x70, 0x36, 0x63, 0x45, 0x54, 0x26, 0x62,
    0x35, 0x81, 0x08, 0x80, 0x16, 0x61, 0x06, 0x60, 0x53, 0x44, 0x25, 0x52,
    0x05, 0x15, 0x51, 0x34, 0x43, 0x50, 0x24, 0x42, 0x33, 0x14, 0x41, 0x04,
    0x40, 0x23, 0x32, 0x13, 0x31, 0x03, 0x30, 0x22, 0x12, 0x21, 0x02, 0x20,
    0x11, 0x01, 0x10, 0x00,
    // 15
    0xFF, 0xEF, 0xFE, 0xDF, 0xEE, 0xFD, 0xCF, 0xFC, 0xDE, 0xED, 0xBF, 0xFB,
    0xCE, 0xEC, 0xDD, 0xAF, 0xFA, 0xBE, 0xEB, 0xCD, 0xDC, 0x9F, 0xF9, 0xEA,
    0xBD, 0xDB, 0x8F, 0xF8, 0xCC, 0x9E, 0xE9, 0x7F, 0xF7, 0xAD, 0xDA, 0xBC,
    0x6F, 0xAE, 0x0F, 0xCB, 0xF6, 0x8E, 0xE8, 0x5F, 0x9D, 0xF5, 0x7E, 0xE7,
    0xAC, 0xCA, 0xBB, 0xD9, 0x8D, 0x4F, 0xF4, 0x3F, 0xF3, 0xD8, 0xE6, 0x2F,
    0xF2, 0x6E, 0xF0, 0x1F, 0xF1, 0x9C, 0xC9, 0x5E, 0xAB, 0xBA, 0xE5, 0x7D,
    0xD7, 0x4E, 0xE4, 0x8C, 0xC8, 0x3E, 0x6D, 0xD6, 0xE3, 0x9B, 0xB9, 0x2E,
    0xAA, 0xE2, 0x1E, 0xE1, 0x0E, 0xE0, 0x5D, 0xD5, 0x7C, 0xC7, 0x4D, 0x8B,
    0xD4, 0xB8, 0x9A, 0xA9, 0x6C, 0xC6, 0x3D, 0xD3, 0xD2, 0x2D, 0x0D, 0x1D,
    0x7B, 0xB7, 0xD1, 0x5C, 0xD0, 0xC5, 0x8A, 0xA8, 0x4C, 0xC4, 0x6B, 0xB6,
    0x99, 0x0C, 0x3C, 0xC3, 0x7A, 0xA7, 0xA6, 0xC0, 0x0B, 0xC2, 0x2C, 0x5B,
    0xB5, 0x1C, 0x89, 0x98, 0xC1, 0x4B, 0xB4, 0x6A, 0x3B, 0x79, 0xB3, 0x97,
    0x88, 0x2B, 0x5A, 0xB2, 0xA5, 0x1B, 0xB1, 0xB0, 0x69, 0x96, 0x4A, 0xA4,
    0x78, 0x87, 0x3A, 0xA3, 0x59, 0x95, 0x2A, 0xA2, 0x1A, 0xA1, 0x0A, 0xA0,
    0x68, 0x86, 0x49, 0x94, 0x39, 0x93, 0x77, 0x09, 0x58, 0x85, 0x29, 0x67,
    0x76, 0x92, 0x91, 0x19, 0x90, 0x48, 0x84, 0x57, 0x75, 0x38, 0x83, 0x66,
    0x47, 0x28, 0x82, 0x18, 0x81, 0x74, 0x08, 0x80, 0x56, 0x65, 0x37, 0x73,
    0x46, 0x27, 0x72, 0x64, 0x17, 0x55, 0x71, 0x07, 0x70, 0x36, 0x63, 0x45,
    0x54, 0x26, 0x62, 0x16, 0x06, 0x60, 0x35, 0x61, 0x53, 0x44, 0x25, 0x52,
    0x15, 0x51, 0x05, 0x50, 0x34, 0x43, 0x24, 0x42, 0x33, 0x41, 0x14, 0x04,
    0x23, 0x32, 0x40, 0x03, 0x13, 0x31, 0x30, 0x22, 0x12, 0x21, 0x02, 0x20,
    0x11, 0x01, 0x10, 0x00,
    // 16
    0xEF, 0xFE, 0xDF, 0xFD, 0xCF, 0xFC, 0xBF, 0xFB, 0xAF, 0xFA, 0x9F, 0xF9,
    0xF8, 0x8F, 0x7F, 0xF7, 0x6F, 0xF6, 0xFF, 0x5F, 0xF5, 0x4F, 0xF4, 0xF3,
    0xF0, 0x3F, 0xCE, 0xEC, 0xDD, 0xDE, 0xE9, 0xEA, 0xD9, 0xEE, 0xED, 0xEB,
    0xBE, 0xCD, 0xDC, 0xDB, 0xAE, 0xCC, 0xAD, 0xDA, 0x7E, 0xAC, 0xCA, 0xC9,
    0x7D, 0x5E, 0xBD, 0xF2, 0x2F, 0x0F, 0x1F, 0xF1, 0x9E, 0xBC, 0xCB, 0x8E,
    0xE8, 0x9D, 0xE7, 0xBB, 0x8D, 0xD8, 0x6E, 0xE6, 0x9C, 0xAB, 0xBA, 0xE5,
    0xD7, 0x4E, 0xE4, 0x8C, 0xC8, 0x3E, 0x6D, 0xD6, 0x9B, 0xB9, 0xAA, 0xE1,
    0xD4, 0xB8, 0xA9, 0x7B, 0xB7, 0xD0, 0xE3, 0x0E, 0xE0, 0x5D, 0xD5, 0x7C,
    0xC7, 0x4D, 0x8B, 0x9A, 0x6C, 0xC6, 0x3D, 0x5C, 0xC5, 0x0D, 0x8A, 0xA8,
    0x99, 0x4C, 0xB6, 0x7A, 0x3C, 0x5B, 0x89, 0x1C, 0xC0, 0x98, 0x79, 0xE2,
    0x2E, 0x1E, 0xD3, 0x2D, 0xD2, 0xD1, 0x3B, 0x97, 0x88, 0x1D, 0xC4, 0x6B,
    0xC3, 0xA7, 0x2C, 0xC2, 0xB5, 0xC1, 0x0C, 0x4B, 0xB4, 0x6A, 0xA6, 0xB3,
    0x5A, 0xA5, 0x2B, 0xB2, 0x1B, 0xB1, 0x0B, 0xB0, 0x69, 0x96, 0x4A, 0xA4,
    0x78, 0x87, 0xA3, 0x3A, 0x59, 0x2A, 0x95, 0x68, 0xA1, 0x86, 0x77, 0x94,
    0x49, 0x57, 0x67, 0xA2, 0x1A, 0x0A, 0xA0, 0x39, 0x93, 0x58, 0x85, 0x29,
    0x92, 0x76, 0x09, 0x19, 0x91, 0x90, 0x48, 0x84, 0x75, 0x38, 0x83, 0x66,
    0x28, 0x82, 0x47, 0x74, 0x18, 0x81, 0x80, 0x08, 0x56, 0x37, 0x73, 0x65,
    0x46, 0x27, 0x72, 0x64, 0x55, 0x07, 0x17, 0x71, 0x70, 0x36, 0x63, 0x45,
    0x54, 0x26, 0x62, 0x16, 0x61, 0x06, 0x60, 0x53, 0x35, 0x44, 0x25, 0x52,
    0x51, 0x15, 0x05, 0x34, 0x43, 0x50, 0x24, 0x42, 0x33, 0x14, 0x41, 0x04,
    0x40, 0x23, 0x32, 0x13, 0x31, 0x03, 0x30, 0x22, 0x12, 0x21, 0x02, 0x20,
    0x11, 0x01, 0x10, 0x00,
    // 24
    0xEF, 0xFE, 0xDF, 0xFD, 0xCF, 0xFC, 0xBF, 0xFB, 0xFA, 0xAF, 0x9F, 0xF9,
    0xF8, 0x8F, 0x7F, 0xF7, 0x6F, 0xF6, 0x5F, 0xF5, 0x4F, 0xF4, 0x3F, 0xF3,
    0x2F, 0xF2, 0xF1, 0x1F, 0xF0, 0x0F, 0xEE, 0xDE, 0xED, 0xCE, 0xEC, 0xDD,
    0xBE, 0xEB, 0xCD, 0xDC, 0xAE, 0xEA, 0xBD, 0xDB, 0xCC, 0x9E, 0xE9, 0xAD,
    0xDA, 0xBC, 0xCB, 0x8E, 0xE8, 0x9D, 0xD9, 0x7E, 0xE7, 0xAC, 0xFF, 0xCA,
    0xBB, 0x8D, 0xD8, 0x0E, 0xE0, 0x0D, 0xE6, 0x6E, 0x9C, 0xC9, 0x5E, 0xBA,
    0xE5, 0xAB, 0x7D, 0xD7, 0xE4, 0x8C, 0xC8, 0x4E, 0x2E, 0x3E, 0x6D, 0xD6,
    0xE3, 0x9B, 0xB9, 0xAA, 0xE2, 0x1E, 0xE1, 0x5D, 0xD5, 0x7C, 0xC7, 0x4D,
    0x8B, 0xB8, 0xD4, 0x9A, 0xA9, 0x6C, 0xC6, 0x3D, 0xD3, 0x2D, 0xD2, 0x1D,
    0x7B, 0xB7, 0xD1, 0x5C, 0xC5, 0x8A, 0xA8, 0x99, 0x4C, 0xC4, 0x6B, 0xB6,
    0xD0, 0x0C, 0x3C, 0xC3, 0x7A, 0xA7, 0x2C, 0xC2, 0x5B, 0xB5, 0x1C, 0x89,
    0x98, 0xC1, 0x4B, 0xC0, 0x0B, 0x3B, 0xB0, 0x0A, 0x1A, 0xB4, 0x6A, 0xA6,
    0x79, 0x97, 0xA0, 0x09, 0x90, 0xB3, 0x88, 0x2B, 0x5A, 0xB2, 0xA5, 0x1B,
    0xB1, 0x69, 0x96, 0xA4, 0x4A, 0x78, 0x87, 0x3A, 0xA3, 0x59, 0x95, 0x2A,
    0xA2, 0xA1, 0x68, 0x86, 0x77, 0x49, 0x94, 0x39, 0x93, 0x58, 0x85, 0x29,
    0x67, 0x76, 0x92, 0x19, 0x91, 0x48, 0x84, 0x57, 0x75, 0x38, 0x83, 0x66,
    0x28, 0x82, 0x18, 0x47, 0x74, 0x81, 0x08, 0x80, 0x56, 0x65, 0x17, 0x07,
    0x70, 0x73, 0x37, 0x27, 0x72, 0x46, 0x64, 0x55, 0x71, 0x36, 0x63, 0x45,
    0x54, 0x26, 0x62, 0x16, 0x61, 0x06, 0x60, 0x35, 0x53, 0x44, 0x25, 0x52,
    0x15, 0x05, 0x50, 0x51, 0x34, 0x43, 0x24, 0x42, 0x33, 0x14, 0x41, 0x04,
    0x40, 0x23, 0x32, 0x13, 0x31, 0x03, 0x30, 0x22, 0x12, 0x21, 0x02, 0x20,
    0x11, 0x01, 0x10, 0x00,
};

/// Set in a tree's child that is a leaf (its value below it).
const leaf: u16 = 0x8000;

/// The code tables as binary trees: each node's two children (by the
/// next bit), another node (its index from its table's start) or a leaf;
/// each table's nodes from `starts[t]`.
const trees: struct { nodes: [tree_nodes][2]u16, starts: [15]u16 } = blk: {
    @setEvalBranchQuota(1_000_000);
    var nodes: [tree_nodes][2]u16 = undefined;
    var starts: [15]u16 = undefined;
    var used = 0;
    var at = 0;
    for (table_sizes, 0..) |size, t| {
        starts[t] = used;
        const root = used;
        nodes[root] = .{ 0, 0 };
        used += 1;
        // Codes in order: each the last plus one, at its length (left
        // aligned in 32 bits).
        var code: u32 = 0;
        for (0..size) |e| {
            const len = code_lengths[at + e];
            var node = root;
            for (0..len) |bit_index| {
                const bit = (code >> (31 - bit_index)) & 1;
                if (bit_index == len - 1) {
                    nodes[node][bit] = leaf | code_values[at + e];
                } else {
                    if (nodes[node][bit] == 0) {
                        nodes[used] = .{ 0, 0 };
                        nodes[node][bit] = used - root;
                        used += 1;
                    }
                    node = root + nodes[node][bit];
                }
            }
            code +%= @as(u32, 1) << (32 - len);
        }
        at += size;
    }
    const final_nodes = nodes;
    const final_starts = starts;
    break :blk .{ .nodes = final_nodes, .starts = final_starts };
};

const tree_nodes = blk: {
    var total = 0;
    for (table_sizes) |size| total += 2 * size;
    break :blk total;
};

fn decodePair(br: *BitReader, table: usize) u8 {
    const start: usize = trees.starts[table];
    var node: usize = start;
    // At most 19 bits (a bad stream stops there).
    for (0..20) |_| {
        const next = trees.nodes[node][br.read(1)];
        if (next & leaf != 0) return @truncate(next);
        if (next == 0) return 0;
        node = start + next;
    }
    return 0;
}

/// Count1 table A's codes (value, length), by value.
const quad_a_codes = [16]u8{ 1, 5, 4, 5, 6, 5, 4, 4, 7, 3, 6, 0, 7, 2, 3, 1 };
const quad_a_lengths = [16]u8{ 1, 4, 4, 5, 4, 6, 5, 6, 4, 5, 5, 6, 5, 6, 6, 6 };

fn decodeQuadA(br: *BitReader) u4 {
    var code: u32 = 0;
    var len: u8 = 0;
    while (len < 6) {
        code = code << 1 | br.read(1);
        len += 1;
        for (quad_a_codes, quad_a_lengths, 0..) |c, l, v| if (l == len and c == code) return @intCast(v);
    }
    return 0;
}

// --- Bits ---------------------------------------------------------------------

const BitReader = struct {
    data: []const u8,
    /// In bits.
    pos: usize = 0,

    /// The next `n` bits (up to 24), most significant first; zeros past
    /// the end.
    fn read(br: *BitReader, n: usize) u32 {
        if (n == 0) return 0;
        var v: u32 = 0;
        var left = n;
        while (left > 0) {
            const byte = br.pos / 8;
            const in_byte = 8 - br.pos % 8;
            const take = @min(left, in_byte);
            const b: u32 = if (byte < br.data.len) br.data[byte] else 0;
            const piece = (b >> @intCast(in_byte - take)) & ((@as(u32, 1) << @intCast(take)) - 1);
            v = v << @intCast(take) | piece;
            left -= take;
            br.pos += take;
        }
        return v;
    }

    fn skip(br: *BitReader, n: usize) void {
        br.pos += n;
    }
};

// --- Tests --------------------------------------------------------------------

const testing = std.testing;

test "headers: version, rate, length" {
    // MPEG-1, 128 kb/s, 44.1 kHz, joint stereo, no CRC.
    const h = Header.parse(&.{ 0xff, 0xfb, 0x90, 0x64 }).?;
    try testing.expectEqual(Version.mpeg1, h.version);
    try testing.expectEqual(@as(u16, 128), h.bitrate);
    try testing.expectEqual(@as(u32, 44100), h.sample_rate);
    try testing.expectEqual(Mode.joint_stereo, h.mode);
    try testing.expectEqual(@as(usize, 417), h.frameLen());
    try testing.expectEqual(@as(usize, 1152), h.samples());
    // MPEG-2, 64 kb/s, 22.05 kHz, mono.
    const h2 = Header.parse(&.{ 0xff, 0xf3, 0x80, 0xc4 }).?;
    try testing.expectEqual(Version.mpeg2, h2.version);
    try testing.expectEqual(@as(u32, 22050), h2.sample_rate);
    try testing.expectEqual(@as(u2, 1), h2.channels());
    try testing.expectEqual(@as(usize, 576), h2.samples());
    // Layer II, and free format, are not.
    try testing.expect(Header.parse(&.{ 0xff, 0xfd, 0x90, 0x64 }) == null);
    try testing.expect(Header.parse(&.{ 0xff, 0xfb, 0x00, 0x64 }) == null);
}

test "the code tables are whole: every code a leaf, none left over" {
    // Table 1: 1 is (0,0), 01 is (1,0), 001 is (0,1), 000 is (1,1).
    var br: BitReader = .{ .data = &.{0b1_01_001_00, 0b0_0000000} };
    try testing.expectEqual(@as(u8, 0x00), decodePair(&br, 0));
    try testing.expectEqual(@as(u8, 0x10), decodePair(&br, 0));
    try testing.expectEqual(@as(u8, 0x01), decodePair(&br, 0));
    try testing.expectEqual(@as(u8, 0x11), decodePair(&br, 0));
    // A complete prefix code: the lengths' Kraft sum is exactly 1.
    var at: usize = 0;
    for (table_sizes) |size| {
        var sum: f64 = 0;
        for (code_lengths[at..][0..size]) |l| sum += std.math.pow(f64, 2, -@as(f64, @floatFromInt(l)));
        try testing.expectApproxEqAbs(@as(f64, 1), sum, 1e-12);
        at += size;
    }
}

test "the fast DCT is the DCT" {
    var x: [32]f32 = undefined;
    for (&x, 0..) |*v, i| v.* = @sin(@as(f32, @floatFromInt(i * i)) * 0.37) + 0.1 * @as(f32, @floatFromInt(i));
    var want: [32]f32 = undefined;
    for (&want, 0..) |*w, m| {
        var sum: f64 = 0;
        for (x, 0..) |v, k| sum += v * @cos(std.math.pi * @as(f64, @floatFromInt(m * (2 * k + 1))) / 64.0);
        w.* = @floatCast(sum);
    }
    dct32(&x);
    for (x, want) |got, w| try testing.expectApproxEqAbs(w, got, 1e-3);
}

test "the inverse MDCT's symmetries are its own" {
    var in: [18]f32 = undefined;
    for (&in, 0..) |*v, i| v.* = @cos(@as(f32, @floatFromInt(i)) * 1.3);
    var out: [36]f32 = undefined;
    imdctLong(&in, &out, 0);
    for (0..36) |i| {
        var sum: f64 = 0;
        for (in, 0..) |v, k| sum += v * @cos(std.math.pi / 72.0 * @as(f64, @floatFromInt((2 * i + 19) * (2 * k + 1))));
        try testing.expectApproxEqAbs(@as(f32, @floatCast(sum)) * windows[0][i], out[i], 1e-4);
    }
}

/// Decodes `file` (all of it) and checks 1024 of its samples, from
/// `from`, are as ffmpeg decodes them (`want`, stereo 16 bit little
/// endian), give or take rounding.
fn expectDecodes(file: []const u8, from: usize, want_bytes: []const u8) !void {
    var d: Decoder = .{};
    var pcm: [max_samples][2]i16 = undefined;
    var got: [1024][2]i16 = undefined;
    var at: usize = 0;
    var samples: usize = 0;
    while (findFrame(file[at..])) |off| {
        at += off;
        const len = Header.parse(file[at..]).?.frameLen();
        const n = try d.decodeFrame(file[at..][0..len], &pcm);
        for (pcm[0..n], samples..) |s, i| {
            if (i >= from and i < from + 1024) got[i - from] = s;
        }
        samples += n;
        at += len;
    }
    try testing.expect(samples >= from + 1024);
    const want: []align(1) const [2]i16 = std.mem.bytesAsSlice([2]i16, want_bytes);
    for (got, want) |g, w| for (g, w) |a, b| {
        try testing.expect(@abs(@as(i32, a) - std.mem.littleToNative(i16, b)) <= 2);
    };
}

test "MPEG-1 joint stereo, with short blocks, decodes as ffmpeg does" {
    try expectDecodes(@embedFile("testdata/stereo-44100.mp3"), 5000, @embedFile("testdata/stereo-44100-5000.pcm"));
}

test "MPEG-2 mono decodes as ffmpeg does" {
    try expectDecodes(@embedFile("testdata/mono-22050.mp3"), 2600, @embedFile("testdata/mono-22050-2600.pcm"));
}
