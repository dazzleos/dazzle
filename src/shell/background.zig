//! The desktop's background image (chosen in Files, kept in the appearance
//! settings): read, and made ready for the GPU in the least memory it can
//! take, on a thread of its own so the shell goes on meanwhile.
//!
//! The image is kept at its own size: the GPU scales it to cover the screen
//! (cropped in the middle, `shownPart`) as it draws it, filtering as it
//! goes. It is compressed to ETC1, which the texture unit decodes as it
//! samples: a 1920 by 1080 background takes about 1 MB of the GPU's memory
//! that way, rather than 8 MB at 32 bits a pixel. Where ETC1 cannot be used
//! (the renderer checks the GPU decodes it as expected,
//! `Renderer.etc1Order`), it is BGR565 instead (4 MB), dithered so smooth
//! skies do not band.
//!
//! The built-in backgrounds are ETC1 already (made at build time by
//! tools/mkbackground.zig): their blocks are used as they are, whatever the
//! screen's size. Only an image too big for the GPU (over 2048 pixels a
//! side), or so much bigger than the screen that shrinking it as it is
//! drawn would shimmer, is scaled on the CPU, to the screen's size.

const std = @import("std");
const sys = @import("sys");
const vc4 = @import("vc4");
const png = @import("gfx").png;
const appearance = @import("appearance");

const etc1 = vc4.etc1;

/// How the image is made ready for the GPU.
pub const Kind = union(enum) {
    /// ETC1 blocks, laid out as the texture unit reads them, in this byte
    /// order.
    etc1: etc1.ByteOrder,
    /// BGR565 pixels (red in the low bits), row by row (the renderer lays them out).
    bgr565,
    /// RGB565 pixels (red in the top bits): the V3D's 16 bits.
    rgb565,
};

/// An image ready for the GPU: `data` as `kind` says, `width` by `height`
/// (drawn to cover the screen, see `shownPart`).
pub const Prepared = struct {
    data: []u8,
    width: u32,
    height: u32,
    kind: Kind,
    /// The screen's last rows (behind the dock), as the GPU shows the image
    /// there: 0xffRRGGBB, the screen's width apart, for the dock's overlay
    /// to draw them the same.
    bottom: []u32 = &.{},

    pub fn deinit(p: *Prepared, gpa: std.mem.Allocator) void {
        gpa.free(p.data);
        gpa.free(p.bottom);
    }
};

/// The biggest image file read.
pub const max_file_size = 64 * 1024 * 1024;

/// The biggest texture the GPU takes, a side.
pub const max_side = 2048;

/// A screen's size, and how many of its last rows are kept as shown
/// (`Prepared.bottom`).
pub const Screen = struct { width: u32, height: u32, bottom_rows: u32 };

/// Reads the image at `path` (a PNG, or a built-in background's ETC1
/// file) and makes it ready to cover `screen`, as `kind`.
pub fn prepare(gpa: std.mem.Allocator, path: []const u8, screen: Screen, kind: Kind) !Prepared {
    var path_buf: [appearance.ImagePath.max_len + 1]u8 = undefined;
    const pathz = try std.fmt.bufPrintSentinel(&path_buf, "{s}", .{path}, 0);
    const data = try sys.readFileAlloc(gpa, pathz, max_file_size);
    defer gpa.free(data);
    if (std.mem.endsWith(u8, path, ".etc1")) return fromEtc1File(gpa, data, screen, kind);
    const image = try png.decode(gpa, data);
    defer gpa.free(image.pixels);
    if (!shrinkFirst(image.width, image.height, screen)) return fromPixels(gpa, image.pixels, image.width, image.height, screen, kind);
    // Too big to draw as it is: made the screen's size here.
    const pixels = try gpa.alloc(u32, @as(usize, screen.width) * screen.height);
    defer gpa.free(pixels);
    cover(image.pixels, image.width, image.height, pixels, screen.width, screen.height);
    return fromPixels(gpa, pixels, screen.width, screen.height, screen, kind);
}

