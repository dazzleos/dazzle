//! The Bluetooth manager: finds keyboards and mice, pairs with them and
//! connects them, so that they are input devices as USB ones are.
//!
//! Init forks it early. It runs as the Dazzle user and keeps only the
//! capabilities this needs: driving the adapter and handing classic
//! devices to the kernel (CAP_NET_ADMIN), listening on the HID channels
//! (CAP_NET_BIND_SERVICE: they are below 4097), and opening /dev/uhid and
//! writing /data/system/bluetooth (CAP_DAC_OVERRIDE, CAP_CHOWN).
//!
//! It drives the adapter through the kernel's management socket
//! (btmgmt.zig): sets it up (pairing as a computer with a screen and a
//! keyboard, so that a keyboard being paired is given a number to type),
//! scans, pairs, and keeps the keys pairing makes in
//! /data/system/bluetooth, giving them back to the kernel at each start
//! with the devices it is to let connect. A device paired, or connecting
//! again later, is set up in a process of its own (bthid.zig): a classic
//! one's HID record is read and its channels handed to the kernel; an LE
//! one is read and passed on through uhid while it is connected. A
//! classic device connecting again by itself (a key pressed) opens its
//! channels to Dazzle: they are taken here and handed to the kernel.
//!
//! A classic device's battery is its own process's to say if it is an
//! LE one's; a games controller's is its kernel driver's (hid-nintendo,
//! hid-playstation, hid-sony): a power supply under its HID device, under
//! its connection, which the kernel's uevents say come and go. Its level
//! and state are read from it as they come, and again every so often
//! while a program is following the report (Settings, open): these
//! drivers say nothing when they change (`KernelBattery`).
//!
//! It listens on /os/sockets/bluetooth (see `sys.bluetooth` for the
//! protocol) and answers only the settings app, the setup app and the
//! shell.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const sys = @import("sys");
const mgmt = @import("btmgmt.zig");
const bthid = @import("bthid.zig");
const bta2dp = @import("bta2dp.zig");

const proto = sys.bluetooth;
const Address = proto.Address;
const print = sys.print;

/// How long scanning goes on for once asked.
const scan_ns = 60 * std.time.ns_per_s;
/// How long pairing may take (a number to type, say).
const pair_ns = 90 * std.time.ns_per_s;
/// Logs what happened to a device (not while testing).
fn log(comptime fmt: []const u8, args: anytype) void {
    if (!builtin.is_test) print(fmt, args);
}

/// How long a pairing that failed is said to have.
const failed_ns = 5 * std.time.ns_per_s;

pub fn start() ?linux.pid_t {
    const rc = linux.fork();
    switch (linux.errno(rc)) {
        .SUCCESS => if (rc != 0) return @intCast(rc),
        else => |e| {
            print(sys.log_error ++ "dazzle: bluetooth: fork failed ({s})\n", .{@tagName(e)});
            return null;
        },
    }
    sys.dropPrivilegesKeeping(&.{ .net_admin, .net_bind_service, .dac_override, .chown }) catch |err| {
        print(sys.log_warning ++ "dazzle: bluetooth: cannot drop privileges ({s})\n", .{@errorName(err)});
        linux.exit(1);
    };
    sys.ignoreBrokenPipes();
    run() catch |err| print(sys.log_error ++ "dazzle: bluetooth: stopped ({s})\n", .{@errorName(err)});
    linux.exit(1);
}

// --- What is kept: the paired devices, and their keys ------------------------

pub const max_known = 8;

/// A classic device's link key.
pub const LinkKey = struct { kind: u8, value: [16]u8, pin_len: u8 };

/// An LE device's long-term key (one for each role).
pub const Ltk = struct { kind: u8, central: u8, size: u8, ediv: u16, rand: [8]u8, value: [16]u8 };

pub const Known = struct {
    device: proto.Device,
    link_key: ?LinkKey = null,
    ltk: [2]?Ltk = .{ null, null },
    irk: ?[16]u8 = null,
    /// A classic device's HID record (read once, as it is paired).
    hid: ?bthid.HidInfo = null,
};

pub const Store = struct {
    powered: bool = true,
    known: [max_known]Known = undefined,
    len: usize = 0,

    pub fn slice(s: *Store) []Known {
        return s.known[0..s.len];
    }

    pub fn find(s: *Store, a: Address) ?*Known {
        for (s.slice()) |*k| if (k.device.address.eql(a)) return k;
        return null;
    }

    /// The device at `a`, kept from now on (the oldest is dropped if there
    /// are too many).
    pub fn add(s: *Store, a: Address) *Known {
        if (s.find(a)) |k| return k;
        if (s.len == max_known) s.remove(0);
        s.known[s.len] = .{ .device = .{ .address = a, .paired = true } };
        s.len += 1;
        return &s.known[s.len - 1];
    }

    pub fn remove(s: *Store, i: usize) void {
        std.mem.copyForwards(Known, s.known[i .. s.len - 1], s.known[i + 1 .. s.len]);
        s.len -= 1;
    }

    /// As it is written in /data/system/bluetooth:
    ///
    ///     power on|off
    ///     device <address> <bredr|le_public|le_random> <kind> <name, hex>
    ///     key <kind> <pin length> <key>             (classic)
    ///     ltk <kind> <central> <size> <ediv> <rand> <key>   (LE)
    ///     irk <key>                                  (LE)
    ///     hid <HID record>                           (classic)
    ///
    /// Each line after a "device" is of that device.
    pub fn write(s: *Store, w: *std.Io.Writer) !void {
        try w.print("power {s}\n", .{if (s.powered) "on" else "off"});
        for (s.slice()) |*k| {
            const d = &k.device;
            try w.print("device {f} {s} {s} {x}\n", .{ d.address, @tagName(d.address.kind), @tagName(d.kind), d.name() });
            if (k.link_key) |l| try w.print("key {d} {d} {x}\n", .{ l.kind, l.pin_len, &l.value });
            for (k.ltk) |maybe| if (maybe) |l| try w.print("ltk {d} {d} {d} {d} {x} {x}\n", .{ l.kind, l.central, l.size, l.ediv, &l.rand, &l.value });
            if (k.irk) |irk| try w.print("irk {x}\n", .{&irk});
            if (k.hid) |*h| {
                try w.writeAll("hid ");
                try h.write(w);
                try w.writeAll("\n");
            }
        }
    }

    pub fn parse(text: []const u8) Store {
        var s: Store = .{};
        var lines = std.mem.splitScalar(u8, text, '\n');
        var cur: ?*Known = null;
        while (lines.next()) |line| {
            var it = std.mem.tokenizeScalar(u8, line, ' ');
            const word = it.next() orelse continue;
            if (std.mem.eql(u8, word, "power")) {
                s.powered = !std.mem.eql(u8, it.next() orelse "on", "off");
            } else if (std.mem.eql(u8, word, "device")) {
                cur = null;
                const addr_text = it.next() orelse continue;
                const kind = std.meta.stringToEnum(Address.Kind, it.next() orelse continue) orelse continue;
                const a = Address.parse(addr_text, kind) orelse continue;
                if (s.len == max_known) continue;
                const k = s.add(a);
                k.device.kind = std.meta.stringToEnum(proto.DeviceKind, it.next() orelse "other") orelse .other;
                var name: [proto.max_name]u8 = undefined;
                const hex = it.next() orelse "";
                if (hex.len / 2 <= name.len) k.device.setName(std.fmt.hexToBytes(&name, hex) catch "");
                cur = k;
            } else if (cur) |k| {
                if (std.mem.eql(u8, word, "key")) {
                    var l: LinkKey = undefined;
                    l.kind = std.fmt.parseInt(u8, it.next() orelse continue, 10) catch continue;
                    l.pin_len = std.fmt.parseInt(u8, it.next() orelse continue, 10) catch continue;
                    if (!hexInto(&l.value, it.next())) continue;
                    k.link_key = l;
                } else if (std.mem.eql(u8, word, "ltk")) {
                    var l: Ltk = undefined;
                    l.kind = std.fmt.parseInt(u8, it.next() orelse continue, 10) catch continue;
                    l.central = std.fmt.parseInt(u8, it.next() orelse continue, 10) catch continue;
                    l.size = std.fmt.parseInt(u8, it.next() orelse continue, 10) catch continue;
                    l.ediv = std.fmt.parseInt(u16, it.next() orelse continue, 10) catch continue;
                    if (!hexInto(&l.rand, it.next()) or !hexInto(&l.value, it.next())) continue;
                    k.ltk[@min(l.central, 1)] = l;
                } else if (std.mem.eql(u8, word, "irk")) {
                    var irk: [16]u8 = undefined;
                    if (hexInto(&irk, it.next())) k.irk = irk;
                } else if (std.mem.eql(u8, word, "hid")) {
                    k.hid = bthid.HidInfo.parse(it.rest());
                }
            }
        }
        return s;
    }
};

