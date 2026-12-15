//! The kernel's Bluetooth management socket (the "mgmt" API, as BlueZ's
//! doc/mgmt-api.txt has it): commands to an adapter, and the events it
//! sends back, each a little-endian header (code, adapter index, length)
//! and its parameters. And what a device's advertisement (its EIR data)
//! says about it.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");

const Address = sys.bluetooth.Address;
const DeviceKind = sys.bluetooth.DeviceKind;

pub const af_bluetooth = 31;
pub const btproto_hci = 1;
pub const btproto_l2cap = 0;
pub const btproto_hidp = 6;
pub const sol_bluetooth = 274;
pub const bt_security = 4;
pub const security_low = 1;
pub const security_medium = 2;

/// Not an adapter's: of the management interface as a whole.
pub const no_index: u16 = 0xffff;

pub const Op = enum(u16) {
    read_index_list = 0x0003,
    read_info = 0x0004,
    set_powered = 0x0005,
    set_connectable = 0x0007,
    set_bondable = 0x0009,
    set_ssp = 0x000b,
    set_le = 0x000d,
    set_device_class = 0x000e,
    set_local_name = 0x000f,
    load_link_keys = 0x0012,
    load_long_term_keys = 0x0013,
    disconnect = 0x0014,
    pin_code_reply = 0x0016,
    pin_code_negative_reply = 0x0017,
    set_io_capability = 0x0018,
    pair_device = 0x0019,
    cancel_pair_device = 0x001a,
    unpair_device = 0x001b,
    user_confirm_reply = 0x001c,
    user_confirm_negative_reply = 0x001d,
    user_passkey_negative_reply = 0x001f,
    start_discovery = 0x0023,
    stop_discovery = 0x0024,
    confirm_name = 0x0025,
    load_irks = 0x0030,
    add_device = 0x0033,
    remove_device = 0x0034,
    _,
};

pub const Event = enum(u16) {
    command_complete = 0x0001,
    command_status = 0x0002,
    index_added = 0x0004,
    index_removed = 0x0005,
    new_settings = 0x0006,
    new_link_key = 0x0009,
    new_long_term_key = 0x000a,
    device_connected = 0x000b,
    device_disconnected = 0x000c,
    connect_failed = 0x000d,
    pin_code_request = 0x000e,
    user_confirm_request = 0x000f,
    user_passkey_request = 0x0010,
    auth_failed = 0x0011,
    device_found = 0x0012,
    discovering = 0x0013,
    device_unpaired = 0x0016,
    passkey_notify = 0x0017,
    new_irk = 0x0018,
    _,
};

/// The adapter's settings (`read_info`, `new_settings`): bits.
pub const setting_powered: u32 = 1 << 0;

/// I/O capabilities: Dazzle has a screen and a keyboard (a number to type
/// on a keyboard being paired is shown).
pub const io_keyboard_display = 4;
/// Answers' statuses: it failed (as an LE device's pairing that went
/// unanswered does); it could not be connected to; it would not be paired
/// with (or with the key it has).
pub const status_failed = 0x03;
pub const status_connect_failed = 0x04;
pub const status_auth_failed = 0x05;

/// An answer's or event's status, in words (for the log).
pub fn statusText(status: u8) []const u8 {
    const words = [_][]const u8{ "done", "unknown command", "not connected", "failed", "could not connect", "authentication failed", "not paired", "no resources", "timed out", "already connected", "busy", "rejected", "not supported", "invalid parameters", "disconnected", "not powered", "cancelled", "invalid adapter", "blocked (RF kill)", "already paired", "permission denied" };
    return if (status < words.len) words[status] else "unknown status";
}

/// Why a device disconnected (`device_disconnected`), in words.
pub fn disconnectReason(reason: u8) []const u8 {
    const words = [_][]const u8{ "no reason given", "timed out", "by us", "by the device", "authentication failed", "suspending" };
    return if (reason < words.len) words[reason] else "unknown reason";
}

/// The actions of `add_device`.
pub const allow_incoming = 1;
pub const auto_connect = 2;

/// An event as it came (its parameters last until the next is read).
pub const Message = struct {
    event: Event,
    index: u16,
    params: []const u8,
};

