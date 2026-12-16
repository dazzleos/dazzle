//! Bluetooth speakers' and headphones' buttons (AVRCP, as its target):
//! their play, pause, next and the rest become media keys, as a
//! keyboard's are. Run in the device's A2DP process (bta2dp.zig): AVCTP
//! opened to the device, and each PASS THROUGH command it sends (a button
//! pressed, or let go) accepted and passed to a uhid device of its own, a
//! consumer control, whose keys the kernel makes KEY_PLAY, KEY_PAUSE and
//! the like.
//! Anything else asked of Dazzle is not implemented, as AV/C allows.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const mgmt = @import("btmgmt.zig");
const bthid = @import("bthid.zig");

const Address = sys.bluetooth.Address;
const print = sys.print;

const psm_avctp = 0x17;
/// AV remote control's profile, in AVCTP's header.
const pid_av_remote = 0x110e;

// AV/C command and response types.
const ctype_not_implemented = 0x08;
const ctype_accepted = 0x09;
const ctype_stable = 0x0c;

const opcode_unit_info = 0x30;
const opcode_subunit_info = 0x31;
const opcode_pass_through = 0x7c;
/// The panel subunit (type 9, ID 0), which a PASS THROUGH is to.
const subunit_panel = 0x48;

/// The consumer control's report map: one key at a time, by its index
/// (1 on) in `usages`; 0, none.
const report_map = [_]u8{
    0x05, 0x0c, // Usage Page (Consumer)
    0x09, 0x01, // Usage (Consumer Control)
    0xa1, 0x01, // Collection (Application)
    0x15, 0x01, // Logical Minimum (1)
    0x25, usages.len, // Logical Maximum
    0x75, 0x08, // Report Size (8)
    0x95, 0x01, // Report Count (1)
} ++ usageItems() ++ [_]u8{
    0x81, 0x00, // Input (Data, Array, Absolute)
    0xc0, // End Collection
};

/// The keys, as AVRCP's operation IDs, and the consumer usages they are.
const Key = struct { operation: u7, usage: u8 };
const usages = [_]Key{
    .{ .operation = 0x44, .usage = 0xb0 }, // play
    .{ .operation = 0x46, .usage = 0xb1 }, // pause
    .{ .operation = 0x45, .usage = 0xb7 }, // stop
    .{ .operation = 0x4b, .usage = 0xb5 }, // forward: the next track
    .{ .operation = 0x4c, .usage = 0xb6 }, // backward: the previous
    .{ .operation = 0x49, .usage = 0xb3 }, // fast forward
    .{ .operation = 0x48, .usage = 0xb4 }, // rewind
    .{ .operation = 0x41, .usage = 0xe9 }, // volume up
    .{ .operation = 0x42, .usage = 0xea }, // volume down
};

fn usageItems() [usages.len * 2]u8 {
    var items: [usages.len * 2]u8 = undefined;
    for (usages, 0..) |k, i| items[i * 2 ..][0..2].* = .{ 0x09, k.usage };
    return items;
}

/// A button, as a PASS THROUGH command says: which key (its index in
/// the report, 1 on), and whether it is pressed or let go.
pub const Button = struct { key: u8, pressed: bool };

/// What is done with a command from the device: the response to send
/// (in `out`), and the button it was, if it was one of ours.
pub const Answer = struct { response: []const u8, button: ?Button = null };

/// The answer to an AVCTP message from the device; null for one that
/// is not a command (or not whole).
pub fn answer(message: []const u8, out: []u8) ?Answer {
    // AVCTP: transaction, packet type (single), command; the profile.
    if (message.len < 3 or message.len > out.len) return null;
    if (message[0] & 0x0c != 0 or message[0] & 0x02 != 0) return null;
    const r = out[0..message.len];
    @memcpy(r, message);
    r[0] |= 0x02;
    if (std.mem.readInt(u16, message[1..3], .big) != pid_av_remote) {
        // Not a profile Dazzle has: said so (invalid profile).
        r[0] |= 0x01;
        return .{ .response = r[0..3] };
    }
    if (message.len < 6) return null;
    const opcode = message[5];
    switch (opcode) {
        opcode_pass_through => if (message.len >= 8 and message[4] == subunit_panel) {
            const operation: u7 = @truncate(message[6]);
            for (usages, 1..) |k, i| if (k.operation == operation) {
                r[3] = ctype_accepted;
                return .{ .response = r, .button = .{ .key = @intCast(i), .pressed = message[6] & 0x80 == 0 } };
            };
        },
        opcode_unit_info => if (message.len >= 11) {
            // A panel subunit; no company ID.
            r[3] = ctype_stable;
            r[6..11].* = .{ 0x07, subunit_panel, 0xff, 0xff, 0xff };
            return .{ .response = r };
        },
        opcode_subunit_info => if (message.len >= 11) {
            r[3] = ctype_stable;
            r[6..11].* = .{ 0x07, subunit_panel, 0xff, 0xff, 0xff };
            return .{ .response = r };
        },
        else => {},
    }
    r[3] = ctype_not_implemented;
    return .{ .response = r };
}