/// Whether a `w` by `h` image is scaled on the CPU before it is drawn: it
/// is too big for the GPU, or more than twice the screen's size each way
/// (drawn smaller than half size, its filtering, without mipmaps, would
/// shimmer).
pub fn shrinkFirst(w: u32, h: u32, screen: Screen) bool {
    return w > max_side or h > max_side or (w > 2 * screen.width and h > 2 * screen.height);
}

/// A built-in background's ETC1 file (`data`: "DZE1", its width and height,
/// then its blocks, see tools/mkbackground.zig) ready to cover `screen`, as
/// `kind`: as ETC1, its blocks as they are.
pub fn fromEtc1File(gpa: std.mem.Allocator, data: []const u8, screen: Screen, kind: Kind) !Prepared {
    if (data.len < 12 or !std.mem.eql(u8, data[0..4], "DZE1")) return error.NotEtc1;
    const w = std.mem.readInt(u32, data[4..8], .little);
    const h = std.mem.readInt(u32, data[8..12], .little);
    const n = etc1.blocksOf(w, h);
    if (w == 0 or h == 0 or w > max_side or h > max_side or data.len != 12 + @as(usize, n[0]) * n[1] * 8) return error.NotEtc1;
    const blocks = try gpa.alloc(u64, n[0] * n[1]);
    defer gpa.free(blocks);
    for (blocks, 0..) |*b, i| b.* = std.mem.readInt(u64, data[12 + i * 8 ..][0..8], .little);
    if (kind == .etc1) return fromBlocks(gpa, blocks, w, h, screen, kind.etc1);
    // Otherwise, its pixels, made ready as a PNG's are.
    const pixels = try gpa.alloc(u32, @as(usize, w) * h);
    defer gpa.free(pixels);
    decodeBlocks(blocks, w, h, 0, h, pixels);
    return fromPixels(gpa, pixels, w, h, screen, kind);
}

/// ETC1 `blocks` (`width` by `height` pixels) decoded: rows `from` to `to`,
/// into `out` (`width` apart, from row `from`).
fn decodeBlocks(blocks: []const u64, width: u32, height: u32, from: u32, to: u32, out: []u32) void {
    const n = etc1.blocksOf(width, height);
    var by = from / 4;
    while (by * 4 < to) : (by += 1) for (0..n[0]) |bx| {
        const decoded = etc1.decodeBlock(blocks[by * n[0] + bx]);
        for (0..4) |y| for (0..4) |x| {
            const px = bx * 4 + x;
            const py = by * 4 + y;
            if (px < width and py >= from and py < to) out[(py - from) * width + px] = decoded[y * 4 + x];
        };
    };
}

/// ETC1 `blocks` (`width` by `height` pixels) laid out for the GPU in
/// `order`, to cover `screen`.
fn fromBlocks(gpa: std.mem.Allocator, blocks: []const u64, width: u32, height: u32, screen: Screen, order: etc1.ByteOrder) !Prepared {
    // The image's rows the screen's last ones show, decoded.
    const first = firstShownRow(width, height, screen);
    const texels = try gpa.alloc(u32, @as(usize, width) * (height - first));
    defer gpa.free(texels);
    decodeBlocks(blocks, width, height, first, height, texels);
    const bottom = try shownRows(gpa, texels, width, height, first, screen);
    errdefer gpa.free(bottom);
    const out = try gpa.alloc(u8, etc1.imageSize(width, height));
    @memset(out, 0);
    etc1.upload(out, width, height, blocks, order);
    return .{ .data = out, .width = width, .height = height, .kind = .{ .etc1 = order }, .bottom = bottom };
}

