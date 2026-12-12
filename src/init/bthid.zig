//! Bluetooth keyboards and mice, connected: they become HID devices (and
//! so /dev/input/eventN) as USB ones do.
//!
//! A classic (BR/EDR) one says what its reports are (its HID descriptor)
//! over SDP; then its control and interrupt channels (L2CAP PSMs 17 and
//! 19) are handed to the kernel (HIDP), which does the rest. A Bluetooth
//! LE one is HID over GATT: its HID services' report map and reports are
//! found and read over ATT, and each service becomes a uhid device; its
//! reports, as they come, are written to it (and the keyboard's lights,
//! from it, are written back). That runs in a process of its own for as
//! long as the device is connected (`runLe`), which also says how full
//! its battery is (the Battery Service), as it changes.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const mgmt = @import("btmgmt.zig");

const Address = sys.bluetooth.Address;
const print = sys.print;

pub const psm_sdp = 1;
pub const psm_hid_control = 0x11;
pub const psm_hid_interrupt = 0x13;
const cid_att = 4;

/// The longest HID descriptor (report map) kept.
pub const max_descriptor = 2048;

/// struct sockaddr_l2.
pub const SockaddrL2 = extern struct {
    family: u16 = mgmt.af_bluetooth,
    psm: u16 = 0,
    bdaddr: [6]u8 = @splat(0),
    cid: u16 = 0,
    bdaddr_type: u8 = 0,
};

/// An L2CAP channel to `a`: PSM `psm` (classic), or the fixed channel
/// `cid` (LE), at security `level`; connected within `timeout_ms`.
pub fn connectL2cap(a: Address, psm: u16, cid: u16, level: u8, timeout_ms: i32) !linux.fd_t {
    const fd: linux.fd_t = @intCast(try sys.check(linux.socket(mgmt.af_bluetooth, linux.SOCK.SEQPACKET | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, mgmt.btproto_l2cap)));
    errdefer sys.close(fd);
    if (a.isLe()) {
        const local: SockaddrL2 = .{ .cid = std.mem.nativeToLittle(u16, cid), .bdaddr_type = @intFromEnum(Address.Kind.le_public) };
        _ = try sys.check(linux.bind(fd, @ptrCast(&local), @sizeOf(SockaddrL2)));
    }
    const sec = [2]u8{ level, 0 };
    _ = linux.setsockopt(fd, mgmt.sol_bluetooth, mgmt.bt_security, &sec, sec.len);
    const remote: SockaddrL2 = .{
        .psm = std.mem.nativeToLittle(u16, psm),
        .bdaddr = a.wire(),
        .cid = std.mem.nativeToLittle(u16, cid),
        .bdaddr_type = @intFromEnum(a.kind),
    };
    const rc = linux.connect(fd, @ptrCast(&remote), @sizeOf(SockaddrL2));
    switch (linux.errno(rc)) {
        .SUCCESS => return fd,
        .INPROGRESS, .AGAIN => {},
        else => |e| return sys.errorFromErrno(e),
    }
    var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
    if (linux.poll(&pfd, 1, timeout_ms) == 0) return error.TimedOut;
    var err: i32 = 0;
    var len: linux.socklen_t = @sizeOf(i32);
    _ = linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.ERROR, std.mem.asBytes(&err), &len);
    if (err != 0) return sys.errorFromErrno(@enumFromInt(err));
    return fd;
}

/// One packet from `fd`, waiting at most `timeout_ms`.
fn recv(fd: linux.fd_t, buf: []u8, timeout_ms: i32) ![]u8 {
    var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    if (linux.poll(&pfd, 1, timeout_ms) == 0) return error.TimedOut;
    const rc = linux.read(fd, buf.ptr, buf.len);
    if (linux.errno(rc) != .SUCCESS) return sys.errorFromErrno(linux.errno(rc));
    if (rc == 0) return error.Disconnected;
    return buf[0..rc];
}

fn sendAll(fd: linux.fd_t, bytes: []const u8) void {
    _ = linux.write(fd, bytes.ptr, bytes.len);
}

// --- SDP: a classic device's HID descriptor ---------------------------------

/// What a classic HID device says of itself (over SDP), for HIDP.
pub const HidInfo = struct {
    parser: u16 = 0x0111,
    subclass: u8 = 0,
    country: u8 = 0,
    vendor: u16 = 0,
    product: u16 = 0,
    version: u16 = 0,
    descriptor_buf: [max_descriptor]u8 = undefined,
    descriptor_len: u16 = 0,

    pub fn descriptor(h: *const HidInfo) []const u8 {
        return h.descriptor_buf[0..h.descriptor_len];
    }

    /// Its line in the settings file (after "hid ").
    pub fn write(h: *const HidInfo, w: *std.Io.Writer) !void {
        try w.print("{x} {d} {d} {x} {x} {x} {x}", .{ h.parser, h.subclass, h.country, h.vendor, h.product, h.version, h.descriptor() });
    }

    pub fn parse(text: []const u8) ?HidInfo {
        var it = std.mem.tokenizeScalar(u8, text, ' ');
        var h: HidInfo = .{};
        h.parser = std.fmt.parseInt(u16, it.next() orelse return null, 16) catch return null;
        h.subclass = std.fmt.parseInt(u8, it.next() orelse return null, 10) catch return null;
        h.country = std.fmt.parseInt(u8, it.next() orelse return null, 10) catch return null;
        h.vendor = std.fmt.parseInt(u16, it.next() orelse return null, 16) catch return null;
        h.product = std.fmt.parseInt(u16, it.next() orelse return null, 16) catch return null;
        h.version = std.fmt.parseInt(u16, it.next() orelse return null, 16) catch return null;
        const hex = it.next() orelse return null;
        if (hex.len % 2 != 0 or hex.len / 2 > max_descriptor) return null;
        const bytes = std.fmt.hexToBytes(&h.descriptor_buf, hex) catch return null;
        h.descriptor_len = @intCast(bytes.len);
        return h;
    }
};

