//! JBL speakers' own control channel, for how full their battery is and
//! whether they are charging. Newer JBL speakers (the Go 5, Grip, Xtreme 5,
//! Boombox 4) offer no standard battery reporting, but answer the JBL app's
//! "Protocol 4" over GATT, which they serve over the classic link too, with
//! no pairing of its own. Run in the device's A2DP process (bta2dp.zig):
//! ATT opened over L2CAP, JBL's service found, its notifications turned on,
//! and the battery asked for; the speaker then tells of each change.
//!
//! A message is `identifier:u16 (DD00) | command:u16 | count:u8 |
//! index:u8 | length:u16 | payload`, little-endian. A GET's payload is the
//! features asked for. Its reply's payload, and a notification's, is a
//! status (u16), then each feature as `feature:u16 | length:u16 | value`.
//! Feature 0x000D is the battery: its low 7 bits the percent,
//! its top bit set while charging.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const mgmt = @import("btmgmt.zig");
const bthid = @import("bthid.zig");

const Address = sys.bluetooth.Address;
const Power = sys.bluetooth.Power;
const print = sys.print;

const psm_att = 0x1f;

/// JBL's service ("excelpoint.com" in ASCII, as the UUID's bytes), and its
/// characteristics: ...0001 notifies, ...0002 is written to. As on the
/// wire (little-endian).
const uuid_service = uuidLe("65786365-6c70-6f69-6e74-2e636f6d0000");
const uuid_notify = uuidLe("65786365-6c70-6f69-6e74-2e636f6d0001");
const uuid_write = uuidLe("65786365-6c70-6f69-6e74-2e636f6d0002");

const identifier: u16 = 0xdd00;
const command_get: u16 = 0x0001;
const command_notification: u16 = 0x0003;
const feature_battery: u16 = 0x000d;

fn uuidLe(comptime text: []const u8) [16]u8 {
    comptime {
        var out: [16]u8 = undefined;
        var i = 0;
        var n = 15;
        while (i < text.len) : (i += 2) {
            if (text[i] == '-') i += 1;
            out[n] = std.fmt.parseInt(u8, text[i..][0..2], 16) catch unreachable;
            if (n > 0) n -= 1;
        }
        return out;
    }
}

/// What a message from the speaker says of its battery.
pub const Heard = struct {
    percent: ?u8 = null,
    power: ?Power = null,
};

/// The battery, from a message the speaker sent (on the notify
/// characteristic): a GET's reply, or a notification.
pub fn heard(message: []const u8) Heard {
    if (message.len < 8 or std.mem.readInt(u16, message[0..2], .little) != identifier) return .{};
    const command = std.mem.readInt(u16, message[2..4], .little);
    // Only whole messages (the battery's are short).
    if (message[4] > 1 or message[5] != 0) return .{};
    const length = std.mem.readInt(u16, message[6..8], .little);
    if (message.len < 8 + @as(usize, length)) return .{};
    if (command != command_get and command != command_notification) return .{};
    if (length < 2) return .{};
    var p = message[10..][0 .. length - 2];
    while (p.len >= 4) {
        const feature = std.mem.readInt(u16, p[0..2], .little);
        const n = std.mem.readInt(u16, p[2..4], .little);
        if (p.len < 4 + @as(usize, n)) return .{};
        const value = p[4..][0..n];
        if (feature == feature_battery and n >= 1) return .{
            .percent = value[0] & 0x7f,
            .power = if (value[0] & 0x80 != 0) .charging else .discharging,
        };
        p = p[4 + n ..];
    }
    return .{};
}

/// A GET of `feature`.
fn get(feature: u16) [10]u8 {
    var m: [10]u8 = undefined;
    std.mem.writeInt(u16, m[0..2], identifier, .little);
    std.mem.writeInt(u16, m[2..4], command_get, .little);
    m[4] = 1;
    m[5] = 0;
    std.mem.writeInt(u16, m[6..8], 2, .little);
    std.mem.writeInt(u16, m[8..10], feature, .little);
    return m;
}