pub const Socket = struct {
    fd: linux.fd_t,
    buf: [1024]u8 = undefined,

    pub fn open() !Socket {
        const fd: linux.fd_t = @intCast(try sys.check(linux.socket(af_bluetooth, linux.SOCK.RAW | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, btproto_hci)));
        errdefer sys.close(fd);
        // struct sockaddr_hci: family, device (none), channel (control).
        const addr = extern struct { family: u16, dev: u16, channel: u16 }{ .family = af_bluetooth, .dev = no_index, .channel = 3 };
        _ = try sys.check(linux.bind(fd, @ptrCast(&addr), @sizeOf(@TypeOf(addr))));
        return .{ .fd = fd };
    }

    pub fn close(s: *Socket) void {
        sys.close(s.fd);
    }

    pub fn send(s: *Socket, op: Op, index: u16, params: []const u8) void {
        var buf: [1024]u8 = undefined;
        if (params.len + 6 > buf.len) return;
        std.mem.writeInt(u16, buf[0..2], @intFromEnum(op), .little);
        std.mem.writeInt(u16, buf[2..4], index, .little);
        std.mem.writeInt(u16, buf[4..6], @intCast(params.len), .little);
        @memcpy(buf[6..][0..params.len], params);
        _ = linux.write(s.fd, &buf, params.len + 6);
    }

    /// The next event, if one has come.
    pub fn next(s: *Socket) ?Message {
        while (true) {
            const rc = linux.read(s.fd, &s.buf, s.buf.len);
            if (linux.errno(rc) != .SUCCESS or rc == 0) return null;
            if (parse(s.buf[0..rc])) |m| return m;
        }
    }
};

pub fn parse(bytes: []const u8) ?Message {
    if (bytes.len < 6) return null;
    const len = std.mem.readInt(u16, bytes[4..6], .little);
    if (bytes.len < 6 + @as(usize, len)) return null;
    return .{
        .event = @enumFromInt(std.mem.readInt(u16, bytes[0..2], .little)),
        .index = std.mem.readInt(u16, bytes[2..4], .little),
        .params = bytes[6..][0..len],
    };
}

/// A command's address parameter: the address (least significant byte
/// first) and its kind.
pub fn addressParams(a: Address) [7]u8 {
    var p: [7]u8 = undefined;
    p[0..6].* = a.wire();
    p[6] = @intFromEnum(a.kind);
    return p;
}

/// The address an event's parameters start with.
pub fn addressOf(params: []const u8) ?Address {
    if (params.len < 7 or params[6] > 2) return null;
    return Address.fromWire(params[0..6], @enumFromInt(params[6]));
}

/// A command's answer (`command_complete` or `command_status`).
pub const Answer = struct {
    op: Op,
    status: u8,
    params: []const u8,

    pub fn of(m: Message) ?Answer {
        if (m.params.len < 3) return null;
        if (m.event != .command_complete and m.event != .command_status) return null;
        return .{
            .op = @enumFromInt(std.mem.readInt(u16, m.params[0..2], .little)),
            .status = m.params[2],
            .params = if (m.event == .command_complete) m.params[3..] else &.{},
        };
    }
};

/// What a device's advertisement (or inquiry result) says: its name, its
/// class (classic) or appearance (LE), and whether it offers HID over GATT.
/// The MIDI over Bluetooth LE service (03B80E5A-EDE8-4B33-A751-6CE34EC4C700),
/// as it is sent (least significant byte first).
pub const midi_service_uuid = [16]u8{ 0x00, 0xc7, 0xc4, 0x4e, 0xe3, 0x6c, 0x51, 0xa7, 0x33, 0x4b, 0xe8, 0xed, 0x5a, 0x0e, 0xb8, 0x03 };

pub const Eir = struct {
    name: []const u8 = "",
    /// The name is the whole of it (not shortened).
    complete_name: bool = false,
    class: ?u24 = null,
    appearance: ?u16 = null,
    hid_service: bool = false,
    /// It plays sound (an A2DP sink).
    audio_sink: bool = false,
    /// It is a MIDI instrument or controller (MIDI over Bluetooth LE).
    midi_service: bool = false,

    pub fn parse(data: []const u8) Eir {
        var e: Eir = .{};
        var i: usize = 0;
        while (i < data.len) {
            const len = data[i];
            if (len == 0 or i + 1 + len > data.len) break;
            const field = data[i + 1];
            const v = data[i + 2 .. i + 1 + len];
            i += 1 + len;
            switch (field) {
                // 16-bit service UUIDs (some, or all).
                0x02, 0x03 => {
                    var k: usize = 0;
                    while (k + 2 <= v.len) : (k += 2) {
                        switch (std.mem.readInt(u16, v[k..][0..2], .little)) {
                            0x1812 => e.hid_service = true,
                            0x110b => e.audio_sink = true,
                            else => {},
                        }
                    }
                },
                // 128-bit service UUIDs (some, or all).
                0x06, 0x07 => {
                    var k: usize = 0;
                    while (k + 16 <= v.len) : (k += 16) {
                        if (std.mem.eql(u8, v[k..][0..16], &midi_service_uuid)) e.midi_service = true;
                    }
                },
                0x08 => if (!e.complete_name) {
                    e.name = v;
                },
                0x09 => {
                    e.name = v;
                    e.complete_name = true;
                },
                0x0d => if (v.len == 3) {
                    e.class = std.mem.readInt(u24, v[0..3], .little);
                },
                0x19 => if (v.len == 2) {
                    e.appearance = std.mem.readInt(u16, v[0..2], .little);
                },
                else => {},
            }
        }
        // Names are padded with zeros by some devices.
        if (std.mem.indexOfScalar(u8, e.name, 0)) |z| e.name = e.name[0..z];
        return e;
    }

    /// What it is: a keyboard, a mouse, another input device, headphones or
    /// a speaker, a MIDI instrument, or something else (which is not shown).
    pub fn kind(e: Eir) DeviceKind {
        if (e.class) |c| {
            // Peripheral (major class 5): keyboard, pointing device, both,
            // or (no keyboard or pointer) a joystick, games controller...
            if ((c >> 8) & 0x1f == 0x05) return switch ((c >> 6) & 0x3) {
                1 => .keyboard,
                2 => .mouse,
                else => .input,
            };
            // Audio/video (major class 4): a headset, headphones, a speaker,
            // hi-fi, a car's (not a microphone, a camera or a television).
            if ((c >> 8) & 0x1f == 0x04) switch ((c >> 2) & 0x3f) {
                1, 2, 5, 6, 7, 8, 10 => return .audio,
                else => {},
            };
        }
        if (e.appearance) |a| {
            // The HID category (0x03c0..0x03ff).
            if (a >> 6 == 0x0f) return switch (a) {
                0x03c1 => .keyboard,
                0x03c2 => .mouse,
                else => .input,
            };
        }
        if (e.hid_service) return .input;
        if (e.audio_sink) return .audio;
        if (e.midi_service) return .midi;
        return .other;
    }
};