/// A data element (SDP's encoding of values): its type and its bytes.
pub const Element = struct {
    kind: Kind,
    data: []const u8,

    pub const Kind = enum(u5) { nil = 0, uint = 1, int = 2, uuid = 3, text = 4, boolean = 5, sequence = 6, alternative = 7, url = 8, _ };

    /// The next element in `bytes` from `pos.*` (moved past it).
    pub fn next(bytes: []const u8, pos: *usize) ?Element {
        if (pos.* >= bytes.len) return null;
        const head = bytes[pos.*];
        pos.* += 1;
        const kind: Kind = @enumFromInt(head >> 3);
        const size: usize = switch (head & 7) {
            0 => if (kind == .nil) 0 else 1,
            1 => 2,
            2 => 4,
            3 => 8,
            4 => 16,
            5, 6, 7 => |s| blk: {
                const n: usize = @as(usize, 1) << @intCast(s - 5);
                if (pos.* + n > bytes.len) return null;
                var len: usize = 0;
                for (bytes[pos.* .. pos.* + n]) |b| len = len << 8 | b;
                pos.* += n;
                break :blk len;
            },
            else => unreachable,
        };
        if (pos.* + size > bytes.len) return null;
        defer pos.* += size;
        return .{ .kind = kind, .data = bytes[pos.* .. pos.* + size] };
    }

    pub fn uint(e: Element) ?u32 {
        if (e.kind != .uint or e.data.len == 0 or e.data.len > 4) return null;
        var v: u32 = 0;
        for (e.data) |b| v = v << 8 | b;
        return v;
    }
};

/// Each record's attributes in SDP's answer (a sequence of records, each
/// a sequence of attribute ID and value): calls `f(ctx, id, value)`.
pub fn eachAttribute(lists: []const u8, ctx: anytype, comptime f: fn (@TypeOf(ctx), u16, Element) void) void {
    var pos: usize = 0;
    const outer = Element.next(lists, &pos) orelse return;
    if (outer.kind != .sequence) return;
    var rpos: usize = 0;
    while (Element.next(outer.data, &rpos)) |record| {
        if (record.kind != .sequence) continue;
        var apos: usize = 0;
        while (Element.next(record.data, &apos)) |id| {
            const value = Element.next(record.data, &apos) orelse break;
            f(ctx, @intCast(id.uint() orelse continue), value);
        }
    }
}

/// The HID record's attributes (from service class 0x1124's).
pub fn readHidRecord(h: *HidInfo, lists: []const u8) void {
    eachAttribute(lists, h, struct {
        fn f(info: *HidInfo, id: u16, v: Element) void {
            switch (id) {
                0x0201 => info.parser = @intCast(v.uint() orelse return),
                0x0202 => info.subclass = @intCast(v.uint() orelse return),
                0x0203 => info.country = @intCast(v.uint() orelse return),
                // HIDDescriptorList: ((0x22, report descriptor), ...).
                0x0206 => {
                    if (v.kind != .sequence) return;
                    var p: usize = 0;
                    while (Element.next(v.data, &p)) |d| {
                        if (d.kind != .sequence) continue;
                        var q: usize = 0;
                        const kind = Element.next(d.data, &q) orelse continue;
                        const desc = Element.next(d.data, &q) orelse continue;
                        if (kind.uint() != 0x22 or desc.kind != .text or desc.data.len > max_descriptor) continue;
                        @memcpy(info.descriptor_buf[0..desc.data.len], desc.data);
                        info.descriptor_len = @intCast(desc.data.len);
                        return;
                    }
                },
                else => {},
            }
        }
    }.f);
}

/// The device ID record's (service class 0x1200): vendor, product, version.
pub fn readPnpRecord(h: *HidInfo, lists: []const u8) void {
    eachAttribute(lists, h, struct {
        fn f(info: *HidInfo, id: u16, v: Element) void {
            switch (id) {
                0x0201 => info.vendor = @intCast(v.uint() orelse return),
                0x0202 => info.product = @intCast(v.uint() orelse return),
                0x0203 => info.version = @intCast(v.uint() orelse return),
                else => {},
            }
        }
    }.f);
}