fn hexInto(out: []u8, text: ?[]const u8) bool {
    const t = text orelse return false;
    if (t.len != out.len * 2) return false;
    _ = std.fmt.hexToBytes(out, t) catch return false;
    return true;
}

fn load() Store {
    const text = sys.readFileAlloc(std.heap.page_allocator, proto.settings_file, 64 * 1024) catch return .{};
    defer std.heap.page_allocator.free(text);
    return Store.parse(text);
}

fn save(s: *Store) bool {
    if (linux.errno(linux.access(sys.system.config_dir, linux.F_OK)) != .SUCCESS) return false;
    var buf: [48 * 1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    s.write(&w) catch return false;
    const fd = sys.open(proto.settings_file, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }) catch |err| {
        print(sys.log_warning ++ "dazzle: bluetooth: cannot write {s}: {s}\n", .{ proto.settings_file, @errorName(err) });
        return false;
    };
    defer sys.close(fd);
    const data = w.buffered();
    _ = linux.write(fd, data.ptr, data.len);
    _ = linux.fsync(fd);
    // Its keys are secrets: root's alone.
    _ = linux.fchmod(fd, 0o600);
    _ = linux.fchown(fd, 0, 0);
    return true;
}

// --- The manager ----------------------------------------------------------------

/// A process setting a device up (and, for an LE one, passing its reports
/// on), and what it has said so far.
const Child = struct {
    /// The process talking to the device, held by a handle: its number
    /// alone could come to mean another process (see `sys.Child`).
    child: sys.Child,
    address: Address,
    out: ?linux.fd_t,
    said: [16 + 2 * bthid.max_descriptor + 64]u8 = undefined,
    said_len: usize = 0,
    /// Its device's battery, in percent, and whether it is charging, as it
    /// last said.
    battery: ?u8 = null,
    power: proto.Power = .unknown,
};