const testing = std.testing;

test "events are read from the header and their parameters" {
    const bytes = [_]u8{ 0x12, 0x00, 0x00, 0x00, 0x03, 0x00, 1, 2, 3 };
    const m = parse(&bytes).?;
    try testing.expectEqual(Event.device_found, m.event);
    try testing.expectEqual(@as(u16, 0), m.index);
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, m.params);
    try testing.expect(parse(bytes[0..7]) == null);
    const done = [_]u8{ 0x01, 0x00, 0x00, 0x00, 0x05, 0x00, 0x19, 0x00, 0x00, 0xaa, 0xbb };
    const ans = Answer.of(parse(&done).?).?;
    try testing.expectEqual(Op.pair_device, ans.op);
    try testing.expectEqual(@as(u8, 0), ans.status);
    try testing.expectEqualSlices(u8, &.{ 0xaa, 0xbb }, ans.params);
}

test "an advertisement says what a device is called and what it is" {
    // A classic keyboard: its name, and class 0x002540 (peripheral, keyboard).
    const kb = [_]u8{ 0x09, 0x09 } ++ "Keyboard".* ++ [_]u8{ 0x04, 0x0d, 0x40, 0x25, 0x00 };
    const e = Eir.parse(&kb);
    try testing.expectEqualStrings("Keyboard", e.name);
    try testing.expectEqual(DeviceKind.keyboard, e.kind());
    // A mouse: class 0x002580.
    try testing.expectEqual(DeviceKind.mouse, Eir.parse(&.{ 0x04, 0x0d, 0x80, 0x25, 0x00 }).kind());
    // An LE mouse by its appearance (0x03c2), with a short name padded.
    const le = [_]u8{ 0x03, 0x19, 0xc2, 0x03, 0x05, 0x08, 'M', 'X', 0, 0 };
    const l = Eir.parse(&le);
    try testing.expectEqual(DeviceKind.mouse, l.kind());
    try testing.expectEqualStrings("MX", l.name);
    // Only the HID service: an input device of some sort.
    try testing.expectEqual(DeviceKind.input, Eir.parse(&.{ 0x05, 0x03, 0x0f, 0x18, 0x12, 0x18 }).kind());
    // A headset (audio/video, class 0x240404), and a speaker only saying
    // it is an A2DP sink.
    try testing.expectEqual(DeviceKind.audio, Eir.parse(&.{ 0x04, 0x0d, 0x04, 0x04, 0x24 }).kind());
    try testing.expectEqual(DeviceKind.audio, Eir.parse(&.{ 0x03, 0x03, 0x0b, 0x11 }).kind());
    // A camera (audio/video, minor class 13) is not shown.
    try testing.expectEqual(DeviceKind.other, Eir.parse(&.{ 0x04, 0x0d, 0x34, 0x04, 0x00 }).kind());
    // A MIDI keyboard: the MIDI service, among all its 128-bit ones.
    try testing.expectEqual(DeviceKind.midi, Eir.parse(&([_]u8{ 0x11, 0x07 } ++ midi_service_uuid)).kind());
    // A field longer than what is left is not read.
    try testing.expectEqualStrings("", Eir.parse(&.{ 0x09, 0x09, 'a' }).name);
}

test "addresses go in commands least significant byte first" {
    const a = Address.parse("11:22:33:44:55:66", .le_random).?;
    try testing.expectEqualSlices(u8, &.{ 0x66, 0x55, 0x44, 0x33, 0x22, 0x11, 2 }, &addressParams(a));
    try testing.expect(addressOf(&addressParams(a)).?.eql(a));
}