/// Asks SDP (on `fd`) for every attribute of the records of service
/// class `uuid`; their lists, joined (across continuations), in `out`.
fn sdpQuery(fd: linux.fd_t, uuid: u16, out: []u8) ![]u8 {
    var len: usize = 0;
    var cont: [17]u8 = undefined;
    var cont_len: usize = 0;
    var tid: u16 = 1;
    while (true) : (tid += 1) {
        var req: [64]u8 = undefined;
        req[0] = 0x06;
        std.mem.writeInt(u16, req[1..3], tid, .big);
        const params = [_]u8{ 0x35, 0x03, 0x19, @intCast(uuid >> 8), @truncate(uuid), 0x02, 0x00, 0x35, 0x05, 0x0a, 0x00, 0x00, 0xff, 0xff };
        @memcpy(req[5..][0..params.len], &params);
        req[5 + params.len] = @intCast(cont_len);
        @memcpy(req[6 + params.len ..][0..cont_len], cont[0..cont_len]);
        const plen = params.len + 1 + cont_len;
        std.mem.writeInt(u16, req[3..5], @intCast(plen), .big);
        sendAll(fd, req[0 .. 5 + plen]);
        var buf: [1024]u8 = undefined;
        const rsp = try recv(fd, &buf, 5000);
        if (rsp.len < 7 or rsp[0] != 0x07) return error.Refused;
        const count = std.mem.readInt(u16, rsp[5..7], .big);
        if (7 + @as(usize, count) + 1 > rsp.len or len + count > out.len) return error.Malformed;
        @memcpy(out[len..][0..count], rsp[7..][0..count]);
        len += count;
        cont_len = rsp[7 + count];
        if (cont_len == 0) return out[0..len];
        if (cont_len > 16 or 8 + count + cont_len > rsp.len) return error.Malformed;
        @memcpy(cont[0..cont_len], rsp[8 + count ..][0..cont_len]);
    }
}

/// What a classic device at `a` says of itself over SDP.
pub fn askHidInfo(a: Address, h: *HidInfo) !void {
    const fd = try connectL2cap(a, psm_sdp, 0, mgmt.security_low, 10_000);
    defer sys.close(fd);
    var lists: [8192]u8 = undefined;
    readHidRecord(h, try sdpQuery(fd, 0x1124, &lists));
    if (h.descriptor_len == 0) return error.NotHid;
    if (sdpQuery(fd, 0x1200, &lists)) |pnp| readPnpRecord(h, pnp) else |_| {}
}

// --- HIDP: a classic device's channels, to the kernel ------------------------

/// struct hidp_connadd_req.
const ConnAdd = extern struct {
    ctrl_sock: i32,
    intr_sock: i32,
    parser: u16,
    rd_size: u16,
    rd_data: [*]const u8,
    country: u8,
    subclass: u8,
    vendor: u16,
    product: u16,
    version: u16,
    flags: u32 = 0,
    idle_to: u32 = 0,
    name: [128]u8 = @splat(0),
};

/// _IOW('H', 200, int)
const hidp_connadd = (1 << 30) | (@sizeOf(c_int) << 16) | ('H' << 8) | 200;

/// Hands the device's connected control and interrupt channels to the
/// kernel, which makes it a HID device (it keeps them: they can be closed).
pub fn addHidp(ctrl: linux.fd_t, intr: linux.fd_t, h: *const HidInfo, name: []const u8) !void {
    const sock: linux.fd_t = @intCast(try sys.check(linux.socket(mgmt.af_bluetooth, linux.SOCK.RAW | linux.SOCK.CLOEXEC, mgmt.btproto_hidp)));
    defer sys.close(sock);
    var req: ConnAdd = .{
        .ctrl_sock = ctrl,
        .intr_sock = intr,
        .parser = h.parser,
        .rd_size = h.descriptor_len,
        .rd_data = &h.descriptor_buf,
        .country = h.country,
        .subclass = h.subclass,
        .vendor = h.vendor,
        .product = h.product,
        .version = h.version,
    };
    const n = @min(name.len, req.name.len - 1);
    @memcpy(req.name[0..n], name[0..n]);
    _ = try sys.check(linux.ioctl(sock, hidp_connadd, @intFromPtr(&req)));
}