/// JBL's channel to a speaker, once opened: its socket to poll, and what
/// it sends handled as it comes.
pub const Jbl = struct {
    att: bthid.Att,
    notify: u16,
    address: Address,
    out: linux.fd_t,
    /// It has gone, or the speaker is not JBL's (Dazzle plays on without).
    gone: bool = false,

    /// Opens ATT to `a`, finds JBL's service, and asks for the battery.
    pub fn open(j: *Jbl, a: Address, out: linux.fd_t) !void {
        const sock = try bthid.connectL2cap(a, psm_att, 0, mgmt.security_low, 10_000);
        errdefer sys.close(sock);
        j.* = .{ .att = .{ .fd = sock }, .notify = 0, .address = a, .out = out };
        const att = &j.att;

        const Found = struct {
            start: u16 = 0,
            end: u16 = 0,
            notify: u16 = 0,
            write: u16 = 0,
            cccd: u16 = 0,

            fn service(f: *@This(), handle: u16, rest: []const u8) void {
                if (rest.len == 18 and std.mem.eql(u8, rest[2..], &uuid_service)) {
                    f.start = handle;
                    f.end = std.mem.readInt(u16, rest[0..2], .little);
                }
            }

            fn characteristic(f: *@This(), _: u16, rest: []const u8) void {
                if (rest.len != 19) return;
                const value = std.mem.readInt(u16, rest[1..3], .little);
                if (std.mem.eql(u8, rest[3..], &uuid_notify)) f.notify = value;
                if (std.mem.eql(u8, rest[3..], &uuid_write)) f.write = value;
            }

            fn descriptor(f: *@This(), handle: u16, uuid: u16) void {
                if (uuid == bthid.uuid_cccd and f.cccd == 0) f.cccd = handle;
            }
        };
        var found: Found = .{};
        try att.eachOfType(bthid.att_read_group_req, 1, 0xffff, bthid.uuid_primary, &found, Found.service);
        if (found.start == 0) return error.NotJbl;
        try att.eachOfType(bthid.att_read_type_req, found.start, found.end, bthid.uuid_characteristic, &found, Found.characteristic);
        if (found.notify == 0 or found.write == 0) return error.NotJbl;
        // Its notifications on (at its configuration descriptor).
        try att.eachDescriptor(found.notify + 1, found.end, &found, Found.descriptor);
        if (found.cccd == 0) return error.NotJbl;
        try att.write(found.cccd, &.{ 1, 0 });
        j.notify = found.notify;
        att.writeCommand(found.write, &get(feature_battery));
        print("dazzle: bluetooth: {f}: JBL's channel open\n", .{a});
    }

    pub fn fd(j: *const Jbl) linux.fd_t {
        return if (j.gone) -1 else j.att.fd;
    }

    /// Its socket is readable: what has come, handled.
    pub fn readable(j: *Jbl) void {
        const pdu = bthid.recv(j.att.fd, &j.att.buf, 0) catch {
            if (!j.gone) print("dazzle: bluetooth: {f}: JBL's channel closed\n", .{j.address});
            return j.close();
        };
        if (pdu.len == 0) return;
        if (pdu[0] == bthid.att_notify and pdu.len >= 3 and std.mem.readInt(u16, pdu[1..3], .little) == j.notify) {
            const h = heard(pdu[3..]);
            if (h.percent) |p| bthid.sayBattery(j.out, p);
            if (h.power) |p| bthid.sayPower(j.out, p);
        } else j.att.answerPeer(pdu);
    }

    pub fn close(j: *Jbl) void {
        if (!j.gone) sys.close(j.att.fd);
        j.gone = true;
    }
};

const testing = std.testing;

test "the service's UUIDs, as on the wire" {
    try testing.expectEqualSlices(u8, &.{ 0x00, 0x00, 0x6d, 0x6f, 0x63, 0x2e, 0x74, 0x6e, 0x69, 0x6f, 0x70, 0x6c, 0x65, 0x63, 0x78, 0x65 }, &uuid_service);
    try testing.expectEqual(@as(u8, 0x02), uuid_write[0]);
}

test "a GET of the battery" {
    try testing.expectEqualSlices(u8, &.{ 0x00, 0xdd, 0x01, 0x00, 0x01, 0x00, 0x02, 0x00, 0x0d, 0x00 }, &get(feature_battery));
}

test "the battery, from a Go 5's reply and notifications" {
    // The reply to a GET of 0x000D and 0x000E: 40%, not charging.
    const reply = [_]u8{ 0x00, 0xdd, 0x01, 0x00, 0x01, 0x00, 0x0c, 0x00, 0x00, 0x00, 0x0d, 0x00, 0x01, 0x00, 0x28, 0x0e, 0x00, 0x01, 0x00, 0x00 };
    try testing.expectEqual(Heard{ .percent = 40, .power = .discharging }, heard(&reply));
    // The charger plugged in: 40%, charging.
    const charging = [_]u8{ 0x00, 0xdd, 0x03, 0x00, 0x01, 0x00, 0x07, 0x00, 0x00, 0x00, 0x0d, 0x00, 0x01, 0x00, 0xa8 };
    try testing.expectEqual(Heard{ .percent = 40, .power = .charging }, heard(&charging));
    // Something else it tells: nothing of the battery.
    const other = [_]u8{ 0x00, 0xdd, 0x03, 0x00, 0x01, 0x00, 0x04, 0x00, 0x02, 0x00, 0x00, 0x00 };
    try testing.expectEqual(Heard{}, heard(&other));
    // Cut short, or not JBL's.
    try testing.expectEqual(Heard{}, heard(charging[0..12]));
    try testing.expectEqual(Heard{}, heard(&.{ 0xaa, 0x11, 0x00 }));
}