/// `pixels` (`width` by `height`) ready for the GPU, as `kind`, to cover
/// `screen`.
pub fn fromPixels(gpa: std.mem.Allocator, pixels: []const u32, width: u32, height: u32, screen: Screen, kind: Kind) !Prepared {
    switch (kind) {
        .etc1 => |order| {
            const n = etc1.blocksOf(width, height);
            const blocks = try gpa.alloc(u64, n[0] * n[1]);
            defer gpa.free(blocks);
            etc1.encode(pixels, width, height, blocks);
            return fromBlocks(gpa, blocks, width, height, screen, order);
        },
        .bgr565, .rgb565 => {
            const first = firstShownRow(width, height, screen);
            // The texels from `first` on, as the GPU has them.
            const texels = try gpa.alloc(u32, @as(usize, width) * (height - first));
            defer gpa.free(texels);
            const out = try gpa.alloc(u8, @as(usize, width) * height * 2);
            errdefer gpa.free(out);
            for (0..height) |y| for (0..width) |x| {
                const px = pixels[y * width + x];
                const v = dither565(px, @intCast(x), @intCast(y));
                // Red and blue swapped for red at the top.
                const stored = if (kind == .rgb565) (v & 0x07e0) | (v >> 11) | (v << 11) else v;
                std.mem.writeInt(u16, out[(y * width + x) * 2 ..][0..2], stored, .little);
                if (y >= first) texels[(y - first) * width + x] = expand565(v);
            };
            const bottom = try shownRows(gpa, texels, width, height, first, screen);
            return .{ .data = out, .width = width, .height = height, .kind = kind, .bottom = bottom };
        },
    }
}

/// The part of a `width` by `height` image drawn to cover `screen`
/// (scaled to fill it, cropped in the middle): its left, top, width and
/// height, in the image's pixels.
pub fn shownPart(width: u32, height: u32, screen_width: u32, screen_height: u32) [4]f64 {
    const sw: f64 = @floatFromInt(width);
    const sh: f64 = @floatFromInt(height);
    const dw: f64 = @floatFromInt(screen_width);
    const dh: f64 = @floatFromInt(screen_height);
    const scale = @max(dw / sw, dh / sh);
    const vw = dw / scale;
    const vh = dh / scale;
    return .{ (sw - vw) / 2, (sh - vh) / 2, vw, vh };
}

/// Where in the image (`width` by `height`) screen row `y` samples, as
/// the GPU's filtering does: between texel centres.
fn sampleRow(width: u32, height: u32, screen: Screen, y: u32) f64 {
    const part = shownPart(width, height, screen.width, screen.height);
    return part[1] + (@as(f64, @floatFromInt(y)) + 0.5) * part[3] / @as(f64, @floatFromInt(screen.height)) - 0.5;
}

/// The first of the image's rows the screen's last `screen.bottom_rows`
/// rows show.
fn firstShownRow(width: u32, height: u32, screen: Screen) u32 {
    const rows = @min(screen.bottom_rows, screen.height);
    const v = sampleRow(width, height, screen, screen.height - rows);
    return @intFromFloat(std.math.clamp(@floor(v), 0, @as(f64, @floatFromInt(height - 1))));
}

/// The screen's last `screen.bottom_rows` rows, as the GPU draws the image
/// there: each pixel filtered from the four texels around where it
/// samples. `texels` are the image's (`width` by `height`) from row
/// `first` on, as the GPU has them.
fn shownRows(gpa: std.mem.Allocator, texels: []const u32, width: u32, height: u32, first: u32, screen: Screen) ![]u32 {
    const rows = @min(screen.bottom_rows, screen.height);
    const out = try gpa.alloc(u32, @as(usize, screen.width) * rows);
    const part = shownPart(width, height, screen.width, screen.height);
    const last_x: f64 = @floatFromInt(width - 1);
    const last_y: f64 = @floatFromInt(height - 1);
    for (0..rows) |row| {
        const v = std.math.clamp(sampleRow(width, height, screen, @intCast(screen.height - rows + row)), 0, last_y);
        const y0: u32 = @intFromFloat(@floor(v));
        const y1 = @min(y0 + 1, height - 1);
        const fy = v - @floor(v);
        for (0..screen.width) |x| {
            const u = std.math.clamp(part[0] + (@as(f64, @floatFromInt(x)) + 0.5) * part[2] / @as(f64, @floatFromInt(screen.width)) - 0.5, 0, last_x);
            const x0: u32 = @intFromFloat(@floor(u));
            const x1 = @min(x0 + 1, width - 1);
            const fx = u - @floor(u);
            const at = struct {
                fn texel(t: []const u32, w: u32, f: u32, tx: u32, ty: u32) u32 {
                    return t[(ty - @min(ty, f)) * w + tx];
                }
            }.texel;
            const a = at(texels, width, first, x0, y0);
            const b = at(texels, width, first, x1, y0);
            const c = at(texels, width, first, x0, y1);
            const d = at(texels, width, first, x1, y1);
            var px: u32 = 0xff000000;
            inline for (.{ 16, 8, 0 }) |shift| {
                const ch = struct {
                    fn of(p: u32, sh: u5) f64 {
                        return @floatFromInt(p >> sh & 0xff);
                    }
                }.of;
                const top = ch(a, shift) * (1 - fx) + ch(b, shift) * fx;
                const bot = ch(c, shift) * (1 - fx) + ch(d, shift) * fx;
                px |= @as(u32, @intFromFloat(@round(top * (1 - fy) + bot * fy))) << shift;
            }
            out[row * screen.width + x] = px;
        }
    }
    return out;
}

