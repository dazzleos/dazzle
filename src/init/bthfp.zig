//! Hands-free (HFP, as its audio gateway) to Bluetooth speakers and
//! headphones, for what they tell of themselves: how full their battery
//! is, and whether they are charging. No calls are made, so no voice is
//! carried. Run in the device's A2DP process (bta2dp.zig): the device's
//! hands-free channel found over SDP, RFCOMM (over L2CAP) opened to it,
//! and its AT commands answered as a phone would, from the service level
//! connection on. A battery is told by HFP 1.7's battery indicator
//! (AT+BIEV), Apple's AT+IPHONEACCEV, or Android's AT+XEVENT.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const mgmt = @import("btmgmt.zig");
const bthid = @import("bthid.zig");

const Address = sys.bluetooth.Address;
const Power = sys.bluetooth.Power;
const print = sys.print;

const psm_rfcomm = 3;
/// Hands-free's service class (the device's end).
const uuid_handsfree = 0x111e;
const uuid_rfcomm = 0x0003;

/// Our features (AT+BRSF): HF indicators (the battery's).
const ag_features = 1 << 10;
/// HF indicator 2: the battery, 0 to 100.
const indicator_battery = 2;

// --- RFCOMM ---------------------------------------------------------------

const sabm = 0x2f;
const ua = 0x63;
const dm = 0x0f;
const disc = 0x43;
const uih = 0xef;
const pf = 0x10;

/// The multiplexer's commands (on DLCI 0), by type.
const mcc_pn = 0x20;
const mcc_msc = 0x38;
const mcc_rpn = 0x24;
const mcc_rls = 0x14;
const mcc_test = 0x08;
const mcc_nsc = 0x04;

/// Credits given at a time (with credit-based flow control).
const credits = 7;
/// The largest frame asked for.
const frame_size = 127;

const crc_table = blk: {
    @setEvalBranchQuota(4000);
    var t: [256]u8 = undefined;
    for (&t, 0..) |*e, i| {
        var c: u8 = i;
        for (0..8) |_| c = if (c & 1 != 0) (c >> 1) ^ 0xe0 else c >> 1;
        e.* = c;
    }
    break :blk t;
};

/// A frame's check sequence, over `bytes`.
pub fn fcs(bytes: []const u8) u8 {
    var c: u8 = 0xff;
    for (bytes) |b| c = crc_table[c ^ b];
    return 0xff - c;
}

/// A frame: to `dlci`, `control` (with its poll/final bit), `data`; with
/// `credit` given first (a UIH frame with the poll bit). Its length.
pub fn encodeFrame(out: []u8, dlci: u6, command: bool, control: u8, credit: ?u8, data: []const u8) usize {
    // The initiator's commands (and data) have C/R set; its answers not.
    out[0] = @as(u8, dlci) << 2 | @as(u8, @intFromBool(command)) << 1 | 1;
    out[1] = control | (if (credit != null) @as(u8, pf) else 0);
    var n: usize = 2;
    if (data.len < 128) {
        out[n] = @intCast(data.len << 1 | 1);
        n += 1;
    } else {
        out[n] = @truncate(data.len << 1);
        out[n + 1] = @intCast(data.len >> 7);
        n += 2;
    }
    const header = n;
    if (credit) |c| {
        out[n] = c;
        n += 1;
    }
    @memcpy(out[n..][0..data.len], data);
    n += data.len;
    // UIH's covers only the address and control; the others', the length too.
    out[n] = fcs(out[0..if (control & ~@as(u8, pf) == uih) 2 else header]);
    return n + 1;
}

