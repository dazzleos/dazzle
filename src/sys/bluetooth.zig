//! The Bluetooth manager's protocol. Init runs the manager
//! (src/init/bluetooth.zig), the one process that drives the Bluetooth
//! adapter: it finds keyboards and mice, pairs with them, and connects
//! them, so that they are input devices (/dev/input/eventN) as USB ones
//! are. It listens on /os/sockets/bluetooth, and answers only the
//! settings app, the setup app and the shell (checked by the program the
//! connecting process runs).
//!
//! The protocol is `sys.ipc`'s, service "bluetooth". Each request
//! (`Request`) is a call named after it, its payload the arguments,
//! answered with the `Report` after it; a client may subscribe to
//! "status", the `Report` each time it changes:
//!
//!     status
//!     power(bool)      turn Bluetooth on or off
//!     scan(bool)       look for keyboards and mice to add, or stop
//!     pair(Address)    pair with a device found, and connect it
//!     forget(Address)  unpair a device, and disconnect it
//!     cancel           stop pairing
//!
//! A keyboard asks for a number to be typed on it as it pairs: the report
//! has it (`Pairing.passkey`) until pairing is done. Paired devices are
//! kept in `/data/system/bluetooth`, with their keys, and connect again by
//! themselves.

const std = @import("std");
const sys = @import("sys.zig");

/// The manager's socket.
pub const socket_path = "/os/sockets/bluetooth";

/// Where the paired devices and whether Bluetooth is on are kept.
pub const settings_file = "/data/system/bluetooth";

/// The programs the manager answers.
pub const allowed_programs = [_][]const u8{ "/os/shell/dazzle-settings", "/os/shell/dazzle-setup", "/os/shell/dazzle-shell" };

pub fn isAllowedProgram(exe: []const u8) bool {
    for (allowed_programs) |p| if (std.mem.eql(u8, exe, p)) return true;
    return false;
}

/// The service's name.
pub const service = "bluetooth";

pub const max_devices = 16;

/// A device's battery: whether it is charging.
pub const Power = enum(u8) {
    unknown,
    discharging,
    charging,
    full,

    pub fn parse(text: []const u8) ?Power {
        return std.meta.stringToEnum(Power, text);
    }
};
pub const max_name = 48;

/// A device's address, and its kind: classic (BR/EDR), or Bluetooth LE
/// with a public or a random address. As the kernel numbers them.
pub const Address = struct {
    /// Most significant byte first, as it is written.
    bytes: [6]u8 = @splat(0),
    kind: Kind = .bredr,

    pub const Kind = enum(u8) { bredr = 0, le_public = 1, le_random = 2 };

    pub fn eql(a: Address, b: Address) bool {
        return a.kind == b.kind and std.mem.eql(u8, &a.bytes, &b.bytes);
    }

    pub fn isLe(a: Address) bool {
        return a.kind != .bredr;
    }

    /// From the kernel's order (least significant byte first).
    pub fn fromWire(b: *const [6]u8, kind: Kind) Address {
        var a: Address = .{ .kind = kind };
        for (0..6) |i| a.bytes[i] = b[5 - i];
        return a;
    }

    /// In the kernel's order.
    pub fn wire(a: Address) [6]u8 {
        var b: [6]u8 = undefined;
        for (0..6) |i| b[i] = a.bytes[5 - i];
        return b;
    }

    /// "AA:BB:CC:DD:EE:FF".
    pub fn format(a: Address, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (a.bytes, 0..) |byte, i| {
            if (i > 0) try w.writeByte(':');
            try w.print("{X:0>2}", .{byte});
        }
    }

    /// "AA:BB:CC:DD:EE:FF" (any case); null if it is not one.
    pub fn parse(text: []const u8, kind: Kind) ?Address {
        if (text.len != 17) return null;
        var a: Address = .{ .kind = kind };
        for (0..6) |i| {
            if (i > 0 and text[i * 3 - 1] != ':') return null;
            a.bytes[i] = std.fmt.parseInt(u8, text[i * 3 ..][0..2], 16) catch return null;
        }
        return a;
    }
};

/// What a device is, as far as it says.
pub const DeviceKind = enum {
    keyboard,
    mouse,
    /// A keyboard with a pointer (a touchpad), or a games controller.
    input,
    /// Headphones or a speaker (classic Bluetooth's A2DP).
    audio,
    /// A MIDI instrument or controller (MIDI over Bluetooth LE).
    midi,
    other,
};

pub const Device = struct {
    address: Address = .{},
    name_buf: [max_name]u8 = @splat(0),
    name_len: u8 = 0,
    kind: DeviceKind = .other,
    paired: bool = false,
    connected: bool = false,
    /// Signal strength when last found, in dBm (0: not known).
    rssi: i8 = 0,

    pub fn name(d: *const Device) []const u8 {
        return d.name_buf[0..d.name_len];
    }

    pub fn setName(d: *Device, n: []const u8) void {
        d.name_len = copyName(&d.name_buf, n);
    }
};

/// `n` in `buf`, cut to whole UTF-8 characters if it is too long: its length.
fn copyName(buf: *[max_name]u8, n: []const u8) u8 {
    var len = @min(n.len, buf.len);
    while (len > 0 and len < n.len and n[len] & 0xc0 == 0x80) len -= 1;
    @memcpy(buf[0..len], n[0..len]);
    return @intCast(len);
}