/// A device's battery as its kernel driver has it: a power supply under
/// its HID device, from its uevents. Which device's is its connection's
/// (".../hci0/hci0:11/0005:057E:2009.0005/power_supply/...": connection
/// 11's, whose address the kernel's list of connections gives). Its HID
/// device's HID_UNIQ, and its name, may say the address the controller
/// says it has, which may not be its own (8BitDo's).
const KernelBattery = struct {
    address: Address,
    /// The connection it is under (`connection`).
    conn: Connection = .{},
    battery: ?u8 = null,
    power: proto.Power = .unknown,
    /// Where it is under /sys (its DEVPATH), to read it again.
    path_buf: [256]u8 = undefined,
    path_len: usize = 0,

    /// How often its level and state are read again, while followed.
    const read_every_ns = 10 * std.time.ns_per_s;

    fn path(kb: *const KernelBattery) []const u8 {
        return kb.path_buf[0..kb.path_len];
    }

    /// Reads its level and state again, from its uevent file under /sys.
    fn readAgain(kb: *KernelBattery) void {
        var path_buf: [300]u8 = undefined;
        const file = std.fmt.bufPrintSentinel(&path_buf, "/sys{s}/uevent", .{kb.path()}, 0) catch return;
        const fd = sys.open(file, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch return;
        defer sys.close(fd);
        var buf: [1024]u8 = undefined;
        const rc = linux.read(fd, &buf, buf.len);
        if (linux.errno(rc) != .SUCCESS) return;
        kb.read(buf[0..rc]);
    }

    /// Its level and state, as `properties` (its uevent's, or its uevent
    /// file's: "POWER_SUPPLY_STATUS=Discharging", and so on) say.
    fn read(kb: *KernelBattery, properties: []const u8) void {
        var it = std.mem.tokenizeAny(u8, properties, "\x00\n");
        var percent: ?u8 = null;
        var level: ?u8 = null;
        kb.power = .unknown;
        while (it.next()) |field| {
            const eq = std.mem.indexOfScalar(u8, field, '=') orelse continue;
            const key = field[0..eq];
            const value = field[eq + 1 ..];
            if (std.mem.eql(u8, key, "POWER_SUPPLY_CAPACITY")) {
                if (std.fmt.parseInt(u8, value, 10)) |pct| {
                    percent = @min(pct, 100);
                } else |_| {}
            } else if (std.mem.eql(u8, key, "POWER_SUPPLY_CAPACITY_LEVEL")) {
                level = capacityLevel(value);
            } else if (std.mem.eql(u8, key, "POWER_SUPPLY_STATUS")) {
                kb.power = if (std.mem.eql(u8, value, "Charging")) .charging else if (std.mem.eql(u8, value, "Discharging") or std.mem.eql(u8, value, "Not charging")) .discharging else if (std.mem.eql(u8, value, "Full")) .full else .unknown;
            }
        }
        kb.battery = percent orelse level;
    }

    /// A power supply's uevent ("change@/devices/...\x00ACTION=change\x00
    /// SUBSYSTEM=power_supply\x00POWER_SUPPLY_NAME=..."): the battery it
    /// says, and whether it went (removed); null if it is not one of a
    /// device's.
    fn parse(msg: []const u8) ?struct { battery: KernelBattery, removed: bool } {
        var it = std.mem.splitScalar(u8, msg, 0);
        _ = it.next();
        var power_supply = false;
        var removed = false;
        var kb: KernelBattery = .{ .address = .{} };
        while (it.next()) |field| {
            const eq = std.mem.indexOfScalar(u8, field, '=') orelse continue;
            const key = field[0..eq];
            const value = field[eq + 1 ..];
            if (std.mem.eql(u8, key, "SUBSYSTEM")) {
                power_supply = std.mem.eql(u8, value, "power_supply");
            } else if (std.mem.eql(u8, key, "DEVPATH")) {
                kb.path_len = @min(value.len, kb.path_buf.len);
                @memcpy(kb.path_buf[0..kb.path_len], value[0..kb.path_len]);
            } else if (std.mem.eql(u8, key, "ACTION")) {
                removed = std.mem.eql(u8, value, "remove");
            }
        }
        if (!power_supply) return null;
        kb.read(msg);
        return .{ .battery = kb, .removed = removed };
    }

    /// A Bluetooth connection: an adapter's, by its handle.
    const Connection = struct { adapter: u16 = 0, handle: u16 = 0 };

    /// The connection a power supply is under: "/hci0:11/" is adapter
    /// 0's connection 11.
    fn connection(devpath: []const u8) ?Connection {
        var parts = std.mem.splitScalar(u8, devpath, '/');
        while (parts.next()) |part| {
            if (!std.mem.startsWith(u8, part, "hci")) continue;
            const colon = std.mem.indexOfScalar(u8, part, ':') orelse continue;
            const adapter = std.fmt.parseInt(u16, part[3..colon], 10) catch continue;
            const handle = std.fmt.parseInt(u16, part[colon + 1 ..], 10) catch continue;
            return .{ .adapter = adapter, .handle = handle };
        }
        return null;
    }

    /// A level the driver gives in words (hid-nintendo's), as a percent.
    fn capacityLevel(word: []const u8) ?u8 {
        const levels = [_]struct { []const u8, u8 }{ .{ "Critical", 5 }, .{ "Low", 20 }, .{ "Normal", 60 }, .{ "High", 85 }, .{ "Full", 100 } };
        for (levels) |l| if (std.mem.eql(u8, word, l[0])) return l[1];
        return null;
    }
};

/// A classic device's control channel, come before its interrupt channel.
const Waiting = struct { from: Address, fd: linux.fd_t, since: u64 };

const Manager = struct {
    sock: mgmt.Socket,
    store: Store,
    dirty: bool = false,
    index: ?u16 = null,
    local: Address = .{},
    powered: bool = false,
    /// Scanning asked for, until then; and whether the adapter is now.
    scan_until: ?u64 = null,
    discovering: bool = false,
    /// Devices found (those not paired), as their adverts say.
    found: [32]proto.Device = undefined,
    found_len: usize = 0,
    pairing: proto.Pairing = .{},
    pairing_since: u64 = 0,
    /// When pairing was seen to have failed (it is said for `failed_ns`).
    failed_since: ?u64 = null,
    /// Whether the device being paired was not paired before.
    pairing_new: bool = false,
    /// Whether pairing was tried again, having failed as a first try often
    /// does (a speaker with our old key, a device slow to answer).
    pairing_retried: bool = false,
    children: [max_known]?Child = @splat(null),
    /// Devices' batteries as their kernel drivers have them.
    kernel_batteries: [max_known]?KernelBattery = @splat(null),
    /// When they are next read again, while a program follows the report.
    batteries_read_at: u64 = 0,
    followed: bool = false,
    listeners: [2]?linux.fd_t = .{ null, null },
    waiting: [4]?Waiting = @splat(null),

    fn send(m: *Manager, op: mgmt.Op, params: []const u8) void {
        if (m.index) |i| m.sock.send(op, i, params);
    }

    fn sendFlag(m: *Manager, op: mgmt.Op, on: bool) void {
        m.send(op, &.{@intFromBool(on)});
    }

    // The adapter, as it comes: set up, given what was kept, and powered
    // (if Bluetooth is on).
    fn setUp(m: *Manager, index: u16) void {
        m.index = index;
        m.sock.send(.read_info, index, &.{});
        m.send(.set_io_capability, &.{mgmt.io_keyboard_display});
        m.sendFlag(.set_ssp, true);
        m.sendFlag(.set_le, true);
        m.sendFlag(.set_bondable, true);
        m.sendFlag(.set_connectable, true);
        // A computer (major class 1), named as it is.
        m.send(.set_device_class, &.{ 0x01, 0x00 });
        var name: [249 + 11]u8 = @splat(0);
        var host: [64]u8 = undefined;
        const h = std.mem.trim(u8, sys.readFile("/proc/sys/kernel/hostname", &host) orelse "Dazzle", " \n");
        @memcpy(name[0..@min(h.len, 248)], h[0..@min(h.len, 248)]);
        m.send(.set_local_name, &name);
        m.loadKeys();
        m.sendFlag(.set_powered, m.store.powered);
    }

    fn loadKeys(m: *Manager) void {
        var buf: [3 + max_known * 25]u8 = undefined;
        var n: usize = 3;
        for (m.store.slice()) |*k| if (k.link_key) |l| {
            @memcpy(buf[n..][0..7], &mgmt.addressParams(k.device.address));
            buf[n + 7] = l.kind;
            @memcpy(buf[n + 8 ..][0..16], &l.value);
            buf[n + 24] = l.pin_len;
            n += 25;
        };
        buf[0] = 0; // no debug keys
        std.mem.writeInt(u16, buf[1..3], @intCast((n - 3) / 25), .little);
        m.send(.load_link_keys, buf[0..n]);

        var lbuf: [2 + 2 * max_known * 36]u8 = undefined;
        n = 2;
        for (m.store.slice()) |*k| for (k.ltk) |maybe| if (maybe) |l| {
            @memcpy(lbuf[n..][0..7], &mgmt.addressParams(k.device.address));
            lbuf[n + 7] = l.kind;
            lbuf[n + 8] = l.central;
            lbuf[n + 9] = l.size;
            std.mem.writeInt(u16, lbuf[n + 10 ..][0..2], l.ediv, .little);
            @memcpy(lbuf[n + 12 ..][0..8], &l.rand);
            @memcpy(lbuf[n + 20 ..][0..16], &l.value);
            n += 36;
        };
        std.mem.writeInt(u16, lbuf[0..2], @intCast((n - 2) / 36), .little);
        m.send(.load_long_term_keys, lbuf[0..n]);

        var ibuf: [2 + max_known * 23]u8 = undefined;
        n = 2;
        for (m.store.slice()) |*k| if (k.irk) |irk| {
            @memcpy(ibuf[n..][0..7], &mgmt.addressParams(k.device.address));
            @memcpy(ibuf[n + 7 ..][0..16], &irk);
            n += 23;
        };
        std.mem.writeInt(u16, ibuf[0..2], @intCast((n - 2) / 23), .little);
        m.send(.load_irks, ibuf[0..n]);
    }

    /// Powered: the paired devices may connect (an LE one is connected to
    /// when it is about), and classic ones' channels are listened for.
    fn becamePowered(m: *Manager) void {
        for (m.store.slice()) |*k| m.allow(k.device.address);
        // Headphones and speakers: played to, if they are on.
        for (m.store.slice()) |*k| if (k.device.kind == .audio) m.spawn(k);
        for ([_]u16{ bthid.psm_hid_control, bthid.psm_hid_interrupt }, &m.listeners) |psm, *l| {
            if (l.* == null) l.* = bthid.listenL2cap(psm) catch |err| blk: {
                print(sys.log_warning ++ "dazzle: bluetooth: cannot listen for HID channels ({s})\n", .{@errorName(err)});
                break :blk null;
            };
        }
        if (m.scan_until != null) m.discover();
    }

    fn allow(m: *Manager, a: Address) void {
        var p: [8]u8 = undefined;
        p[0..7].* = mgmt.addressParams(a);
        p[7] = if (a.isLe()) mgmt.auto_connect else mgmt.allow_incoming;
        m.send(.add_device, &p);
    }

    fn discover(m: *Manager) void {
        // Not while pairing or connecting: the kernel connects to an LE
        // device only once scanning stops.
        if (!m.powered or m.discovering or m.pairing.state == .pairing or m.pairing.state == .typing or m.pairing.state == .connecting) return;
        m.send(.start_discovery, &.{7});
        m.discovering = true;
    }

    fn stopDiscovering(m: *Manager) void {
        if (m.discovering) m.send(.stop_discovery, &.{7});
        m.discovering = false;
    }

    fn handle(m: *Manager, msg: mgmt.Message, now: u64) void {
        const p = msg.params;
        if (msg.index != (m.index orelse msg.index) and msg.event != .index_added) return;
        switch (msg.event) {
            .command_complete, .command_status => m.answered(mgmt.Answer.of(msg) orelse return, msg.index),
            .index_added => if (m.index == null) m.setUp(msg.index),
            .index_removed => if (m.index == msg.index) {
                m.index = null;
                m.powered = false;
                m.discovering = false;
            },
            .new_settings => if (p.len >= 4) m.setPowered(std.mem.readInt(u32, p[0..4], .little) & mgmt.setting_powered != 0),
            .discovering => if (p.len >= 2) {
                m.discovering = p[1] != 0;
                // It stops by itself after a while: again, while asked.
                if (!m.discovering) if (m.scan_until) |until| if (now < until) m.discover();
            },
            .device_found => m.foundDevice(p),
            .device_connected => if (mgmt.addressOf(p)) |a| {
                if (m.store.find(a) != null) log("dazzle: bluetooth: {f}: connected\n", .{m.label(a)});
                m.connected(a, true);
            },
            .device_disconnected => if (mgmt.addressOf(p)) |a| {
                if (m.store.find(a) != null) log("dazzle: bluetooth: {f}: disconnected ({s})\n", .{ m.label(a), if (p.len >= 8) mgmt.disconnectReason(p[7]) else "no reason given" });
                m.connected(a, false);
            },
            .connect_failed => if (mgmt.addressOf(p)) |a| {
                // (Its status is most often just that: not said twice.)
                if (p.len >= 8 and p[7] != mgmt.status_connect_failed)
                    log(sys.log_warning ++ "dazzle: bluetooth: {f}: could not connect ({s})\n", .{ m.label(a), mgmt.statusText(p[7]) })
                else
                    log(sys.log_warning ++ "dazzle: bluetooth: {f}: could not connect\n", .{m.label(a)});
            },
            .user_confirm_request => if (mgmt.addressOf(p)) |a| {
                // A keyboard or mouse has nothing to show: just pair (the
                // one being paired, or one connected unpaired that asks
                // to be, and no other: nothing nearby pairs with Dazzle
                // by itself).
                m.send(if (m.pairingWith(a) or m.connectedUnpaired(a)) .user_confirm_reply else .user_confirm_negative_reply, &mgmt.addressParams(a));
            },
            .user_passkey_request => if (mgmt.addressOf(p)) |a| m.send(.user_passkey_negative_reply, &mgmt.addressParams(a)),
            .passkey_notify => if (mgmt.addressOf(p)) |a| if (p.len >= 12 and a.eql(m.pairing.address)) {
                m.pairing.state = .typing;
                m.pairing.passkey = std.mem.readInt(u32, p[7..11], .little);
                m.pairing.typed = p[11];
                m.pairing.digits = 6;
            },
            .pin_code_request => if (mgmt.addressOf(p)) |a| m.pinCode(a, p.len >= 8 and p[7] != 0),
            // (Pairing's answer, which follows, says whether it failed.)
            .auth_failed => if (mgmt.addressOf(p)) |a| {
                log(sys.log_warning ++ "dazzle: bluetooth: {f}: authentication failed ({s})\n", .{ m.label(a), if (p.len >= 8) mgmt.statusText(p[7]) else "failed" });
            },
            .new_link_key => if (p.len >= 1 + 25) if (mgmt.addressOf(p[1..])) |a| {
                const k = m.keep(a) orelse return;
                k.link_key = .{ .kind = p[8], .value = p[9..25].*, .pin_len = p[25] };
                m.dirty = true;
            },
            .new_long_term_key => if (p.len >= 1 + 36) if (mgmt.addressOf(p[1..])) |a| {
                const k = m.keep(a) orelse return;
                const l: Ltk = .{ .kind = p[8], .central = p[9], .size = p[10], .ediv = std.mem.readInt(u16, p[11..13], .little), .rand = p[13..21].*, .value = p[21..37].* };
                k.ltk[@min(l.central, 1)] = l;
                m.dirty = true;
            },
            .new_irk => if (p.len >= 1 + 6 + 23) if (mgmt.addressOf(p[7..])) |identity| {
                // Known now by its identity, not the random address it paired from.
                const rpa = Address.fromWire(p[1..7], .le_random);
                if (m.store.find(rpa)) |k| k.device.address = identity;
                if (m.pairing.address.eql(rpa)) m.pairing.address = identity;
                for (&m.children) |*c| if (c.*) |*ch| if (ch.address.eql(rpa)) {
                    ch.address = identity;
                };
                const k = m.keep(identity) orelse return;
                k.irk = p[14..30].*;
                m.dirty = true;
            },
            .device_unpaired => if (mgmt.addressOf(p)) |a| m.drop(a),
            else => {},
        }
    }

    /// The device at `a`, to be kept: one paired before, or being paired.
    fn keep(m: *Manager, a: Address) ?*Known {
        if (m.store.find(a)) |k| return k;
        if (!a.eql(m.pairing.address) or m.pairing.state == .none) return null;
        const k = m.store.add(a);
        if (m.foundAt(a)) |f| {
            k.device.kind = f.kind;
            k.device.setName(f.name());
        }
        return k;
    }

    fn answered(m: *Manager, ans: mgmt.Answer, index: u16) void {
        switch (ans.op) {
            .read_index_list => if (ans.status == 0 and ans.params.len >= 4 and m.index == null) {
                if (std.mem.readInt(u16, ans.params[0..2], .little) > 0) m.setUp(std.mem.readInt(u16, ans.params[2..4], .little));
            },
            .read_info => if (ans.status == 0 and ans.params.len >= 6 and index == m.index) {
                m.local = Address.fromWire(ans.params[0..6], .le_public);
            },
            .set_powered => if (ans.status == 0 and ans.params.len >= 4) {
                m.setPowered(std.mem.readInt(u32, ans.params[0..4], .little) & mgmt.setting_powered != 0);
            },
            .pair_device => {
                if (m.pairing.state != .pairing and m.pairing.state != .typing) return;
                // 0x13: already paired.
                if (ans.status == 0 or ans.status == 0x13) {
                    log("dazzle: bluetooth: {f}: paired\n", .{m.label(m.pairing.address)});
                    m.paired(m.pairing.address);
                } else if (!m.pairing_retried and (ans.status == mgmt.status_failed or ans.status == mgmt.status_connect_failed or ans.status == mgmt.status_auth_failed)) {
                    log(sys.log_warning ++ "dazzle: bluetooth: {f}: could not pair ({s}), trying again\n", .{ m.label(m.pairing.address), mgmt.statusText(ans.status) });
                    m.pairing_retried = true;
                    m.pairing.state = .pairing;
                    m.sendPair(m.pairing.address);
                } else {
                    log(sys.log_error ++ "dazzle: bluetooth: {f}: could not pair ({s})\n", .{ m.label(m.pairing.address), mgmt.statusText(ans.status) });
                    m.pairing.state = .failed;
                    if (m.pairing_new) if (m.store.find(m.pairing.address)) |_| m.forgetKept(m.pairing.address);
                }
            },
            .start_discovery => if (ans.status != 0) {
                m.discovering = false;
            },
            else => {},
        }
    }

    fn setPowered(m: *Manager, on: bool) void {
        if (on == m.powered) return;
        m.powered = on;
        if (on) {
            m.becamePowered();
        } else {
            m.discovering = false;
            for (&m.listeners) |*l| if (l.*) |fd| {
                sys.close(fd);
                l.* = null;
            };
        }
    }

    fn foundDevice(m: *Manager, p: []const u8) void {
        if (p.len < 14) return;
        const a = mgmt.addressOf(p) orelse return;
        const rssi: i8 = @bitCast(p[7]);
        const flags = std.mem.readInt(u32, p[8..12], .little);
        const len = std.mem.readInt(u16, p[12..14], .little);
        const eir = mgmt.Eir.parse(p[14..][0..@min(len, p.len - 14)]);
        // The kernel asks whether to ask for its name.
        if (flags & 1 != 0) {
            var c: [8]u8 = undefined;
            c[0..7].* = mgmt.addressParams(a);
            c[7] = @intFromBool(eir.name.len > 0);
            m.send(.confirm_name, &c);
        }
        if (m.store.find(a)) |k| {
            k.device.rssi = rssi;
            return;
        }
        const kind = eir.kind();
        const d = m.foundAt(a) orelse blk: {
            // Only what could be paired with is kept: beacons, phones and
            // televisions (some with a new address every few minutes)
            // would leave no room for it.
            if (kind == .other) return;
            if (m.found_len < m.found.len) {
                m.found_len += 1;
                m.found[m.found_len - 1] = .{ .address = a };
                break :blk &m.found[m.found_len - 1];
            }
            // Full: the weakest makes way, for a stronger one.
            var weakest = &m.found[0];
            for (m.found[1..]) |*f| if (f.rssi < weakest.rssi) {
                weakest = f;
            };
            if (weakest.rssi >= rssi) return;
            weakest.* = .{ .address = a };
            break :blk weakest;
        };
        d.rssi = rssi;
        if (eir.name.len > 0 and (eir.complete_name or d.name_len == 0)) d.setName(eir.name);
        if (kind != .other) d.kind = kind;
    }

    /// A device, for the log: its address and name, as known.
    fn label(m: *Manager, a: Address) Label {
        const name = if (m.store.find(a)) |k| k.device.name() else if (m.foundAt(a)) |d| d.name() else if (a.eql(m.pairing.address)) m.pairing.name() else "";
        return .{ .address = a, .name = name };
    }

    const Label = struct {
        address: Address,
        name: []const u8,

        pub fn format(l: Label, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.print("{f}", .{l.address});
            if (l.name.len > 0) try w.print(" \"{s}\"", .{l.name});
        }
    };

    fn foundAt(m: *Manager, a: Address) ?*proto.Device {
        for (m.found[0..m.found_len]) |*d| if (d.address.eql(a)) return d;
        return null;
    }

    fn connected(m: *Manager, a: Address, on: bool) void {
        const k = m.store.find(a) orelse return;
        k.device.connected = on;
        // An LE device about again: its reports passed on, once paired.
        if (on and a.isLe() and m.childOf(a) == null and !(a.eql(m.pairing.address) and m.pairing.state == .pairing)) m.spawn(k);
        // Headphones or a speaker, turned on: played to.
        if (on and k.device.kind == .audio and m.childOf(a) == null and !(a.eql(m.pairing.address) and m.pairing.state == .pairing)) m.spawn(k);
    }

    /// Whether `a` is being paired (as Settings asked): only then is
    /// pairing with it agreed to.
    fn pairingWith(m: *const Manager, a: Address) bool {
        return a.eql(m.pairing.address) and (m.pairing.state == .pairing or m.pairing.state == .typing);
    }

    /// Whether `a` was connected without pairing (a MIDI instrument),
    /// so it may ask to be paired.
    fn connectedUnpaired(m: *Manager, a: Address) bool {
        const k = m.store.find(a) orelse return false;
        return a.isLe() and k.device.kind == .midi and k.ltk[0] == null and k.ltk[1] == null;
    }

    fn pinCode(m: *Manager, a: Address, secure: bool) void {
        if (!m.pairingWith(a)) {
            m.send(.pin_code_negative_reply, &mgmt.addressParams(a));
            return;
        }
        // An old keyboard: a PIN, chosen here, to type on it.
        const digits: u8 = if (secure) 16 else 6;
        var random: [16]u8 = undefined;
        _ = linux.getrandom(&random, random.len, 0);
        var p: [24]u8 = @splat(0);
        p[0..7].* = mgmt.addressParams(a);
        p[7] = digits;
        var value: u64 = 0;
        for (p[8..][0..digits], random[0..digits]) |*c, r| {
            c.* = '0' + r % 10;
            if (digits == 6) value = value * 10 + r % 10;
        }
        m.send(.pin_code_reply, &p);
        m.pairing.state = .typing;
        m.pairing.passkey = @intCast(value);
        m.pairing.digits = digits;
        m.pairing.typed = 0;
    }

    fn pair(m: *Manager, a: Address, now: u64) void {
        if (m.pairing.state == .pairing or m.pairing.state == .typing) return;
        m.stopDiscovering();
        m.pairing_new = m.store.find(a) == null;
        m.pairing = .{ .address = a, .state = .pairing };
        if (m.foundAt(a) orelse if (m.store.find(a)) |k| &k.device else null) |d| {
            m.pairing.setName(d.name());
            m.pairing.kind = d.kind;
        }
        m.pairing_since = now;
        m.pairing_retried = false;
        // A MIDI instrument need not be paired (some will not be, once
        // paired with something else): connected, and paired only if it
        // asks.
        if (a.isLe() and m.pairing.kind == .midi) {
            log("dazzle: bluetooth: {f}: connecting, unpaired\n", .{m.label(a)});
            m.paired(a);
            return;
        }
        log("dazzle: bluetooth: {f}: pairing\n", .{m.label(a)});
        m.sendPair(a);
    }

    fn sendPair(m: *Manager, a: Address) void {
        var p: [8]u8 = undefined;
        p[0..7].* = mgmt.addressParams(a);
        p[7] = mgmt.io_keyboard_display;
        m.send(.pair_device, &p);
    }

    /// Paired: kept, allowed to connect again, and set up.
    fn paired(m: *Manager, a: Address) void {
        const k = m.store.add(a);
        if (m.foundAt(a)) |f| {
            if (k.device.name_len == 0) k.device.setName(f.name());
            if (k.device.kind == .other) k.device.kind = f.kind;
        }
        m.dirty = true;
        m.pairing.state = .connecting;
        m.allow(a);
        m.spawn(k);
    }

    fn cancel(m: *Manager) void {
        switch (m.pairing.state) {
            .pairing, .typing => {
                m.send(.cancel_pair_device, &mgmt.addressParams(m.pairing.address));
                if (m.pairing_new) if (m.store.find(m.pairing.address)) |_| m.forgetKept(m.pairing.address);
            },
            else => {},
        }
        m.pairing = .{};
    }

    fn forget(m: *Manager, a: Address) void {
        var p: [8]u8 = undefined;
        p[0..7].* = mgmt.addressParams(a);
        p[7] = 1; // and disconnect it
        m.send(.unpair_device, &p);
        m.send(.remove_device, &mgmt.addressParams(a));
        m.drop(a);
    }

    fn drop(m: *Manager, a: Address) void {
        if (m.childOf(a)) |c| c.child.signal(.TERM);
        m.forgetKept(a);
    }

    fn forgetKept(m: *Manager, a: Address) void {
        for (m.store.slice(), 0..) |*k, i| if (k.device.address.eql(a)) {
            m.store.remove(i);
            m.dirty = true;
            return;
        };
    }

    fn childOf(m: *Manager, a: Address) ?*Child {
        for (&m.children) |*c| if (c.*) |*ch| if (ch.address.eql(a)) return ch;
        return null;
    }

    /// A process to set `k` up (see bthid.zig), saying how it goes on a pipe.
    fn spawn(m: *Manager, k: *Known) void {
        if (builtin.is_test) return;
        if (m.childOf(k.device.address) != null) return;
        const slot = for (&m.children) |*c| {
            if (c.* == null) break c;
        } else return;
        var fds: [2]linux.fd_t = undefined;
        if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true })) != .SUCCESS) return;
        const a = k.device.address;
        var name_buf: [proto.max_name]u8 = undefined;
        const name = name_buf[0..k.device.name_len];
        @memcpy(name, k.device.name());
        const hid = k.hid;
        const kind = k.device.kind;
        const child = (sys.Child.start() catch {
            sys.close(fds[0]);
            sys.close(fds[1]);
            return;
        }) orelse {
            // Nothing of the manager's but its pipe (and the kernel log,
            // which it prints to).
            var fd: linux.fd_t = 3;
            while (fd < 256) : (fd += 1) if (fd != fds[1] and fd != sys.kmsgFd()) {
                _ = linux.close(fd);
            };
            if (kind == .audio and !a.isLe()) bta2dp.run(a, name, m.local, fds[1]);
            if (a.isLe()) bthid.runLe(a, name, m.local, kind == .midi, fds[1]);
            // A classic device paired before connects by itself; just paired, it is set up.
            if (hid) |*h| {
                bthid.connectClassic(a, h, name) catch linux.exit(1);
                _ = linux.write(fds[1], "ready\n", 6);
                linux.exit(0);
            }
            bthid.runClassicSetup(a, name, fds[1]);
        };
        sys.close(fds[1]);
        slot.* = .{ .child = child, .address = a, .out = fds[0] };
    }

    /// What a child has said: its device's HID record, that it is set up,
    /// and its battery (and whether it is charging).
    fn heard(m: *Manager, c: *Child) void {
        const fd = c.out orelse return;
        while (true) {
            const rc = linux.read(fd, c.said[c.said_len..].ptr, c.said.len - c.said_len);
            if (linux.errno(rc) != .SUCCESS) break;
            if (rc == 0) {
                sys.close(fd);
                c.out = null;
                break;
            }
            c.said_len += rc;
        }
        while (std.mem.indexOfScalar(u8, c.said[0..c.said_len], '\n')) |end| {
            const line = c.said[0..end];
            if (std.mem.startsWith(u8, line, "hid ")) {
                if (m.store.find(c.address)) |k| if (bthid.HidInfo.parse(line[4..])) |h| {
                    k.hid = h;
                    m.dirty = true;
                };
            } else if (std.mem.startsWith(u8, line, "battery ")) {
                if (std.fmt.parseInt(u8, line[8..], 10)) |pct| {
                    c.battery = @min(pct, 100);
                } else |_| {}
            } else if (std.mem.startsWith(u8, line, "power ")) {
                if (proto.Power.parse(line[6..])) |p| c.power = p;
            } else if (std.mem.eql(u8, line, "ready")) {
                if (c.address.eql(m.pairing.address) and m.pairing.state == .connecting) m.pairing.state = .done;
                if (m.store.find(c.address)) |k| k.device.connected = true;
            }
            std.mem.copyForwards(u8, c.said[0 .. c.said_len - end - 1], c.said[end + 1 .. c.said_len]);
            c.said_len -= end + 1;
        }
        if (c.said_len == c.said.len) c.said_len = 0;
    }

    /// A uevent from the kernel: a device's power supply's (its battery)
    /// is kept, or dropped as it goes.
    fn uevent(m: *Manager, msg: []const u8, address: *const fn (KernelBattery.Connection) ?Address) void {
        var u = KernelBattery.parse(msg) orelse return;
        u.battery.conn = KernelBattery.connection(u.battery.path()) orelse return;
        for (&m.kernel_batteries) |*slot| if (slot.*) |b| if (std.meta.eql(b.conn, u.battery.conn)) {
            if (u.removed) {
                slot.* = null;
            } else {
                u.battery.address = b.address;
                slot.* = u.battery;
                // (Not ready as it was added, it may say nothing.)
                if (!builtin.is_test) slot.*.?.readAgain();
            }
            return;
        };
        if (u.removed) return;
        u.battery.address = address(u.battery.conn) orelse {
            print(sys.log_warning ++ "dazzle: bluetooth: a battery on no connection there is ({s})\n", .{u.battery.path()});
            return;
        };
        for (&m.kernel_batteries) |*slot| if (slot.* == null) {
            slot.* = u.battery;
            if (!builtin.is_test) slot.*.?.readAgain();
            if (!builtin.is_test) print("dazzle: bluetooth: {f}: its battery, from its driver\n", .{u.battery.address});
            return;
        };
    }

    /// Lets go of the children whose device has gone: each is asked
    /// through its own handle, so no number is matched against anything.
    fn reap(m: *Manager) void {
        for (&m.children) |*c| if (c.*) |*ch| if (ch.child.ended()) {
            _ = ch.child.wait();
            ch.child.release();
            m.heard(ch);
            if (ch.out) |fd| sys.close(fd);
            if (ch.address.eql(m.pairing.address) and m.pairing.state == .connecting) {
                m.pairing.state = .failed;
                // Connected unpaired, and not even that: not kept.
                if (m.pairing_new) if (m.store.find(ch.address)) |k| if (k.link_key == null and k.ltk[0] == null and k.ltk[1] == null) m.forgetKept(ch.address);
            }
            if (m.store.find(ch.address)) |k| if (ch.address.isLe() or k.device.kind == .audio) {
                k.device.connected = false;
            };
            c.* = null;
        };
    }

    /// A classic device's channels, as it opens them: the control channel
    /// waits for the interrupt channel, then both go to the kernel.
    fn acceptChannels(m: *Manager, now: u64) void {
        if (m.listeners[0]) |l| while (bthid.acceptL2cap(l)) |ch| {
            const slot = for (&m.waiting) |*w| {
                if (w.* == null) break w;
            } else {
                sys.close(ch.fd);
                continue;
            };
            slot.* = .{ .from = ch.from, .fd = ch.fd, .since = now };
        };
        if (m.listeners[1]) |l| while (bthid.acceptL2cap(l)) |ch| {
            defer sys.close(ch.fd);
            for (&m.waiting) |*w| if (w.*) |ctrl| if (ctrl.from.eql(ch.from)) {
                defer {
                    sys.close(ctrl.fd);
                    w.* = null;
                }
                const k = m.store.find(ch.from) orelse break;
                const h = &(k.hid orelse break);
                bthid.addHidp(ctrl.fd, ch.fd, h, k.device.name()) catch |err| {
                    print(sys.log_warning ++ "dazzle: bluetooth: {f}: cannot connect it ({s})\n", .{ ch.from, @errorName(err) });
                    break;
                };
                k.device.connected = true;
                break;
            };
        };
        for (&m.waiting) |*w| if (w.*) |ctrl| if (now - ctrl.since > 10 * std.time.ns_per_s) {
            sys.close(ctrl.fd);
            w.* = null;
        };
    }

    /// Whether a program follows the report: its batteries are read again
    /// only then (at once, as one starts to).
    fn follow(m: *Manager, followed: bool) void {
        if (followed and !m.followed) m.batteries_read_at = 0;
        m.followed = followed;
    }

    fn tick(m: *Manager, now: u64) void {
        if (m.followed and now >= m.batteries_read_at) {
            m.batteries_read_at = now + KernelBattery.read_every_ns;
            for (&m.kernel_batteries) |*slot| if (slot.*) |*b| b.readAgain();
        }
        if (m.scan_until) |until| if (now >= until) {
            m.scan_until = null;
            m.stopDiscovering();
        };
        if ((m.pairing.state == .pairing or m.pairing.state == .typing) and now - m.pairing_since > pair_ns) {
            log(sys.log_error ++ "dazzle: bluetooth: {f}: could not pair (timed out)\n", .{m.label(m.pairing.address)});
            const p = m.pairing;
            m.cancel();
            m.pairing = p;
            m.pairing.state = .failed;
        }
        // A failure is said for a few seconds, then forgotten.
        if (m.pairing.state == .failed) {
            const since = m.failed_since orelse now;
            m.failed_since = since;
            if (now - since >= failed_ns) m.pairing = .{};
        }
        if (m.pairing.state != .failed) m.failed_since = null;
        if (m.dirty) m.dirty = !save(&m.store);
    }

    fn request(m: *Manager, req: proto.Request, now: u64) void {
        switch (req) {
            .status => {},
            .power => |on| {
                m.store.powered = on;
                m.dirty = true;
                if (!on) {
                    m.scan_until = null;
                    m.cancel();
                }
                m.sendFlag(.set_powered, on);
            },
            .scan => |on| if (on) {
                m.scan_until = now + scan_ns;
                m.found_len = 0;
                m.discover();
            } else {
                m.scan_until = null;
                m.stopDiscovering();
            },
            .pair => |a| m.pair(a, now),
            .forget => |a| m.forget(a),
            .cancel => m.cancel(),
        }
    }

    pub fn report(m: *Manager) proto.Report {
        var r: proto.Report = .{
            .available = m.index != null,
            .powered = m.powered,
            .scanning = m.scan_until != null,
            .pairing = m.pairing,
        };
        for (m.store.slice()) |*k| {
            if (r.len == r.devices.len) break;
            r.devices[r.len] = k.device;
            r.devices[r.len].paired = true;
            if (m.childOf(k.device.address)) |c| {
                r.battery[r.len] = c.battery;
                r.power[r.len] = c.power;
            }
            if (r.battery[r.len] == null and k.device.connected) for (m.kernel_batteries) |kb| if (kb) |b| if (b.address.eql(k.device.address)) {
                r.battery[r.len] = b.battery;
                r.power[r.len] = b.power;
            };
            r.len += 1;
        }
        // Those found, strongest first (only while scanning).
        if (r.scanning) {
            const first = r.len;
            for (m.found[0..m.found_len]) |d| {
                if (d.kind == .other or m.store.find(d.address) != null or r.len == r.devices.len) continue;
                r.devices[r.len] = d;
                r.len += 1;
            }
            std.mem.sort(proto.Device, r.devices[first..r.len], {}, struct {
                fn stronger(_: void, x: proto.Device, y: proto.Device) bool {
                    return x.rssi > y.rssi;
                }
            }.stronger);
        }
        return r;
    }
};