/// AVRCP to a device, once opened: its socket to poll, and its buttons
/// passed on as they come.
pub const Avrcp = struct {
    fd: linux.fd_t,
    uhid: linux.fd_t,
    address: Address,
    /// It has gone (Dazzle plays on without it).
    gone: bool = false,

    /// Opens AVCTP to `a`, and the uhid device its buttons become.
    pub fn open(v: *Avrcp, a: Address, name: []const u8, local: Address) !void {
        const sock = try bthid.connectL2cap(a, psm_avctp, 0, mgmt.security_medium, 10_000);
        errdefer sys.close(sock);
        const uhid = try bthid.createUhid(a, name, local, &report_map);
        v.* = .{ .fd = sock, .uhid = uhid, .address = a };
        print("dazzle: bluetooth: {f}: its buttons are media keys\n", .{a});
    }

    pub fn socket(v: *const Avrcp) linux.fd_t {
        return if (v.gone) -1 else v.fd;
    }

    /// Its socket is readable: what has come, answered.
    pub fn readable(v: *Avrcp) void {
        var buf: [512]u8 = undefined;
        const message = bthid.recv(v.fd, &buf, 0) catch {
            if (!v.gone) print("dazzle: bluetooth: {f}: AVRCP closed\n", .{v.address});
            return v.close();
        };
        var out: [512]u8 = undefined;
        const a = answer(message, &out) orelse return;
        _ = linux.write(v.fd, a.response.ptr, a.response.len);
        if (a.button) |b| bthid.inputReport(v.uhid, 0, &.{if (b.pressed) b.key else 0});
    }

    pub fn close(v: *Avrcp) void {
        if (v.gone) return;
        sys.close(v.fd);
        sys.close(v.uhid);
        v.gone = true;
    }
};

const testing = std.testing;

test "a button pressed and let go: accepted, and the key" {
    var out: [64]u8 = undefined;
    // Transaction 3, a CONTROL PASS THROUGH to the panel: play pressed.
    const press = [_]u8{ 0x30, 0x11, 0x0e, 0x00, 0x48, 0x7c, 0x44, 0x00 };
    const a = answer(&press, &out).?;
    try testing.expectEqualSlices(u8, &.{ 0x32, 0x11, 0x0e, 0x09, 0x48, 0x7c, 0x44, 0x00 }, a.response);
    try testing.expectEqual(Button{ .key = 1, .pressed = true }, a.button.?);
    // Let go.
    const release = [_]u8{ 0x40, 0x11, 0x0e, 0x00, 0x48, 0x7c, 0xc4, 0x00 };
    try testing.expectEqual(Button{ .key = 1, .pressed = false }, answer(&release, &out).?.button.?);
    // Next: the fourth key.
    const next = [_]u8{ 0x50, 0x11, 0x0e, 0x00, 0x48, 0x7c, 0x4b, 0x00 };
    try testing.expectEqual(@as(u8, 4), answer(&next, &out).?.button.?.key);
}

test "what is not a button: not implemented, or the unit's info" {
    var out: [64]u8 = undefined;
    // A button that is not ours (power): not implemented.
    const power = [_]u8{ 0x10, 0x11, 0x0e, 0x00, 0x48, 0x7c, 0x40, 0x00 };
    const a = answer(&power, &out).?;
    try testing.expectEqual(@as(u8, ctype_not_implemented), a.response[3]);
    try testing.expectEqual(@as(?Button, null), a.button);
    // AVRCP 1.3's vendor dependent commands: not implemented.
    const caps = [_]u8{ 0x20, 0x11, 0x0e, 0x01, 0x48, 0x00, 0x00, 0x19, 0x58, 0x10, 0x00, 0x00, 0x01, 0x03 };
    try testing.expectEqual(@as(u8, ctype_not_implemented), answer(&caps, &out).?.response[3]);
    // UNIT INFO: a panel.
    const unit = [_]u8{ 0x00, 0x11, 0x0e, 0x01, 0xff, 0x30, 0xff, 0xff, 0xff, 0xff, 0xff };
    try testing.expectEqualSlices(u8, &.{ 0x02, 0x11, 0x0e, 0x0c, 0xff, 0x30, 0x07, 0x48, 0xff, 0xff, 0xff }, answer(&unit, &out).?.response);
    // Another profile: invalid, in AVCTP's header alone.
    const other = [_]u8{ 0x00, 0x11, 0x0f, 0x00 };
    try testing.expectEqualSlices(u8, &.{ 0x03, 0x11, 0x0f }, answer(&other, &out).?.response);
    // A response, not a command: nothing.
    try testing.expectEqual(@as(?Answer, null), answer(&.{ 0x02, 0x11, 0x0e, 0x09, 0x48, 0x7c, 0x44, 0x00 }, &out));
}

test "the report map: a consumer control of the keys" {
    try testing.expectEqual(@as(u8, 0xa1), report_map[4]);
    try testing.expectEqual(@as(u8, usages.len), report_map[9]);
    try testing.expectEqual(@as(u8, 0xc0), report_map[report_map.len - 1]);
}