pub const Frame = struct {
    dlci: u6,
    /// The control, without its poll/final bit.
    control: u8,
    pf: bool,
    credit: ?u8,
    data: []const u8,

    pub fn parse(bytes: []const u8, cfc: bool) ?Frame {
        if (bytes.len < 4) return null;
        var n: usize = 3;
        var len: usize = bytes[2] >> 1;
        if (bytes[2] & 1 == 0) {
            if (bytes.len < 5) return null;
            len |= @as(usize, bytes[3]) << 7;
            n = 4;
        }
        const control = bytes[1] & ~@as(u8, pf);
        const p = bytes[1] & pf != 0;
        var credit: ?u8 = null;
        if (control == uih and p and cfc) {
            if (n >= bytes.len) return null;
            credit = bytes[n];
            n += 1;
        }
        if (n + len + 1 > bytes.len) return null;
        return .{ .dlci = @intCast(bytes[0] >> 2), .control = control, .pf = p, .credit = credit, .data = bytes[n..][0..len] };
    }
};

/// A multiplexer command or answer (in a UIH frame on DLCI 0).
pub fn encodeMcc(out: []u8, kind: u8, command: bool, values: []const u8) []u8 {
    out[0] = kind << 2 | @as(u8, @intFromBool(command)) << 1 | 1;
    out[1] = @intCast(values.len << 1 | 1);
    @memcpy(out[2..][0..values.len], values);
    return out[0 .. 2 + values.len];
}