fn run() !void {
    var sock = try mgmt.Socket.open();
    defer sock.close();
    var server: sys.ipc.Server = try .listen(std.heap.page_allocator, proto.socket_path, proto.service, 0o600);
    defer server.deinit();
    const m = try std.heap.page_allocator.create(Manager);
    m.* = .{ .sock = sock, .store = load() };
    m.sock.send(.read_index_list, mgmt.no_index, &.{});
    // The kernel's uevents, for controllers' batteries.
    const uevents = openUevents();
    var last: std.ArrayList(u8) = .empty;
    var told: [sys.ipc.Server.max_clients]?u32 = @splat(null);
    while (true) {
        var fds: [2 + 2 + max_known + sys.ipc.Server.max_clients]linux.pollfd = undefined;
        var n: usize = 0;
        fds[n] = .{ .fd = m.sock.fd, .events = linux.POLL.IN, .revents = 0 };
        n += 1;
        fds[n] = .{ .fd = uevents orelse -1, .events = linux.POLL.IN, .revents = 0 };
        n += 1;
        for (m.listeners) |l| {
            fds[n] = .{ .fd = l orelse -1, .events = linux.POLL.IN, .revents = 0 };
            n += 1;
        }
        for (m.children) |c| {
            fds[n] = .{ .fd = if (c) |ch| ch.out orelse -1 else -1, .events = linux.POLL.IN, .revents = 0 };
            n += 1;
        }
        const n_server = server.pollFds(fds[n..]);
        _ = linux.poll(&fds, n + n_server, 1000);
        const now = sys.nowNs();

        while (m.sock.next()) |msg| m.handle(msg, now);
        if (uevents) |fd| while (true) {
            var buf: [4096]u8 = undefined;
            const rc = linux.recvfrom(fd, &buf, buf.len, linux.MSG.DONTWAIT, null, null);
            if (linux.errno(rc) != .SUCCESS) break;
            m.uevent(buf[0..rc], connectionAddress);
        };
        m.acceptChannels(now);
        for (&m.children) |*c| if (c.*) |*ch| m.heard(ch);
        m.reap();
        server.ready(fds[n..][0..n_server]);
        while (server.next()) |call| {
            if (!proto.isAllowedProgram(call.peer.program())) {
                print(sys.log_warning ++ "dazzle: bluetooth: refused {s} (pid {d})\n", .{ call.peer.program(), call.peer.pid });
                server.fail(call, "denied", "");
                continue;
            }
            var scratch: [64]u8 = undefined;
            var fba: std.heap.FixedBufferAllocator = .init(&scratch);
            const req = request(call.frame, fba.allocator()) orelse {
                server.fail(call, "bad_arguments", call.frame.name);
                continue;
            };
            m.request(req, now);
            server.reply(call, m.report());
        }
        m.follow(following(&server));
        m.tick(now);
        publish(&server, m.report(), &last, &told);
    }
}