/// For a classic device just paired: what it says of itself, written to
/// `out` ("hid " and `HidInfo.write`), then its channels connected and
/// handed to the kernel ("ready"). Exits 0 if that worked.
pub fn runClassicSetup(a: Address, name: []const u8, out: linux.fd_t) noreturn {
    var h: HidInfo = .{};
    askHidInfo(a, &h) catch |err| {
        print(sys.log_warning ++ "dazzle: bluetooth: {f}: cannot read its HID record ({s})\n", .{ a, @errorName(err) });
        linux.exit(1);
    };
    var buf: [16 + 2 * max_descriptor + 64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.writeAll("hid ") catch {};
    h.write(&w) catch {};
    w.writeAll("\n") catch {};
    sendAll(out, w.buffered());
    connectClassic(a, &h, name) catch |err| {
        print(sys.log_warning ++ "dazzle: bluetooth: {f}: cannot connect ({s})\n", .{ a, @errorName(err) });
        linux.exit(1);
    };
    sendAll(out, "ready\n");
    linux.exit(0);
}

/// Connects a classic device's control and interrupt channels (it is
/// paired: they are encrypted) and hands them to the kernel.
pub fn connectClassic(a: Address, h: *const HidInfo, name: []const u8) !void {
    const ctrl = try connectL2cap(a, psm_hid_control, 0, mgmt.security_medium, 10_000);
    defer sys.close(ctrl);
    const intr = try connectL2cap(a, psm_hid_interrupt, 0, mgmt.security_medium, 10_000);
    defer sys.close(intr);
    try addHidp(ctrl, intr, h, name);
}

/// A socket listening for classic devices connecting (to PSM `psm`).
pub fn listenL2cap(psm: u16) !linux.fd_t {
    const fd: linux.fd_t = @intCast(try sys.check(linux.socket(mgmt.af_bluetooth, linux.SOCK.SEQPACKET | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, mgmt.btproto_l2cap)));
    errdefer sys.close(fd);
    const local: SockaddrL2 = .{ .psm = std.mem.nativeToLittle(u16, psm) };
    _ = try sys.check(linux.bind(fd, @ptrCast(&local), @sizeOf(SockaddrL2)));
    const sec = [2]u8{ mgmt.security_low, 0 };
    _ = linux.setsockopt(fd, mgmt.sol_bluetooth, mgmt.bt_security, &sec, sec.len);
    _ = try sys.check(linux.listen(fd, 4));
    return fd;
}

/// A connection come to `listener`, and from whom; null if none has.
pub fn acceptL2cap(listener: linux.fd_t) ?struct { fd: linux.fd_t, from: Address } {
    var peer: SockaddrL2 = .{};
    var len: linux.socklen_t = @sizeOf(SockaddrL2);
    const rc = linux.accept4(listener, @ptrCast(&peer), &len, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
    if (linux.errno(rc) != .SUCCESS) return null;
    return .{ .fd = @intCast(rc), .from = Address.fromWire(&peer.bdaddr, .bredr) };
}

// --- HID over GATT: a Bluetooth LE device -----------------------------------

const att_error = 0x01;
const att_mtu_req = 0x02;
const att_mtu_rsp = 0x03;
const att_find_info_req = 0x04;
const att_find_info_rsp = 0x05;
const att_read_type_req = 0x08;
const att_read_type_rsp = 0x09;
const att_read_req = 0x0a;
const att_read_rsp = 0x0b;
const att_read_blob_req = 0x0c;
const att_read_blob_rsp = 0x0d;
const att_read_group_req = 0x10;
const att_read_group_rsp = 0x11;
const att_write_req = 0x12;
const att_write_rsp = 0x13;
const att_notify = 0x1b;
const att_indicate = 0x1d;
const att_confirm = 0x1e;
const att_write_cmd = 0x52;

const uuid_primary = 0x2800;
const uuid_characteristic = 0x2803;
const uuid_hid = 0x1812;
const uuid_report_map = 0x2a4b;
const uuid_report = 0x2a4d;
const uuid_protocol_mode = 0x2a4e;
const uuid_report_reference = 0x2908;
const uuid_cccd = 0x2902;
const uuid_battery = 0x180f;
const uuid_battery_level = 0x2a19;

/// A 16-bit UUID, written as 2 bytes or (on the Bluetooth base UUID) 16.
pub fn uuid16(bytes: []const u8) ?u16 {
    if (bytes.len == 2) return std.mem.readInt(u16, bytes[0..2], .little);
    const base = [_]u8{ 0xfb, 0x34, 0x9b, 0x5f, 0x80, 0x00, 0x00, 0x80, 0x00, 0x10, 0x00, 0x00 };
    if (bytes.len == 16 and std.mem.eql(u8, bytes[0..12], &base) and bytes[14] == 0 and bytes[15] == 0)
        return std.mem.readInt(u16, bytes[12..14], .little);
    return null;
}

/// The ATT bearer to a device: requests answered (and, meanwhile, what
/// the device asks of Dazzle refused).
const Att = struct {
    fd: linux.fd_t,
    mtu: u16 = 23,
    buf: [517]u8 = undefined,

    /// Sends `req` and waits for the answer `want`; an error answer is
    /// error.AttError (`last_error` says which).
    fn request(a: *Att, req: []const u8, want: u8) ![]const u8 {
        sendAll(a.fd, req);
        while (true) {
            const pdu = try recv(a.fd, &a.buf, 10_000);
            if (pdu.len == 0) continue;
            if (pdu[0] == want) return pdu;
            if (pdu[0] == att_error and pdu.len >= 5 and pdu[1] == req[0]) {
                last_error = pdu[4];
                return error.AttError;
            }
            a.answerPeer(pdu);
        }
    }

    /// What the device asks or tells, when it is not an answer: its MTU
    /// is taken, other requests are refused, indications confirmed.
    fn answerPeer(a: *Att, pdu: []const u8) void {
        switch (pdu[0]) {
            att_mtu_req => {
                const rsp = [_]u8{ att_mtu_rsp, @truncate(our_mtu), our_mtu >> 8 };
                sendAll(a.fd, &rsp);
            },
            att_indicate => sendAll(a.fd, &.{att_confirm}),
            att_notify, att_write_cmd => {},
            else => |op| if (op & 1 == 0 and op & 0x40 == 0) {
                // A request: not supported (Dazzle serves nothing).
                const rsp = [_]u8{ att_error, op, 0, 0, 0x06 };
                sendAll(a.fd, &rsp);
            },
        }
    }

    fn read(a: *Att, handle: u16, out: []u8) ![]u8 {
        var req = [_]u8{ att_read_req, 0, 0 };
        std.mem.writeInt(u16, req[1..3], handle, .little);
        var rsp = try a.request(&req, att_read_rsp);
        var len = @min(rsp.len - 1, out.len);
        @memcpy(out[0..len], rsp[1..][0..len]);
        // A long value: the rest, a part at a time.
        while (rsp.len - 1 == a.mtu - 1 and len < out.len) {
            var blob = [_]u8{ att_read_blob_req, 0, 0, 0, 0 };
            std.mem.writeInt(u16, blob[1..3], handle, .little);
            std.mem.writeInt(u16, blob[3..5], @intCast(len), .little);
            rsp = a.request(&blob, att_read_blob_rsp) catch break;
            if (rsp.len <= 1) break;
            const n = @min(rsp.len - 1, out.len - len);
            @memcpy(out[len..][0..n], rsp[1..][0..n]);
            len += n;
            if (rsp.len - 1 < a.mtu - 1) break;
        }
        return out[0..len];
    }

    fn write(a: *Att, handle: u16, value: []const u8) !void {
        var req: [64]u8 = undefined;
        req[0] = att_write_req;
        std.mem.writeInt(u16, req[1..3], handle, .little);
        @memcpy(req[3..][0..value.len], value);
        _ = try a.request(req[0 .. 3 + value.len], att_write_rsp);
    }

    fn writeCommand(a: *Att, handle: u16, value: []const u8) void {
        var req: [517]u8 = undefined;
        const n = @min(value.len, a.mtu - 3);
        req[0] = att_write_cmd;
        std.mem.writeInt(u16, req[1..3], handle, .little);
        @memcpy(req[3..][0..n], value[0..n]);
        sendAll(a.fd, req[0 .. 3 + n]);
    }

    /// The attributes in [start, end] by type `uuid` (a Read By Type or
    /// Read By Group Type): calls `f(ctx, handle, rest)` for each, where
    /// `rest` is what follows its handle.
    fn eachOfType(a: *Att, op: u8, start: u16, end: u16, uuid: u16, ctx: anytype, comptime f: fn (@TypeOf(ctx), u16, []const u8) void) !void {
        var from = start;
        while (from <= end) {
            var req = [_]u8{ op, 0, 0, 0, 0, 0, 0 };
            std.mem.writeInt(u16, req[1..3], from, .little);
            std.mem.writeInt(u16, req[3..5], end, .little);
            std.mem.writeInt(u16, req[5..7], uuid, .little);
            const rsp = a.request(&req, op + 1) catch |err| {
                if (err == error.AttError and last_error == 0x0a) return; // not found: all done
                return err;
            };
            if (rsp.len < 2 or rsp[1] < 2) return error.Malformed;
            const each = rsp[1];
            var last: u16 = from;
            var i: usize = 2;
            while (i + each <= rsp.len) : (i += each) {
                const handle = std.mem.readInt(u16, rsp[i..][0..2], .little);
                f(ctx, handle, rsp[i + 2 .. i + each]);
                // A group's end (Read By Group Type), or the handle itself.
                last = if (op == att_read_group_req and each >= 4) std.mem.readInt(u16, rsp[i + 2 ..][0..2], .little) else handle;
            }
            if (last == 0xffff or last < from) return;
            from = last + 1;
        }
    }

    /// The descriptors in [start, end] (16-bit UUIDs): `f(ctx, handle, uuid)`.
    fn eachDescriptor(a: *Att, start: u16, end: u16, ctx: anytype, comptime f: fn (@TypeOf(ctx), u16, u16) void) !void {
        var from = start;
        while (from <= end and from != 0) {
            var req = [_]u8{ att_find_info_req, 0, 0, 0, 0 };
            std.mem.writeInt(u16, req[1..3], from, .little);
            std.mem.writeInt(u16, req[3..5], end, .little);
            const rsp = a.request(&req, att_find_info_rsp) catch |err| {
                if (err == error.AttError and last_error == 0x0a) return;
                return err;
            };
            if (rsp.len < 2) return error.Malformed;
            const each: usize = if (rsp[1] == 1) 4 else 18;
            var last = from;
            var i: usize = 2;
            while (i + each <= rsp.len) : (i += each) {
                last = std.mem.readInt(u16, rsp[i..][0..2], .little);
                if (uuid16(rsp[i + 2 .. i + each])) |u| f(ctx, last, u);
            }
            if (last == 0xffff or last < from) return;
            from = last + 1;
        }
    }
};

const our_mtu: u16 = 185;
var last_error: u8 = 0;

/// A HID service of an LE device, as found.
const Service = struct {
    start: u16,
    end: u16,
    map_handle: u16 = 0,
    mode_handle: u16 = 0,
    reports: [16]Report = undefined,
    report_len: usize = 0,
    uhid: linux.fd_t = -1,

    const Report = struct {
        value: u16,
        end: u16,
        id: u8 = 0,
        /// 1 input, 2 output, 3 feature.
        kind: u8 = 1,
        cccd: u16 = 0,
    };
};

/// For a Bluetooth LE device that has connected (it is paired): its HID
/// services found, made uhid devices, and its reports passed on until it
/// disconnects. Writes "ready" to `out` once they are made. Exits.
pub fn runLe(a: Address, name: []const u8, local: Address, out: linux.fd_t) noreturn {
    runLeOrFail(a, name, local, out) catch |err| {
        if (err != error.Disconnected) print(sys.log_warning ++ "dazzle: bluetooth: {f}: {s} (ATT error 0x{x})\n", .{ a, @errorName(err), last_error });
        linux.exit(1);
    };
    linux.exit(0);
}

fn runLeOrFail(a: Address, name: []const u8, local: Address, out: linux.fd_t) !void {
    const fd = try connectL2cap(a, 0, cid_att, mgmt.security_medium, 15_000);
    defer sys.close(fd);
    var att: Att = .{ .fd = fd };
    // A bigger MTU: report maps are read in fewer parts.
    if (att.request(&.{ att_mtu_req, @truncate(our_mtu), our_mtu >> 8 }, att_mtu_rsp)) |rsp| {
        if (rsp.len >= 3) att.mtu = @max(23, @min(our_mtu, std.mem.readInt(u16, rsp[1..3], .little)));
    } else |_| {}

    var services: [2]Service = undefined;
    var n_services: usize = 0;
    var battery_range: ?[2]u16 = null;
    const Found = struct { list: *[2]Service, len: *usize, battery: *?[2]u16 };
    try att.eachOfType(att_read_group_req, 1, 0xffff, uuid_primary, Found{ .list = &services, .len = &n_services, .battery = &battery_range }, struct {
        fn f(c: Found, handle: u16, rest: []const u8) void {
            if (rest.len < 4) return;
            const end = std.mem.readInt(u16, rest[0..2], .little);
            switch (uuid16(rest[2..]) orelse return) {
                uuid_hid => if (c.len.* < c.list.len) {
                    c.list[c.len.*] = .{ .start = handle, .end = end };
                    c.len.* += 1;
                },
                uuid_battery => if (c.battery.* == null) {
                    c.battery.* = .{ handle, end };
                },
                else => {},
            }
        }
    }.f);
    if (n_services == 0) return error.NotHid;

    for (services[0..n_services]) |*s| try findReports(&att, s);
    var maps: [2][4096]u8 = undefined;
    for (services[0..n_services], 0..) |*s, i| {
        if (s.map_handle == 0) return error.NoReportMap;
        const map = try att.read(s.map_handle, &maps[i]);
        // Reports, not the boot protocol.
        if (s.mode_handle != 0) att.writeCommand(s.mode_handle, &.{1});
        for (s.reports[0..s.report_len]) |r| {
            if (r.kind == 1 and r.cccd != 0) att.write(r.cccd, &.{ 1, 0 }) catch {};
        }
        s.uhid = try createUhid(a, name, local, map);
    }
    defer for (services[0..n_services]) |s| sys.close(s.uhid);
    sendAll(out, "ready\n");

    // The battery: how full it is now, and told as it changes.
    const battery: Battery = if (battery_range) |range| findBattery(&att, range[0], range[1]) catch .{} else .{};
    if (battery.value != 0) {
        var level: [1]u8 = undefined;
        if (att.read(battery.value, &level)) |v| {
            if (v.len == 1) sayBattery(out, v[0]);
        } else |_| {}
        if (battery.cccd != 0) att.write(battery.cccd, &.{ 1, 0 }) catch {};
    }

    // Reports as they come; the keyboard's lights back.
    var pfds: [3]linux.pollfd = undefined;
    pfds[0] = .{ .fd = fd, .events = linux.POLL.IN, .revents = 0 };
    for (services[0..n_services], 1..) |s, i| pfds[i] = .{ .fd = s.uhid, .events = linux.POLL.IN, .revents = 0 };
    while (true) {
        _ = linux.poll(&pfds, 1 + n_services, -1);
        if (pfds[0].revents != 0) {
            const pdu = try recv(fd, &att.buf, 0);
            if (pdu.len >= 3 and (pdu[0] == att_notify or pdu[0] == att_indicate)) {
                const handle = std.mem.readInt(u16, pdu[1..3], .little);
                if (handle == battery.value and pdu.len >= 4) sayBattery(out, pdu[3]);
                for (services[0..n_services]) |s| for (s.reports[0..s.report_len]) |r| {
                    if (r.value == handle and r.kind == 1) inputReport(s.uhid, r.id, pdu[3..]);
                };
            }
            if (pdu.len > 0) att.answerPeer(pdu);
        }
        for (services[0..n_services], 1..) |*s, i| {
            if (pfds[i].revents != 0) uhidEvent(s, &att);
        }
    }
}

/// A device's battery level: where it is read, and where to ask for it to
/// be sent as it changes (0: not there).
const Battery = struct { value: u16 = 0, cccd: u16 = 0 };

/// The Battery Service's (in [start, end]) level.
fn findBattery(att: *Att, start: u16, end: u16) !Battery {
    const Chars = struct { b: *Battery, after: *u16 };
    var b: Battery = .{};
    // The declaration after the level's, where its descriptors end.
    var after: u16 = end +| 1;
    try att.eachOfType(att_read_type_req, start, end, uuid_characteristic, Chars{ .b = &b, .after = &after }, struct {
        fn f(c: Chars, handle: u16, rest: []const u8) void {
            if (rest.len < 5) return;
            if (c.b.value != 0 and c.after.* > handle and handle > c.b.value) c.after.* = handle;
            if (c.b.value == 0 and uuid16(rest[3..]) == uuid_battery_level) c.b.value = std.mem.readInt(u16, rest[1..3], .little);
        }
    }.f);
    if (b.value == 0 or b.value >= after - 1) return b;
    try att.eachDescriptor(b.value + 1, after - 1, &b, struct {
        fn f(bp: *Battery, handle: u16, uuid: u16) void {
            if (uuid == uuid_cccd) bp.cccd = handle;
        }
    }.f);
    return b;
}

/// Tells the manager how full the battery is.
fn sayBattery(out: linux.fd_t, percent: u8) void {
    var buf: [16]u8 = undefined;
    sendAll(out, std.fmt.bufPrint(&buf, "battery {d}\n", .{@min(percent, 100)}) catch return);
}

/// A HID service's characteristics: its report map, protocol mode, and
/// reports (each with its ID and kind, and where to ask for it to be sent).
fn findReports(att: *Att, s: *Service) !void {
    const Chars = struct { s: *Service };
    try att.eachOfType(att_read_type_req, s.start, s.end, uuid_characteristic, Chars{ .s = s }, struct {
        fn f(c: Chars, handle: u16, rest: []const u8) void {
            if (rest.len < 5) return;
            const value = std.mem.readInt(u16, rest[1..3], .little);
            // The one before's descriptors end before this declaration.
            if (c.s.report_len > 0 and c.s.reports[c.s.report_len - 1].end == c.s.end)
                c.s.reports[c.s.report_len - 1].end = handle - 1;
            switch (uuid16(rest[3..]) orelse return) {
                uuid_report_map => c.s.map_handle = value,
                uuid_protocol_mode => c.s.mode_handle = value,
                uuid_report => if (c.s.report_len < c.s.reports.len) {
                    c.s.reports[c.s.report_len] = .{ .value = value, .end = c.s.end };
                    c.s.report_len += 1;
                },
                else => {},
            }
        }
    }.f);
    for (s.reports[0..s.report_len]) |*r| {
        if (r.value >= r.end) continue;
        const Descs = struct { att: *Att, r: *Service.Report };
        try att.eachDescriptor(r.value + 1, r.end, Descs{ .att = att, .r = r }, struct {
            fn f(c: Descs, handle: u16, uuid: u16) void {
                switch (uuid) {
                    uuid_cccd => c.r.cccd = handle,
                    uuid_report_reference => {
                        var ref: [2]u8 = undefined;
                        const v = c.att.read(handle, &ref) catch return;
                        if (v.len == 2) {
                            c.r.id = v[0];
                            c.r.kind = v[1];
                        }
                    },
                    else => {},
                }
            }
        }.f);
    }
}

// --- uhid ---------------------------------------------------------------------

const uhid_destroy = 1;
const uhid_output = 6;
const uhid_get_report = 9;
const uhid_get_report_reply = 10;
const uhid_create2 = 11;
const uhid_input2 = 12;
const uhid_set_report = 13;
const uhid_set_report_reply = 14;
/// sizeof(struct uhid_event).
const uhid_event_size = 4380;
const bus_bluetooth = 5;

fn createUhid(a: Address, name: []const u8, local: Address, map: []const u8) !linux.fd_t {
    const fd = try sys.open("/dev/uhid", .{ .ACCMODE = .RDWR, .CLOEXEC = true, .NONBLOCK = true });
    errdefer sys.close(fd);
    var ev: [uhid_event_size]u8 = @splat(0);
    std.mem.writeInt(u32, ev[0..4], uhid_create2, .little);
    @memcpy(ev[4..][0..@min(name.len, 127)], name[0..@min(name.len, 127)]);
    _ = std.fmt.bufPrint(ev[132..][0..63], "{f}", .{local}) catch {};
    _ = std.fmt.bufPrint(ev[196..][0..63], "{f}", .{a}) catch {};
    const len = @min(map.len, 4096);
    std.mem.writeInt(u16, ev[260..262], @intCast(len), .little);
    std.mem.writeInt(u16, ev[262..264], bus_bluetooth, .little);
    @memcpy(ev[280..][0..len], map[0..len]);
    _ = try sys.check(linux.write(fd, &ev, ev.len));
    return fd;
}

/// A report from the device, to its uhid device (after its ID, if it has
/// one: the report map numbers them).
fn inputReport(uhid: linux.fd_t, id: u8, data: []const u8) void {
    var ev: [uhid_event_size]u8 = @splat(0);
    std.mem.writeInt(u32, ev[0..4], uhid_input2, .little);
    var n: usize = 0;
    if (id != 0) {
        ev[6] = id;
        n = 1;
    }
    const len = @min(data.len, 4096 - n);
    @memcpy(ev[6 + n ..][0..len], data[0..len]);
    std.mem.writeInt(u16, ev[4..6], @intCast(n + len), .little);
    _ = linux.write(uhid, &ev, ev.len);
}

/// What the kernel asks of the device: output reports (a keyboard's
/// lights) written to it; getting or setting others, refused.
fn uhidEvent(s: *Service, att: *Att) void {
    var ev: [uhid_event_size]u8 = undefined;
    const rc = linux.read(s.uhid, &ev, ev.len);
    if (linux.errno(rc) != .SUCCESS or rc < 4) return;
    switch (std.mem.readInt(u32, ev[0..4], .little)) {
        uhid_output => {
            const size = std.mem.readInt(u16, ev[4100..4102], .little);
            if (size == 0 or size > 4096) return;
            const data = ev[4..][0..size];
            for (s.reports[0..s.report_len]) |r| {
                if (r.kind != 2) continue;
                if (r.id != 0 and r.id == data[0]) return att.writeCommand(r.value, data[1..]);
                if (r.id == 0) return att.writeCommand(r.value, data);
            }
        },
        uhid_get_report, uhid_set_report => |kind| {
            const id = std.mem.readInt(u32, ev[4..8], .little);
            var reply: [uhid_event_size]u8 = @splat(0);
            std.mem.writeInt(u32, reply[0..4], if (kind == uhid_get_report) uhid_get_report_reply else uhid_set_report_reply, .little);
            std.mem.writeInt(u32, reply[4..8], id, .little);
            std.mem.writeInt(u16, reply[8..10], @intFromEnum(linux.E.IO), .little);
            _ = linux.write(s.uhid, &reply, reply.len);
        },
        else => {},
    }
}

const testing = std.testing;

test "SDP data elements: numbers, text, and sequences of them" {
    // (0x0206 HIDDescriptorList: ((0x22, "\x05\x01")), 0x0202: 0x40)
    const lists = [_]u8{
        0x35, 0x16, // the records
        0x35, 0x14, // one record
        0x09, 0x02, 0x06, // attribute 0x0206
        0x35, 0x0a, 0x35, 0x08, 0x08, 0x22, 0x25, 0x04, 0x05, 0x01, 0x09, 0x06, // ((0x22, text))
        0x09, 0x02, 0x02, 0x08, 0x40, // attribute 0x0202: 0x40
    };
    var h: HidInfo = .{};
    readHidRecord(&h, &lists);
    try testing.expectEqualSlices(u8, &.{ 0x05, 0x01, 0x09, 0x06 }, h.descriptor());
    try testing.expectEqual(@as(u8, 0x40), h.subclass);
    // Lengths beyond the bytes are not read.
    var pos: usize = 0;
    try testing.expect(Element.next(&.{ 0x25, 0x09, 'a' }, &pos) == null);
}

test "a classic device's HID record is kept as a line, and read back" {
    var h: HidInfo = .{ .subclass = 0x40, .country = 33, .vendor = 0x05ac, .product = 0x0255, .version = 0x0100 };
    @memcpy(h.descriptor_buf[0..3], &[_]u8{ 0x05, 0x01, 0xc0 });
    h.descriptor_len = 3;
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try h.write(&w);
    const back = HidInfo.parse(w.buffered()).?;
    try testing.expectEqualSlices(u8, h.descriptor(), back.descriptor());
    try testing.expectEqual(h.vendor, back.vendor);
    try testing.expectEqual(h.country, back.country);
    try testing.expect(HidInfo.parse("111 0 0 0 0 0 abc") == null);
}

test "16-bit UUIDs, short or on the base UUID" {
    try testing.expectEqual(@as(?u16, 0x1812), uuid16(&.{ 0x12, 0x18 }));
    const long = [_]u8{ 0xfb, 0x34, 0x9b, 0x5f, 0x80, 0x00, 0x00, 0x80, 0x00, 0x10, 0x00, 0x00, 0x4b, 0x2a, 0x00, 0x00 };
    try testing.expectEqual(@as(?u16, 0x2a4b), uuid16(&long));
    var other = long;
    other[0] = 0;
    try testing.expect(uuid16(&other) == null);
}

test "the kernel's structures are the size it expects" {
    try testing.expectEqual(@as(usize, 14), @sizeOf(SockaddrL2));
    // 4 + 4 + 2 + 2 + pointer + 1 + 1 + 2 + 2 + 2 + 4 + 4 + 128, aligned.
    try testing.expectEqual(@as(usize, if (@sizeOf(usize) == 8) 168 else 160), @sizeOf(ConnAdd));
}