/// An RFCOMM session (as its initiator) and its one channel.
const Rfcomm = struct {
    fd: linux.fd_t,
    dlci: u6,
    /// Credit-based flow control: credits we may send with, and those
    /// we have given and not yet seen used.
    cfc: bool = false,
    tx_credits: usize = 0,
    rx_credits: usize = 0,
    /// What waits for credits to be sent.
    queued: [1024]u8 = undefined,
    queued_len: usize = 0,
    buf: [1024]u8 = undefined,

    fn send(r: *Rfcomm, dlci: u6, command: bool, control: u8, credit: ?u8, data: []const u8) void {
        var frame: [frame_size + 8]u8 = undefined;
        const n = encodeFrame(&frame, dlci, command, control, credit, data);
        _ = linux.sendto(r.fd, &frame, n, linux.MSG.NOSIGNAL, null, 0);
    }

    fn mcc(r: *Rfcomm, kind: u8, command: bool, values: []const u8) void {
        var b: [16]u8 = undefined;
        r.send(0, true, uih, null, encodeMcc(&b, kind, command, values));
    }

    /// Waits for a frame on `dlci` with control `want` (or DM, refused);
    /// others meanwhile are handled.
    fn expect(r: *Rfcomm, dlci: u6, want: u8, ctx: anytype) !void {
        const until = sys.nowNs() + 10 * std.time.ns_per_s;
        while (true) {
            const now = sys.nowNs();
            if (now >= until) return error.TimedOut;
            const bytes = try recv(r.fd, &r.buf, @intCast((until - now) / std.time.ns_per_ms + 1));
            const f = Frame.parse(bytes, r.cfc) orelse continue;
            if (f.dlci == dlci and f.control == want) return;
            if (f.dlci == dlci and f.control == dm) return error.Refused;
            r.handle(f, ctx);
        }
    }

    /// Waits for the answer to a multiplexer command of `kind`: its values.
    fn expectMcc(r: *Rfcomm, kind: u8, ctx: anytype) ![]const u8 {
        const until = sys.nowNs() + 10 * std.time.ns_per_s;
        while (true) {
            const now = sys.nowNs();
            if (now >= until) return error.TimedOut;
            const bytes = try recv(r.fd, &r.buf, @intCast((until - now) / std.time.ns_per_ms + 1));
            const f = Frame.parse(bytes, r.cfc) orelse continue;
            if (f.dlci == 0 and f.control == uih and f.data.len >= 2 and f.data[0] >> 2 == kind and f.data[0] & 2 == 0)
                return f.data[2..][0..@min(f.data[1] >> 1, f.data.len - 2)];
            if (f.dlci == r.dlci and f.control == dm) return error.Refused;
            r.handle(f, ctx);
        }
    }

    /// A frame from the device: the multiplexer's commands answered, and
    /// the channel's data given to `ctx.received`.
    fn handle(r: *Rfcomm, f: Frame, ctx: anytype) void {
        if (f.control == disc) {
            r.send(f.dlci, false, ua | pf, null, &.{});
            if (f.dlci == 0 or f.dlci == r.dlci) ctx.closed();
            return;
        }
        if (f.control == dm and (f.dlci == 0 or f.dlci == r.dlci)) return ctx.closed();
        if (f.control != uih) return;
        if (f.dlci == 0) {
            if (f.data.len < 2) return;
            const kind = f.data[0] >> 2;
            // Answers need nothing; commands are echoed (as answers).
            if (f.data[0] & 2 == 0) return;
            const len = @min(f.data[1] >> 1, f.data.len - 2);
            const values = f.data[2..][0..len];
            switch (kind) {
                mcc_msc, mcc_rpn, mcc_rls, mcc_test => r.mcc(kind, false, values),
                mcc_pn => {
                    // Its own negotiation: taken as it is (credits too).
                    var v: [8]u8 = undefined;
                    if (values.len < 8) return;
                    @memcpy(&v, values[0..8]);
                    if (v[1] & 0xf0 == 0xf0) v[1] = (v[1] & 0x0f) | 0xe0;
                    r.mcc(mcc_pn, false, &v);
                },
                else => r.mcc(mcc_nsc, false, &.{f.data[0]}),
            }
            return;
        }
        if (f.dlci != r.dlci) return;
        if (f.credit) |c| {
            r.tx_credits += c;
            r.flush();
        }
        if (f.data.len == 0) return;
        if (r.cfc) {
            r.rx_credits -|= 1;
            if (r.rx_credits < credits / 2) {
                const give = credits - r.rx_credits;
                r.send(r.dlci, true, uih, @intCast(give), &.{});
                r.rx_credits += give;
            }
        }
        ctx.received(f.data);
    }

    /// Sends `data` on the channel (when it has the credits to).
    fn write(r: *Rfcomm, data: []const u8) void {
        if (r.queued_len + data.len > r.queued.len) return;
        @memcpy(r.queued[r.queued_len..][0..data.len], data);
        r.queued_len += data.len;
        r.flush();
    }

    fn flush(r: *Rfcomm) void {
        var sent: usize = 0;
        while (sent < r.queued_len) {
            if (r.cfc and r.tx_credits == 0) break;
            const n = @min(r.queued_len - sent, frame_size);
            r.send(r.dlci, true, uih, null, r.queued[sent..][0..n]);
            if (r.cfc) r.tx_credits -= 1;
            sent += n;
        }
        std.mem.copyForwards(u8, r.queued[0 .. r.queued_len - sent], r.queued[sent..r.queued_len]);
        r.queued_len -= sent;
    }
};

fn recv(fd: linux.fd_t, buf: []u8, timeout_ms: i32) ![]u8 {
    var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    if (linux.poll(&pfd, 1, timeout_ms) == 0) return error.TimedOut;
    const rc = linux.read(fd, buf.ptr, buf.len);
    if (linux.errno(rc) != .SUCCESS) return sys.errorFromErrno(linux.errno(rc));
    if (rc == 0) return error.Disconnected;
    return buf[0..rc];
}

// --- SDP: where the device's hands-free is -------------------------------

/// The RFCOMM channel in a record's protocol descriptor list (attribute
/// 4: ((L2CAP), (RFCOMM, channel))), in SDP's answer `lists`.
pub fn rfcommChannel(lists: []const u8) ?u8 {
    var channel: ?u8 = null;
    bthid.eachAttribute(lists, &channel, struct {
        fn f(out: *?u8, id: u16, v: bthid.Element) void {
            if (id != 0x0004 or v.kind != .sequence or out.* != null) return;
            var p: usize = 0;
            while (bthid.Element.next(v.data, &p)) |proto| {
                if (proto.kind != .sequence) continue;
                var q: usize = 0;
                const uuid = bthid.Element.next(proto.data, &q) orelse continue;
                if (uuid.kind != .uuid or sdpUuid16(uuid.data) != uuid_rfcomm) continue;
                const ch = bthid.Element.next(proto.data, &q) orelse continue;
                const n = ch.uint() orelse continue;
                if (n >= 1 and n <= 30) out.* = @intCast(n);
            }
        }
    }.f);
    return channel;
}