/// The address of a connection (an adapter's, by its handle), from the
/// kernel's list of them.
fn connectionAddress(c: KernelBattery.Connection) ?Address {
    const rc = linux.socket(mgmt.af_bluetooth, linux.SOCK.RAW | linux.SOCK.CLOEXEC, mgmt.btproto_hci);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: linux.fd_t = @intCast(rc);
    defer sys.close(fd);
    // struct hci_conn_list_req, with room for 16 struct hci_conn_info.
    const Info = extern struct { handle: u16, bdaddr: [6]u8, type: u8, out: u8, state: u16, link_mode: u32 };
    const Req = extern struct { dev_id: u16, conn_num: u16, info: [16]Info };
    var req: Req = .{ .dev_id = c.adapter, .conn_num = 16, .info = undefined };
    const hcigetconnlist = linux.IOCTL.IOR('H', 212, c_int);
    if (linux.errno(linux.ioctl(fd, hcigetconnlist, @intFromPtr(&req))) != .SUCCESS) return null;
    for (req.info[0..@min(req.conn_num, req.info.len)]) |info| if (info.handle == c.handle) return Address.fromWire(&info.bdaddr, .bredr);
    return null;
}

/// A socket the kernel's uevents come on; null if it cannot be had.
fn openUevents() ?linux.fd_t {
    const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, linux.NETLINK.KOBJECT_UEVENT);
    if (linux.errno(rc) != .SUCCESS) {
        print(sys.log_warning ++ "dazzle: bluetooth: cannot hear the kernel's uevents ({s})\n", .{@tagName(linux.errno(rc))});
        return null;
    }
    const fd: linux.fd_t = @intCast(rc);
    var addr: linux.sockaddr.nl = .{ .pid = 0, .groups = 1 };
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.nl))) != .SUCCESS) {
        print(sys.log_warning ++ "dazzle: bluetooth: cannot hear the kernel's uevents (controllers' batteries)\n", .{});
        sys.close(fd);
        return null;
    }
    return fd;
}