/// A BGR565 pixel (red in the low bits) as the GPU shows it.
fn expand565(v: u16) u32 {
    const r: u32 = v & 31;
    const g: u32 = v >> 5 & 63;
    const b: u32 = v >> 11;
    return 0xff000000 | ((r << 3) | (r >> 2)) << 16 | ((g << 2) | (g >> 4)) << 8 | ((b << 3) | (b >> 2));
}

/// Scales `src` (`sw` by `sh`) to cover `dst` (`dw` by `dh`), cropping
/// what is left over equally on either side; each pixel the average of
/// those it covers.
pub fn cover(src: []const u32, sw: u32, sh: u32, dst: []u32, dw: u32, dh: u32) void {
    const part = shownPart(sw, sh, dw, dh);
    const scale = @as(f64, @floatFromInt(dw)) / part[2];
    const ox = part[0];
    const oy = part[1];
    for (0..dh) |y| {
        const y0 = span(oy + @as(f64, @floatFromInt(y)) / scale, sh);
        const y1 = @max(spanEnd(oy + @as(f64, @floatFromInt(y + 1)) / scale, sh), y0 + 1);
        for (0..dw) |x| {
            const x0 = span(ox + @as(f64, @floatFromInt(x)) / scale, sw);
            const x1 = @max(spanEnd(ox + @as(f64, @floatFromInt(x + 1)) / scale, sw), x0 + 1);
            var sum: [3]u32 = .{ 0, 0, 0 };
            for (y0..@min(y1, sh)) |sy| for (x0..@min(x1, sw)) |sx| {
                const px = src[sy * sw + sx];
                sum[0] += px >> 16 & 0xff;
                sum[1] += px >> 8 & 0xff;
                sum[2] += px & 0xff;
            };
            const count: u32 = @intCast((@min(y1, sh) - y0) * (@min(x1, sw) - x0));
            dst[y * dw + x] = 0xff000000 | (sum[0] / count) << 16 | (sum[1] / count) << 8 | sum[2] / count;
        }
    }
}

/// The first source pixel at `v`, and the one after the last before `v`.
fn span(v: f64, limit: u32) usize {
    return @intFromFloat(std.math.clamp(@floor(v), 0, @as(f64, @floatFromInt(limit - 1))));
}

fn spanEnd(v: f64, limit: u32) usize {
    return @intFromFloat(std.math.clamp(@round(v), 0, @as(f64, @floatFromInt(limit))));
}

/// A 4x4 ordered dither, in eighths of a 5-bit step.
const bayer = [4][4]u8{ .{ 0, 8, 2, 10 }, .{ 12, 4, 14, 6 }, .{ 3, 11, 1, 9 }, .{ 15, 7, 13, 5 } };

/// 0xAARRGGBB as BGR565 (the GPU's: red in the low 5 bits), dithered by
/// its place.
fn dither565(px: u32, x: u32, y: u32) u16 {
    const t: u32 = bayer[y & 3][x & 3];
    const r: u32 = @min((px >> 16 & 0xff) + t / 2, 255) >> 3;
    const g: u32 = @min((px >> 8 & 0xff) + t / 4, 255) >> 2;
    const b: u32 = @min((px & 0xff) + t / 2, 255) >> 3;
    return @intCast(r | g << 5 | b << 11);
}