/// A 16-bit UUID as SDP writes it (big-endian): in 2 bytes, 4, or 16 (on
/// the Bluetooth base UUID).
fn sdpUuid16(bytes: []const u8) ?u16 {
    const base = [_]u8{ 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0x80, 0x5f, 0x9b, 0x34, 0xfb };
    return switch (bytes.len) {
        2 => std.mem.readInt(u16, bytes[0..2], .big),
        4 => if (bytes[0] == 0 and bytes[1] == 0) std.mem.readInt(u16, bytes[2..4], .big) else null,
        16 => if (bytes[0] == 0 and bytes[1] == 0 and std.mem.eql(u8, bytes[4..], &base)) std.mem.readInt(u16, bytes[2..4], .big) else null,
        else => null,
    };
}

// --- AT: answered as a phone would -----------------------------------------

/// What the device has said of its battery.
pub const Heard = struct {
    percent: ?u8 = null,
    power: ?Power = null,
};

/// The service level connection's state, and what is answered.
pub const At = struct {
    /// Set up (AT+CMER answered).
    connected: bool = false,
    line: [256]u8 = undefined,
    line_len: usize = 0,

    /// Takes `bytes` from the device: each whole command answered into
    /// `reply` (by `send(ctx, text)`), and what it says of its battery
    /// given to `ctx.heard`.
    pub fn take(a: *At, bytes: []const u8, ctx: anytype) void {
        for (bytes) |b| {
            if (b == '\r' or b == '\n') {
                if (a.line_len > 0) a.command(a.line[0..a.line_len], ctx);
                a.line_len = 0;
            } else if (a.line_len < a.line.len) {
                a.line[a.line_len] = b;
                a.line_len += 1;
            }
        }
    }

    fn command(a: *At, cmd: []const u8, ctx: anytype) void {
        const ok = "\r\nOK\r\n";
        const err = "\r\nERROR\r\n";
        if (startsWith(cmd, "AT+BRSF=")) {
            ctx.send(std.fmt.comptimePrint("\r\n+BRSF: {d}\r\n", .{ag_features}) ++ ok);
        } else if (eql(cmd, "AT+CIND=?")) {
            ctx.send("\r\n+CIND: (\"service\",(0,1)),(\"call\",(0,1)),(\"callsetup\",(0-3)),(\"callheld\",(0-2)),(\"signal\",(0-5)),(\"roam\",(0,1)),(\"battchg\",(0-5))\r\n" ++ ok);
        } else if (eql(cmd, "AT+CIND?")) {
            ctx.send("\r\n+CIND: 0,0,0,0,0,0,5\r\n" ++ ok);
        } else if (startsWith(cmd, "AT+CMER=")) {
            a.connected = true;
            ctx.send(ok);
        } else if (eql(cmd, "AT+CHLD=?")) {
            ctx.send("\r\n+CHLD: (0)\r\n" ++ ok);
        } else if (eql(cmd, "AT+BIND=?")) {
            ctx.send(std.fmt.comptimePrint("\r\n+BIND: ({d})\r\n", .{indicator_battery}) ++ ok);
        } else if (eql(cmd, "AT+BIND?")) {
            ctx.send(std.fmt.comptimePrint("\r\n+BIND: {d},1\r\n", .{indicator_battery}) ++ ok);
        } else if (startsWith(cmd, "AT+BIEV=")) {
            var it = std.mem.splitScalar(u8, cmd["AT+BIEV=".len..], ',');
            const id = number(it.next()) orelse return ctx.send(err);
            const value = number(it.next()) orelse return ctx.send(err);
            if (id == indicator_battery) ctx.heard(.{ .percent = @intCast(@min(value, 100)) });
            ctx.send(ok);
        } else if (startsWith(cmd, "AT+XAPL=")) {
            // Apple's: we take its battery reports (2), and its dock state (4).
            ctx.send("\r\n+XAPL=iPhone,6\r\n" ++ ok);
        } else if (startsWith(cmd, "AT+IPHONEACCEV=")) {
            ctx.heard(appleBattery(cmd["AT+IPHONEACCEV=".len..]));
            ctx.send(ok);
        } else if (startsWith(cmd, "AT+XEVENT=")) {
            ctx.heard(androidBattery(cmd["AT+XEVENT=".len..]));
            ctx.send(ok);
        } else if (eql(cmd, "AT+COPS?")) {
            ctx.send("\r\n+COPS: 0\r\n" ++ ok);
        } else if (startsWith(cmd, "AT+BIND=") or startsWith(cmd, "AT+CMEE=") or startsWith(cmd, "AT+CLIP=") or
            startsWith(cmd, "AT+CCWA=") or startsWith(cmd, "AT+NREC=") or startsWith(cmd, "AT+VGS=") or
            startsWith(cmd, "AT+VGM=") or startsWith(cmd, "AT+BIA=") or startsWith(cmd, "AT+COPS=") or
            eql(cmd, "AT+CLCC") or eql(cmd, "AT+CNUM") or eql(cmd, "AT+BTRH?") or startsWith(cmd, "AT+XAPL"))
        {
            ctx.send(ok);
        } else {
            // Calls, voice recognition, codecs: none here.
            ctx.send(err);
        }
    }
};