/// The request a call makes, if it is one.
fn request(frame: sys.ipc.Frame, arena: std.mem.Allocator) ?proto.Request {
    const tag = std.meta.stringToEnum(std.meta.Tag(proto.Request), frame.name) orelse return null;
    return switch (tag) {
        inline else => |t| @unionInit(proto.Request, @tagName(t), frame.as(@FieldType(proto.Request, @tagName(t)), arena) catch return null),
    };
}

/// Sends the programs answered that are subscribed `r` if it changed, and
/// new ones it as it is.
/// Whether a program allowed to is subscribed to the report.
fn following(server: *const sys.ipc.Server) bool {
    for (0..sys.ipc.Server.max_clients) |i| {
        if (!server.subscribed(i, "status")) continue;
        const peer = server.peer(i) orelse continue;
        if (proto.isAllowedProgram(peer.program())) return true;
    }
    return false;
}

fn publish(server: *sys.ipc.Server, r: proto.Report, last: *std.ArrayList(u8), told: []?u32) void {
    const gpa = std.heap.page_allocator;
    var now: std.ArrayList(u8) = .empty;
    defer now.deinit(gpa);
    sys.ipc.encode(&now, gpa, r) catch return;
    const changed = !std.mem.eql(u8, now.items, last.items);
    if (changed) {
        last.clearRetainingCapacity();
        last.appendSlice(gpa, now.items) catch {};
    }
    for (told, 0..) |*t, i| {
        if (!server.subscribed(i, "status")) continue;
        const peer = server.peer(i) orelse continue;
        if (!proto.isAllowedProgram(peer.program())) continue;
        if (!changed and t.* == server.serial(i)) continue;
        server.eventTo(i, "status", r);
        t.* = server.serial(i);
    }
}