/// Pairing with a device: under way, waiting for a number to be typed on
/// it, or how it ended.
pub const Pairing = struct {
    address: Address = .{},
    /// The device's name and kind (it may be gone from those found by the
    /// time pairing ends).
    name_buf: [max_name]u8 = @splat(0),
    name_len: u8 = 0,
    kind: DeviceKind = .other,
    state: State = .none,
    /// The number to type on the keyboard (then Enter), while `typing`.
    passkey: u32 = 0,
    /// How many digits of it have been typed (when the keyboard says).
    typed: u8 = 0,
    /// A PIN (legacy pairing) rather than a six-digit passkey: `passkey`
    /// has `digits` digits.
    digits: u8 = 6,

    pub fn name(p: *const Pairing) []const u8 {
        return p.name_buf[0..p.name_len];
    }

    pub fn setName(p: *Pairing, n: []const u8) void {
        p.name_len = copyName(&p.name_buf, n);
    }

    pub const State = enum {
        none,
        pairing,
        /// The passkey is to be typed on the keyboard.
        typing,
        /// Paired; connecting it.
        connecting,
        done,
        /// It could not be paired (said for a few seconds, then `none`).
        failed,
    };
};

pub const Report = struct {
    /// There is a Bluetooth adapter.
    available: bool = false,
    powered: bool = false,
    scanning: bool = false,
    pairing: Pairing = .{},
    /// The paired devices, then those found while scanning (keyboards,
    /// mice and other input devices only), strongest first.
    devices: [max_devices]Device = @splat(.{}),
    len: usize = 0,
    /// The manager refused the client (as `ask` says; never sent).
    denied: bool = false,
    /// Each device's battery (by its place in `devices`), in percent,
    /// while it is connected and says (Bluetooth LE ones with the Battery
    /// Service or Logitech's HID++, and speakers and headphones that tell
    /// over hands-free).
    battery: [max_devices]?u8 = @splat(null),
    /// Whether each is charging, as it says.
    power: [max_devices]Power = @splat(.unknown),

    pub fn slice(r: *const Report) []const Device {
        return r.devices[0..r.len];
    }

    pub fn find(r: *const Report, a: Address) ?*const Device {
        for (r.slice()) |*d| if (d.address.eql(a)) return d;
        return null;
    }
};

pub const Request = union(enum) {
    status,
    power: bool,
    scan: bool,
    pair: Address,
    forget: Address,
    cancel,
};

/// Sends the manager `request` and returns its report (`denied` if it was
/// refused); null if it cannot be reached, does not understand, or does
/// not answer in time.
pub fn ask(request: Request) ?Report {
    var mem: [16 * 1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&mem);
    var c = sys.ipc.Client.connect(fba.allocator(), socket_path, service) catch return null;
    defer c.deinit();
    var scratch: [64]u8 = undefined;
    var arena: std.heap.FixedBufferAllocator = .init(&scratch);
    const answer = switch (request) {
        inline else => |args, tag| c.callWait(Report, @tagName(tag), args, arena.allocator(), 3000),
    } catch return null;
    return switch (answer) {
        .ok => |r| r,
        .err => |e| if (std.mem.eql(u8, e.code, "denied")) .{ .denied = true } else null,
    };
}

/// A live connection to the manager that receives a new `Report` whenever
/// Bluetooth changes.
pub const Subscription = sys.ipc.Subscription(Report, socket_path, service, "status");

const testing = std.testing;

test "addresses are written and read most significant byte first, and sent the other way round" {
    const a = Address.parse("aa:BB:0c:dd:ee:01", .le_random).?;
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("AA:BB:0C:DD:EE:01", try std.fmt.bufPrint(&buf, "{f}", .{a}));
    try testing.expectEqualSlices(u8, &.{ 0x01, 0xee, 0xdd, 0x0c, 0xbb, 0xaa }, &a.wire());
    try testing.expect(Address.fromWire(&a.wire(), .le_random).eql(a));
    try testing.expect(!Address.fromWire(&a.wire(), .le_public).eql(a));
    try testing.expect(Address.parse("aa:bb:cc:dd:ee", .bredr) == null);
    try testing.expect(Address.parse("aa-bb-cc-dd-ee-ff", .bredr) == null);
}

test "a long name is cut at a whole character" {
    var d: Device = .{};
    d.setName("Ünïcödé keyboard with a very long name indeed, longer than fits");
    try testing.expect(d.name().len <= max_name);
    try testing.expect(std.unicode.utf8ValidateSlice(d.name()));
}

test "reports go over the protocol" {
    var r: Report = .{ .available = true, .powered = true, .len = 1 };
    r.devices[0] = .{ .address = Address.parse("01:02:03:04:05:06", .bredr).?, .kind = .keyboard, .paired = true };
    r.devices[0].setName("Keyboard");
    r.pairing = .{ .state = .typing, .passkey = 123456 };
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    try sys.ipc.encode(&bytes, testing.allocator, r);
    var scratch: [64]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
    const back = try sys.ipc.decode(Report, bytes.items, fba.allocator());
    try testing.expectEqualStrings("Keyboard", back.slice()[0].name());
    try testing.expectEqual(@as(u32, 123456), back.pairing.passkey);
    try testing.expectEqual(DeviceKind.keyboard, back.slice()[0].kind);
}