fn startsWith(s: []const u8, prefix: []const u8) bool {
    return s.len >= prefix.len and std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

fn eql(s: []const u8, t: []const u8) bool {
    return std.ascii.eqlIgnoreCase(s, t);
}

fn number(text: ?[]const u8) ?u32 {
    return std.fmt.parseInt(u32, std.mem.trim(u8, text orelse return null, " "), 10) catch null;
}

/// Apple's AT+IPHONEACCEV: a count, then pairs of key and value; key 1
/// the battery (0 to 9: tenths), key 2 docked (charging).
pub fn appleBattery(args: []const u8) Heard {
    var h: Heard = .{};
    var it = std.mem.splitScalar(u8, args, ',');
    const count = number(it.next()) orelse return h;
    for (0..count) |_| {
        const key = number(it.next()) orelse break;
        const value = number(it.next()) orelse break;
        switch (key) {
            1 => {
                // u32: @min with a constant narrows its type to the constant's.
                const tenths: u32 = @min(value + 1, 10);
                h.percent = @intCast(tenths * 10);
            },
            2 => h.power = if (value == 1) .charging else .discharging,
            else => {},
        }
    }
    return h;
}

/// Android's AT+XEVENT=BATTERY,<level>,<levels>,...: the level, of
/// levels 0 to levels - 1.
pub fn androidBattery(args: []const u8) Heard {
    var it = std.mem.splitScalar(u8, args, ',');
    if (!eql(it.next() orelse return .{}, "BATTERY")) return .{};
    const level = number(it.next()) orelse return .{};
    const levels = number(it.next()) orelse return .{};
    if (levels < 2) return .{};
    return .{ .percent = @intCast(@min(level * 100 / (levels - 1), 100)) };
}

// --- The device's hands-free --------------------------------------------

/// Hands-free to a device, once opened: its socket to poll, and what it
/// sends handled as it comes.
pub const Hfp = struct {
    rfcomm: Rfcomm,
    at: At = .{},
    address: Address,
    out: linux.fd_t,
    /// It has gone (Dazzle plays on without it).
    gone: bool = false,

    /// Finds `a`'s hands-free and opens a channel to it.
    pub fn open(h: *Hfp, a: Address, out: linux.fd_t) !void {
        const channel = blk: {
            const sdp = try bthid.connectL2cap(a, bthid.psm_sdp, 0, mgmt.security_low, 10_000);
            defer sys.close(sdp);
            var lists: [4096]u8 = undefined;
            break :blk rfcommChannel(try bthid.sdpQuery(sdp, uuid_handsfree, &lists)) orelse return error.NoHandsfree;
        };
        const sock = try bthid.connectL2cap(a, psm_rfcomm, 0, mgmt.security_medium, 10_000);
        errdefer sys.close(sock);
        h.* = .{ .rfcomm = .{ .fd = sock, .dlci = @intCast(@as(u8, channel) << 1) }, .address = a, .out = out };
        const r = &h.rfcomm;
        r.send(0, true, sabm | pf, null, &.{});
        try r.expect(0, ua, h);
        // The channel's parameters: credit-based flow control asked for.
        r.mcc(mcc_pn, true, &.{ r.dlci, 0xf0, 7, 0, frame_size, 0, 0, credits });
        const pn = try h.rfcomm.expectMcc(mcc_pn, h);
        if (pn.len >= 8 and pn[1] & 0xf0 == 0xe0) {
            r.cfc = true;
            r.tx_credits = pn[7];
            r.rx_credits = credits;
        }
        r.send(r.dlci, true, sabm | pf, null, &.{});
        try r.expect(r.dlci, ua, h);
        // Ready to send and take (RTC, RTR, and valid).
        r.mcc(mcc_msc, true, &.{ @as(u8, r.dlci) << 2 | 3, 0x8d });
        print("dazzle: bluetooth: {f}: hands-free on channel {d}{s}\n", .{ a, channel, if (r.cfc) "" else " (no credits)" });
    }

    pub fn fd(h: *const Hfp) linux.fd_t {
        return if (h.gone) -1 else h.rfcomm.fd;
    }

    /// Its socket is readable: what has come, handled.
    pub fn readable(h: *Hfp) void {
        const bytes = recv(h.rfcomm.fd, &h.rfcomm.buf, 0) catch return h.closed();
        if (Frame.parse(bytes, h.rfcomm.cfc)) |f| h.rfcomm.handle(f, h);
    }

    pub fn close(h: *Hfp) void {
        if (!h.gone) sys.close(h.rfcomm.fd);
        h.gone = true;
    }

    fn closed(h: *Hfp) void {
        if (!h.gone) print("dazzle: bluetooth: {f}: hands-free closed\n", .{h.address});
        h.close();
    }

    fn received(h: *Hfp, data: []const u8) void {
        const was = h.at.connected;
        h.at.take(data, h);
        if (!was and h.at.connected) print("dazzle: bluetooth: {f}: hands-free connected\n", .{h.address});
    }

    fn send(h: *Hfp, text: []const u8) void {
        h.rfcomm.write(text);
    }

    fn heard(h: *Hfp, what: Heard) void {
        if (what.percent) |p| bthid.sayBattery(h.out, p);
        if (what.power) |p| bthid.sayPower(h.out, p);
    }
};

const testing = std.testing;

test "RFCOMM frames: as the specification's examples, and read back" {
    var b: [64]u8 = undefined;
    // SABM on DLCI 0, from the initiator: 03 3f 01 1c.
    try testing.expectEqualSlices(u8, &.{ 0x03, 0x3f, 0x01, 0x1c }, b[0..encodeFrame(&b, 0, true, sabm | pf, null, &.{})]);
    // UA answering it: 03 73 01 d7.
    try testing.expectEqualSlices(u8, &.{ 0x03, 0x73, 0x01, 0xd7 }, b[0..encodeFrame(&b, 0, true, ua | pf, null, &.{})]);
    // Data, with credits given.
    const n = encodeFrame(&b, 4, true, uih, 5, "AT\r");
    const f = Frame.parse(b[0..n], true).?;
    try testing.expectEqual(@as(u6, 4), f.dlci);
    try testing.expectEqual(@as(u8, uih), f.control);
    try testing.expectEqual(@as(?u8, 5), f.credit);
    try testing.expectEqualStrings("AT\r", f.data);
    // A long one (two length bytes).
    const long: [200]u8 = @splat('x');
    var big: [256]u8 = undefined;
    const m = encodeFrame(&big, 4, true, uih, null, &long);
    try testing.expectEqual(@as(usize, 200), Frame.parse(big[0..m], true).?.data.len);
}

test "the hands-free channel, from its SDP record" {
    // ((0x0004: ((uuid 0x0100), (uuid 0x0003, uint8 3)))).
    const lists = [_]u8{ 0x35, 0x13, 0x35, 0x11, 0x09, 0x00, 0x04, 0x35, 0x0c, 0x35, 0x03, 0x19, 0x01, 0x00, 0x35, 0x05, 0x19, 0x00, 0x03, 0x08, 0x03 };
    try testing.expectEqual(@as(?u8, 3), rfcommChannel(&lists));
    try testing.expectEqual(@as(?u8, null), rfcommChannel(&.{ 0x35, 0x00 }));
}

const Recorder = struct {
    said: [1024]u8 = undefined,
    said_len: usize = 0,
    battery: ?u8 = null,
    power: ?Power = null,

    fn send(r: *Recorder, t: []const u8) void {
        @memcpy(r.said[r.said_len..][0..t.len], t);
        r.said_len += t.len;
    }

    fn heard(r: *Recorder, h: Heard) void {
        if (h.percent) |p| r.battery = p;
        if (h.power) |p| r.power = p;
    }

    fn text(r: *Recorder) []const u8 {
        defer r.said_len = 0;
        return r.said[0..r.said_len];
    }
};

test "the service level connection is answered as a phone would, and the battery heard" {
    var at: At = .{};
    var r: Recorder = .{};
    at.take("AT+BRSF=191\r", &r);
    try testing.expectEqualStrings("\r\n+BRSF: 1024\r\n\r\nOK\r\n", r.text());
    at.take("AT+CIND=?\rAT+CIND?\r", &r);
    try testing.expect(std.mem.indexOf(u8, r.text(), "+CIND: 0,0,0,0,0,0,5\r\n\r\nOK") != null);
    // In parts, as it may come.
    at.take("AT+CM", &r);
    try testing.expect(!at.connected);
    at.take("ER=3,0,0,1\r", &r);
    try testing.expect(at.connected);
    try testing.expectEqualStrings("\r\nOK\r\n", r.text());
    at.take("AT+BIND=2\rAT+BIND=?\rAT+BIND?\r", &r);
    try testing.expectEqualStrings("\r\nOK\r\n\r\n+BIND: (2)\r\n\r\nOK\r\n\r\n+BIND: 2,1\r\n\r\nOK\r\n", r.text());
    at.take("AT+BIEV=2,85\r", &r);
    try testing.expectEqual(@as(?u8, 85), r.battery);
    // Apple's: 7 of 9 (80%), and docked.
    at.take("AT+XAPL=0ECC-1234-0100,10\rAT+IPHONEACCEV=2,1,7,2,1\r", &r);
    try testing.expectEqual(@as(?u8, 80), r.battery);
    try testing.expectEqual(@as(?Power, .charging), r.power);
    // Android's: 3 of levels 0 to 5.
    at.take("AT+XEVENT=BATTERY,3,6,90,0\r", &r);
    try testing.expectEqual(@as(?u8, 60), r.battery);
    // No calls.
    _ = r.text();
    at.take("ATD123;\r", &r);
    try testing.expectEqualStrings("\r\nERROR\r\n", r.text());
}