const testing = std.testing;

test "the paired devices and their keys are kept, and read back" {
    var s: Store = .{ .powered = false };
    const kb = s.add(Address.parse("00:11:22:33:44:55", .bredr).?);
    kb.device.kind = .keyboard;
    kb.device.setName("Old Keyboard");
    kb.link_key = .{ .kind = 4, .value = @splat(0xab), .pin_len = 0 };
    kb.hid = .{ .vendor = 0x046d };
    kb.hid.?.descriptor_buf[0] = 0x05;
    kb.hid.?.descriptor_len = 1;
    const mouse = s.add(Address.parse("C0:FF:EE:00:00:01", .le_random).?);
    mouse.device.kind = .mouse;
    mouse.device.setName("Mouse");
    mouse.ltk[0] = .{ .kind = 1, .central = 0, .size = 16, .ediv = 0, .rand = @splat(0), .value = @splat(0x11) };
    mouse.irk = @splat(0x22);

    var buf: [8192]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try s.write(&w);
    var back = Store.parse(w.buffered());
    try testing.expect(!back.powered);
    try testing.expectEqual(@as(usize, 2), back.len);
    const k = back.find(Address.parse("00:11:22:33:44:55", .bredr).?).?;
    try testing.expectEqualStrings("Old Keyboard", k.device.name());
    try testing.expectEqual(proto.DeviceKind.keyboard, k.device.kind);
    try testing.expectEqual(@as(u8, 0xab), k.link_key.?.value[15]);
    try testing.expectEqual(@as(u16, 0x046d), k.hid.?.vendor);
    try testing.expectEqualSlices(u8, &.{0x05}, k.hid.?.descriptor());
    const m = back.find(Address.parse("C0:FF:EE:00:00:01", .le_random).?).?;
    try testing.expectEqual(@as(u8, 16), m.ltk[0].?.size);
    try testing.expectEqual(@as(u8, 0x22), m.irk.?[0]);
    try testing.expect(m.link_key == null);
    // Nothing kept: on, with nothing paired.
    const empty = Store.parse("");
    try testing.expect(empty.powered);
    try testing.expectEqual(@as(usize, 0), empty.len);
}

test "no more devices are kept than there is room for: the oldest goes" {
    var s: Store = .{};
    for (0..max_known + 1) |i| _ = s.add(.{ .bytes = .{ 0, 0, 0, 0, 0, @intCast(i) } });
    try testing.expectEqual(@as(usize, max_known), s.len);
    try testing.expect(s.find(.{ .bytes = .{ 0, 0, 0, 0, 0, 0 } }) == null);
    try testing.expect(s.find(.{ .bytes = .{ 0, 0, 0, 0, 0, max_known } }) != null);
}

test "a controller's battery, as its kernel driver says" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    m.store.add(Address.parse("E4:17:D8:01:02:03", .bredr).?).device.connected = true;
    try testing.expect(m.report().battery[0] == null);
    // Its connection, 11 (whatever address its name and HID device say).
    const connections = struct {
        fn f(c: KernelBattery.Connection) ?Address {
            return if (c.adapter == 0 and c.handle == 11) Address.parse("E4:17:D8:01:02:03", .bredr) else null;
        }
    }.f;
    const path = "/devices/platform/soc/serial0-0/bluetooth/hci0/hci0:11/0005:057E:2009.0005/power_supply/nintendo_switch_controller_battery_0005:057E:2009.0005";
    m.uevent("add@" ++ path ++ "\x00ACTION=add\x00DEVPATH=" ++ path ++ "\x00SUBSYSTEM=power_supply\x00POWER_SUPPLY_STATUS=Charging\x00POWER_SUPPLY_CAPACITY_LEVEL=High\x00", connections);
    try testing.expectEqual(@as(?u8, 85), m.report().battery[0]);
    try testing.expectEqual(proto.Power.charging, m.report().power[0]);
    // A percent, where the driver gives one.
    m.uevent("change@" ++ path ++ "\x00ACTION=change\x00DEVPATH=" ++ path ++ "\x00SUBSYSTEM=power_supply\x00POWER_SUPPLY_CAPACITY=40\x00POWER_SUPPLY_STATUS=Discharging\x00", connections);
    try testing.expectEqual(@as(?u8, 40), m.report().battery[0]);
    try testing.expectEqual(proto.Power.discharging, m.report().power[0]);
    // Others' uevents are not batteries; it goes when its supply does
    // (its connection gone already).
    m.uevent("add@/x\x00ACTION=add\x00SUBSYSTEM=input\x00", connections);
    const gone = struct {
        fn f(_: KernelBattery.Connection) ?Address {
            return null;
        }
    }.f;
    m.uevent("remove@" ++ path ++ "\x00ACTION=remove\x00DEVPATH=" ++ path ++ "\x00SUBSYSTEM=power_supply\x00", gone);
    try testing.expect(m.report().battery[0] == null);
}

test "a failed pairing is said for a few seconds, then forgotten" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    m.pairing = .{ .address = Address.parse("00:00:00:00:00:01", .le_public).?, .state = .failed };
    m.tick(10 * std.time.ns_per_s);
    try testing.expectEqual(.failed, m.pairing.state);
    m.tick(14 * std.time.ns_per_s);
    try testing.expectEqual(.failed, m.pairing.state);
    m.tick(15 * std.time.ns_per_s);
    try testing.expectEqual(.none, m.pairing.state);
}

test "a MIDI instrument is connected unpaired, and kept" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    const a = Address.parse("85:CF:3E:54:C8:3F", .le_public).?;
    m.found[0] = .{ .address = a, .kind = .midi };
    m.found[0].setName("SMK25V2");
    m.found_len = 1;
    m.pair(a, 0);
    try testing.expectEqual(.connecting, m.pairing.state);
    const k = m.store.find(a).?;
    try testing.expectEqual(proto.DeviceKind.midi, k.device.kind);
    try testing.expectEqualStrings("SMK25V2", k.device.name());
}

test "a MIDI instrument connected unpaired may ask to be paired, and nothing else" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    const midi = Address.parse("85:CF:3E:54:C8:3F", .le_public).?;
    const other = Address.parse("00:00:00:00:00:01", .le_public).?;
    try testing.expect(!m.connectedUnpaired(midi));
    m.store.add(midi).device.kind = .midi;
    m.store.add(other).device.kind = .keyboard;
    try testing.expect(m.connectedUnpaired(midi));
    try testing.expect(!m.connectedUnpaired(other));
    m.store.find(midi).?.ltk[0] = .{ .kind = 0, .central = 0, .size = 16, .ediv = 0, .rand = @splat(0), .value = @splat(0) };
    try testing.expect(!m.connectedUnpaired(midi));
}