/// Makes the background image ready on a thread: `want` says which (or
/// none), and `poll` (each turn of the shell's loop) gives what is ready.
pub const Loader = struct {
    gpa: std.mem.Allocator,
    screen: Screen,
    /// How the image wanted is made ready.
    kind: Kind = .bgr565,
    /// The image wanted, and the one last given by `poll`.
    wanted: appearance.ImagePath = .{},
    given: appearance.ImagePath = .{},
    job: ?*Job = null,

    const Job = struct {
        path: appearance.ImagePath,
        kind: Kind,
        thread: std.Thread = undefined,
        done: std.atomic.Value(bool) = .init(false),
        result: anyerror!Prepared = error.NotDone,

        fn run(j: *Job, l: *const Loader) void {
            j.result = prepare(l.gpa, j.path.slice().?, l.screen, j.kind);
            j.done.store(true, .release);
        }
    };

    pub const Outcome = union(enum) {
        /// The image wanted, ready (the caller frees it).
        image: Prepared,
        /// No image is wanted any more.
        none,
        /// It could not be read (or is not a PNG or a built-in one).
        failed: anyerror,
    };

    pub fn init(gpa: std.mem.Allocator, width: u32, height: u32, bottom_rows: u32) Loader {
        return .{ .gpa = gpa, .screen = .{ .width = width, .height = height, .bottom_rows = bottom_rows } };
    }

    /// Waits for the job under way, and lets it go.
    pub fn deinit(l: *Loader) void {
        if (l.job) |j| {
            j.thread.join();
            if (j.result) |*p| p.deinit(l.gpa) else |_| {}
            l.gpa.destroy(j);
            l.job = null;
        }
    }

    /// The image to show (null: none), made ready as `kind`.
    pub fn want(l: *Loader, path: ?[]const u8, kind: Kind) void {
        l.wanted = if (path) |p| .of(p) else .{};
        l.kind = kind;
    }

    /// What is ready since the last call, if anything changed: starts
    /// making the image wanted when nothing else is being made.
    pub fn poll(l: *Loader) ?Outcome {
        if (l.job) |j| {
            if (!j.done.load(.acquire)) return null;
            j.thread.join();
            l.job = null;
            defer l.gpa.destroy(j);
            // Wanted still: it is given; otherwise, made for nothing.
            if (std.meta.eql(j.path, l.wanted)) {
                l.given = j.path;
                if (j.result) |p| return .{ .image = p } else |err| return .{ .failed = err };
            }
            if (j.result) |*p| p.deinit(l.gpa) else |_| {}
        }
        if (std.meta.eql(l.wanted, l.given)) return null;
        if (l.wanted.slice() == null) {
            l.given = .{};
            return .none;
        }
        const j = l.gpa.create(Job) catch |err| return .{ .failed = err };
        j.* = .{ .path = l.wanted, .kind = l.kind };
        j.thread = std.Thread.spawn(.{}, Job.run, .{ j, l }) catch |err| {
            l.gpa.destroy(j);
            l.given = l.wanted;
            return .{ .failed = err };
        };
        l.job = j;
        return null;
    }
};

// --- Tests ------------------------------------------------------------------

const testing = std.testing;
const linux = std.os.linux;

test "an image is scaled to cover the screen, cropped in the middle" {
    // 4 by 2: left half red, right half blue, a green column in the
    // middle two.
    const src = [_]u32{ 0xffff0000, 0xff00ff00, 0xff00ff00, 0xff0000ff, 0xffff0000, 0xff00ff00, 0xff00ff00, 0xff0000ff };
    // Onto a square: the middle two columns, each 2 by 2.
    var dst: [16]u32 = undefined;
    cover(&src, 4, 2, &dst, 4, 4);
    for (dst) |px| try testing.expectEqual(@as(u32, 0xff00ff00), px);
    // Halved: averages.
    var half: [2]u32 = undefined;
    cover(&src, 4, 2, &half, 2, 1);
    try testing.expectEqual(@as(u32, 0xff7f7f00), half[0]);
    try testing.expectEqual(@as(u32, 0xff007f7f), half[1]);
}