test "pairing is tried again once, failing as first tries do" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    const a = Address.parse("00:00:00:00:00:01", .bredr).?;
    m.pair(a, 0);
    const failed: mgmt.Answer = .{ .op = .pair_device, .status = mgmt.status_auth_failed, .params = &.{} };
    m.answered(failed, 0);
    try testing.expectEqual(.pairing, m.pairing.state);
    m.answered(failed, 0);
    try testing.expectEqual(.failed, m.pairing.state);
    // Something else wrong: not tried again.
    m.pair(a, 0);
    m.answered(.{ .op = .pair_device, .status = 0x0e, .params = &.{} }, 0);
    try testing.expectEqual(.failed, m.pairing.state);
}

test "a pairing that takes too long fails, and says so in its row" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    const a = Address.parse("00:00:00:00:00:01", .bredr).?;
    m.pair(a, 0);
    m.pairing.setName("JBL Go");
    m.tick(pair_ns + 1);
    try testing.expectEqual(.failed, m.pairing.state);
    try testing.expectEqualStrings("JBL Go", m.pairing.name());
}

test "devices are logged by address and name, and statuses in words" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    const a = Address.parse("9C:51:87:83:9D:EB", .bredr).?;
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("9C:51:87:83:9D:EB", try std.fmt.bufPrint(&buf, "{f}", .{m.label(a)}));
    m.store.add(a).device.setName("JBL Go 5");
    try testing.expectEqualStrings("9C:51:87:83:9D:EB \"JBL Go 5\"", try std.fmt.bufPrint(&buf, "{f}", .{m.label(a)}));
    try testing.expectEqualStrings("authentication failed", mgmt.statusText(mgmt.status_auth_failed));
    try testing.expectEqualStrings("unknown status", mgmt.statusText(0x80));
    try testing.expectEqualStrings("by the device", mgmt.disconnectReason(3));
}

test "pairing keeps the name of the device found" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    const a = Address.parse("00:00:00:00:00:01", .le_public).?;
    m.found[0] = .{ .address = a, .kind = .midi };
    m.found[0].setName("SMK25V2");
    m.found_len = 1;
    m.pair(a, 0);
    // Found no more (scanning stopped), it is still named.
    m.found_len = 0;
    try testing.expectEqualStrings("SMK25V2", m.pairing.name());
    try testing.expectEqual(.midi, m.pairing.kind);
}

test "pairing is agreed to only with the device being paired, while it is" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    const a = Address.parse("00:00:00:00:00:01", .bredr).?;
    const other = Address.parse("00:00:00:00:00:02", .bredr).?;
    try testing.expect(!m.pairingWith(a));
    m.pairing = .{ .address = a, .state = .pairing };
    try testing.expect(m.pairingWith(a));
    try testing.expect(!m.pairingWith(other));
    try testing.expect(!m.pairingWith(Address.parse("00:00:00:00:00:01", .le_public).?));
    m.pairing.state = .typing;
    try testing.expect(m.pairingWith(a));
    // Done, or failed: no more.
    for ([_]@TypeOf(m.pairing.state){ .connecting, .done, .failed }) |state| {
        m.pairing.state = state;
        try testing.expect(!m.pairingWith(a));
    }
}

test "a connected device's battery, as its process says, is reported" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    const a = Address.parse("00:00:00:00:00:01", .le_random).?;
    _ = m.store.add(a);
    _ = m.store.add(Address.parse("00:00:00:00:00:02", .bredr).?);
    var fds: [2]linux.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true }));
    defer sys.close(fds[1]);
    m.children[0] = .{ .child = .{ .fd = -1, .pid = 1 }, .address = a, .out = fds[0] };
    defer if (m.children[0].?.out) |fd| sys.close(fd);
    try testing.expect(m.report().battery[0] == null);
    // (300 is no percentage, x no number: both ignored.)
    _ = linux.write(fds[1], "ready\nbattery 85\nbattery 300\nbattery x\n", 39);
    m.heard(&m.children[0].?);
    const r = m.report();
    try testing.expectEqual(@as(?u8, 85), r.battery[0]);
    try testing.expect(r.battery[1] == null);
    _ = linux.write(fds[1], "battery 42\npower charging\npower sideways\n", 41);
    m.heard(&m.children[0].?);
    try testing.expectEqual(@as(?u8, 42), m.report().battery[0]);
    try testing.expectEqual(proto.Power.charging, m.report().power[0]);
    try testing.expectEqual(proto.Power.unknown, m.report().power[1]);
}

/// A device found (classic Bluetooth's inquiry): its parameters, as the
/// kernel gives them.
fn foundParams(address: []const u8, rssi: i8, class: u24) [19]u8 {
    var p: [19]u8 = undefined;
    p[0..7].* = mgmt.addressParams(Address.parse(address, .bredr).?);
    p[7] = @bitCast(rssi);
    @memset(p[8..12], 0);
    std.mem.writeInt(u16, p[12..14], 5, .little);
    p[14] = 4;
    p[15] = 0x0d;
    std.mem.writeInt(u24, p[16..19], class, .little);
    return p;
}

test "the found are not crowded out by what could not be paired with" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    m.scan_until = 1;
    m.powered = true;
    // Many cameras (not shown), then a games controller: it is kept.
    for (0..100) |i| {
        var addr: [17]u8 = undefined;
        _ = try std.fmt.bufPrint(&addr, "00:00:00:00:{x:0>2}:{x:0>2}", .{ i / 256, i % 256 });
        var p = foundParams(&addr, -40, 0x000434);
        m.foundDevice(&p);
    }
    var pad = foundParams("00:00:00:00:10:00", -60, 0x002508);
    m.foundDevice(&pad);
    try testing.expectEqual(@as(usize, 1), m.report().len);
    // Full of keyboards: a stronger one takes the weakest's place; a
    // weaker one is left out.
    for (0..m.found.len) |i| {
        var addr: [17]u8 = undefined;
        _ = try std.fmt.bufPrint(&addr, "00:00:00:00:20:{x:0>2}", .{i});
        var p = foundParams(&addr, @intCast(-50 - @as(i32, @intCast(i))), 0x002540);
        m.foundDevice(&p);
    }
    var strong = foundParams("00:00:00:00:30:00", -45, 0x002540);
    m.foundDevice(&strong);
    var weak = foundParams("00:00:00:00:30:01", -99, 0x002540);
    m.foundDevice(&weak);
    try testing.expect(m.foundAt(Address.parse("00:00:00:00:30:00", .bredr).?) != null);
    try testing.expect(m.foundAt(Address.parse("00:00:00:00:30:01", .bredr).?) == null);
}

test "devices found are reported while scanning, paired ones first, the rest strongest first" {
    var m: Manager = .{ .sock = undefined, .store = .{} };
    _ = m.store.add(Address.parse("00:00:00:00:00:01", .bredr).?);
    m.scan_until = 1;
    m.powered = true;
    // A mouse, a keyboard (stronger), headphones, and a camera (not shown).
    const found = [_]struct { []const u8, i8, u24 }{
        .{ "00:00:00:00:00:02", -70, 0x002580 }, .{ "00:00:00:00:00:03", -40, 0x002540 },
        .{ "00:00:00:00:00:04", -50, 0x240404 }, .{ "00:00:00:00:00:05", -30, 0x000434 },
    };
    for (found) |f| {
        var p: [14 + 5]u8 = undefined;
        p[0..7].* = mgmt.addressParams(Address.parse(f[0], .bredr).?);
        p[7] = @bitCast(f[1]);
        @memset(p[8..12], 0);
        std.mem.writeInt(u16, p[12..14], 5, .little);
        p[14] = 4;
        p[15] = 0x0d;
        std.mem.writeInt(u24, p[16..19], f[2], .little);
        m.foundDevice(&p);
    }
    const r = m.report();
    try testing.expectEqual(@as(usize, 4), r.len);
    try testing.expect(r.devices[0].paired);
    try testing.expectEqual(proto.DeviceKind.keyboard, r.devices[1].kind);
    try testing.expectEqual(proto.DeviceKind.audio, r.devices[2].kind);
    try testing.expectEqual(proto.DeviceKind.mouse, r.devices[3].kind);
    // Not scanning: only those paired.
    m.scan_until = null;
    try testing.expectEqual(@as(usize, 1), m.report().len);
}

test {
    _ = mgmt;
    _ = bthid;
    _ = bta2dp;
    _ = @import("bthfp.zig");
    _ = @import("btjbl.zig");
    _ = @import("btavrcp.zig");
    _ = @import("btmidi.zig");
}