test "BGR565 is dithered: a level between two steps comes out as both" {
    const pixels: [16]u32 = @splat(0xff848484);
    var p = try fromPixels(testing.allocator, &pixels, 4, 4, .{ .width = 4, .height = 4, .bottom_rows = 0 }, .bgr565);
    defer p.deinit(testing.allocator);
    var low: usize = 0;
    var high: usize = 0;
    for (0..16) |i| {
        const red = std.mem.readInt(u16, p.data[i * 2 ..][0..2], .little) & 31;
        if (red == 0x84 >> 3) low += 1 else if (red == (0x84 >> 3) + 1) high += 1;
    }
    try testing.expect(low > 0 and high > 0 and low + high == 16);
}

test "the bottom rows are kept as the GPU shows them, for the dock's overlay (on a screen its size)" {
    var pixels: [8 * 8]u32 = undefined;
    for (&pixels, 0..) |*px, i| px.* = 0xff000000 | @as(u32, @intCast(i * 4)) << 16 | @as(u32, @intCast(i * 3)) << 8 | 0x40;
    // ETC1: the blocks decoded.
    var e = try fromPixels(testing.allocator, &pixels, 8, 8, .{ .width = 8, .height = 8, .bottom_rows = 3 }, .{ .etc1 = .standard });
    defer e.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 8 * 3), e.bottom.len);
    var blocks: [4]u64 = undefined;
    etc1.encode(&pixels, 8, 8, &blocks);
    try testing.expectEqual(etc1.decodeBlock(blocks[3])[1 * 4 + 2], e.bottom[0 * 8 + 6]);
    try testing.expectEqual(etc1.decodeBlock(blocks[2])[3 * 4 + 1], e.bottom[2 * 8 + 1]);
    // BGR565: the dithered pixels, widened again.
    var r = try fromPixels(testing.allocator, &pixels, 8, 8, .{ .width = 8, .height = 8, .bottom_rows = 2 }, .bgr565);
    defer r.deinit(testing.allocator);
    const v = std.mem.readInt(u16, r.data[(7 * 8 + 5) * 2 ..][0..2], .little);
    try testing.expectEqual(expand565(v), r.bottom[1 * 8 + 5]);
    try testing.expectEqual(@as(u32, 0xffffffff), expand565(0xffff));
}

test "the loader makes the image wanted on a thread, and says when none is" {
    // A 40 by 30 PNG, shown on a 16 by 16 screen: kept at its size (the
    // GPU scales it).
    var pixels: [40 * 30]u32 = undefined;
    for (&pixels, 0..) |*px, i| px.* = 0xff000000 | @as(u32, @intCast(i % 40 * 6)) << 16 | 0x4080;
    const data = try png.encode(testing.allocator, &pixels, 40, 30);
    defer testing.allocator.free(data);
    var path_buf: [64]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, "/tmp/dazzle-background-test-{d}.png", .{linux.getpid()}, 0);
    try sys.files.writeNew(path, data);
    defer _ = linux.unlink(path);

    var l: Loader = .init(testing.allocator, 16, 16, 3);
    defer l.deinit();
    try testing.expect(l.poll() == null);
    l.want(path, .{ .etc1 = .standard });
    const outcome = while (true) {
        if (l.poll()) |o| break o;
        std.Thread.yield() catch {};
    };
    var image = outcome.image;
    defer image.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, etc1.imageSize(40, 30)), image.data.len);
    try testing.expectEqual(@as(u32, 40), image.width);
    try testing.expectEqual(@as(usize, 16 * 3), image.bottom.len);
    // Nothing more, until another is wanted; then none.
    try testing.expect(l.poll() == null);
    l.want(null, .bgr565);
    try testing.expect(l.poll().? == .none);
    // One that is not there fails.
    l.want("/tmp/dazzle-background-test-missing.png", .bgr565);
    const missing = while (true) {
        if (l.poll()) |o| break o;
        std.Thread.yield() catch {};
    };
    try testing.expect(missing == .failed);
}

test "a built-in background's blocks are used as they are, whatever the screen's size" {
    var pixels: [8 * 8]u32 = undefined;
    for (&pixels, 0..) |*px, i| px.* = 0xff000000 | @as(u32, @intCast(i * 4)) << 16 | 0x2040;
    var blocks: [4]u64 = undefined;
    etc1.encode(&pixels, 8, 8, &blocks);
    var file: [12 + 4 * 8]u8 = undefined;
    @memcpy(file[0..4], "DZE1");
    std.mem.writeInt(u32, file[4..8], 8, .little);
    std.mem.writeInt(u32, file[8..12], 8, .little);
    for (blocks, 0..) |b, i| std.mem.writeInt(u64, file[12 + i * 8 ..][0..8], b, .little);

    // As ETC1: the blocks, laid out, not compressed again, on a screen its
    // size or another.
    var want: [etc1.imageSize(8, 8)]u8 = @splat(0);
    etc1.upload(&want, 8, 8, &blocks, .reversed);
    var same = try fromEtc1File(testing.allocator, &file, .{ .width = 8, .height = 8, .bottom_rows = 2 }, .{ .etc1 = .reversed });
    defer same.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &want, same.data);
    try testing.expectEqual(etc1.decodeBlock(blocks[2])[3 * 4 + 1], same.bottom[1 * 8 + 1]);
    var wide = try fromEtc1File(testing.allocator, &file, .{ .width = 16, .height = 4, .bottom_rows = 1 }, .{ .etc1 = .reversed });
    defer wide.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &want, wide.data);
    try testing.expectEqual(@as(usize, 16), wide.bottom.len);

    // BGR565: decoded, at its own size.
    var small = try fromEtc1File(testing.allocator, &file, .{ .width = 4, .height = 4, .bottom_rows = 0 }, .bgr565);
    defer small.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 8 * 8 * 2), small.data.len);

    // Not one: refused.
    try testing.expectError(error.NotEtc1, fromEtc1File(testing.allocator, "PNG?", .{ .width = 8, .height = 8, .bottom_rows = 0 }, .bgr565));
    try testing.expectError(error.NotEtc1, fromEtc1File(testing.allocator, file[0..20], .{ .width = 8, .height = 8, .bottom_rows = 0 }, .bgr565));
}

test "an image covers the screen: scaled to fill it, cropped in the middle" {
    // 1920 by 1080 on 2048 by 1080: all its width, a little of its height.
    const part = shownPart(1920, 1080, 2048, 1080);
    try testing.expectApproxEqAbs(@as(f64, 0), part[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1920), part[2], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1012.5), part[3], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 33.75), part[1], 1e-9);
    // Only an image too big for the GPU, or much bigger than the screen,
    // is scaled first.
    const screen: Screen = .{ .width = 1920, .height = 1080, .bottom_rows = 0 };
    try testing.expect(!shrinkFirst(1920, 1080, screen));
    try testing.expect(!shrinkFirst(1024, 768, screen));
    try testing.expect(shrinkFirst(4000, 3000, screen));
    try testing.expect(shrinkFirst(2560, 1440, .{ .width = 1024, .height = 600, .bottom_rows = 0 }));
}

test "the bottom rows of a scaled image are filtered as the GPU filters them" {
    // Two columns, black and white, stretched across four: the outer
    // pixels each column's own, the middle two between.
    const pixels = [_]u32{ 0xff000000, 0xffffffff, 0xff000000, 0xffffffff };
    var p = try fromPixels(testing.allocator, &pixels, 2, 2, .{ .width = 4, .height = 4, .bottom_rows = 1 }, .bgr565);
    defer p.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 0xff000000), p.bottom[0]);
    try testing.expectEqual(@as(u32, 0xffffffff), p.bottom[3]);
    try testing.expectEqual(@as(u32, 0xff404040), p.bottom[1]);
    try testing.expectEqual(@as(u32, 0xffbfbfbf), p.bottom[2]);
}
