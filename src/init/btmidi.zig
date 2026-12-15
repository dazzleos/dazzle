//! Bluetooth LE MIDI instruments and controllers: each one, connected,
//! becomes an ALSA sequencer client of its own (named as the device is),
//! as a USB one does, so that programs find it the same way.
//!
//! Its MIDI I/O characteristic notifies packets of MIDI messages, each
//! with a timestamp; they become sequencer events from its port. Events
//! sent to its port are written back to it in such packets.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const bthid = @import("bthid.zig");

const Att = bthid.Att;

/// The MIDI I/O characteristic (7772E5DB-3868-4112-A1A9-F2669D106BF3), as
/// it is sent (least significant byte first).
const io_uuid = [16]u8{ 0xf3, 0x6b, 0x10, 0x9d, 0x66, 0xf2, 0xa9, 0xa1, 0x12, 0x41, 0x68, 0x38, 0xdb, 0xe5, 0x72, 0x77 };

/// For a MIDI device's MIDI service (handles `start` to `end`), connected:
/// its MIDI passed to and from a sequencer client until it disconnects.
/// Writes "ready" to `out` once the client is made, then its `battery`
/// (if it has a Battery Service) as it changes.
pub fn run(att: *Att, start: u16, end: u16, name: []const u8, battery: bthid.Battery, out: linux.fd_t) !void {
    const io = try findIo(att, start, end);
    // A central reads it first (it answers with nothing).
    var first: [32]u8 = undefined;
    _ = att.read(io.value, &first) catch {};
    if (io.cccd == 0) return error.NoMidiNotifications;
    try att.write(io.cccd, &.{ 1, 0 });

    var seq = try Sequencer.open(name);
    defer seq.close();
    _ = linux.write(out, "ready\n", 6);
    battery.start(att, out);

    var parser: Parser = .{};
    var pfds = [_]linux.pollfd{
        .{ .fd = att.fd, .events = linux.POLL.IN, .revents = 0 },
        .{ .fd = seq.fd, .events = linux.POLL.IN, .revents = 0 },
    };
    while (true) {
        _ = linux.poll(&pfds, pfds.len, -1);
        if (pfds[0].revents != 0) {
            const pdu = try bthid.recv(att.fd, &att.buf, 0);
            if (pdu.len >= 3 and (pdu[0] == bthid.att_notify or pdu[0] == bthid.att_indicate)) {
                const handle = std.mem.readInt(u16, pdu[1..3], .little);
                if (handle == io.value) parser.packet(pdu[3..], &seq, Sequencer.send) else battery.heard(handle, pdu[3..], out);
            }
            if (pdu.len > 0) att.answerPeer(pdu);
        }
        if (pfds[1].revents != 0) seq.receive(att, io.value);
    }
}

/// The MIDI I/O characteristic: where its value is, and where to ask for
/// it to be notified.
const Io = struct { value: u16 = 0, cccd: u16 = 0 };

fn findIo(att: *Att, start: u16, end: u16) !Io {
    // Its declaration, and the next one's (where its descriptors end).
    const Found = struct { io: Io = .{}, next: u16 = 0 };
    var found: Found = .{};
    try att.eachOfType(bthid.att_read_type_req, start, end, bthid.uuid_characteristic, &found, struct {
        fn f(c: *Found, handle: u16, rest: []const u8) void {
            if (rest.len < 3) return;
            if (c.io.value != 0 and c.next == 0) c.next = handle;
            if (c.io.value == 0 and std.mem.eql(u8, rest[3..], &io_uuid))
                c.io.value = std.mem.readInt(u16, rest[1..3], .little);
        }
    }.f);
    if (found.io.value == 0) return error.NoMidiCharacteristic;
    const last = if (found.next != 0) found.next - 1 else end;
    try att.eachDescriptor(found.io.value + 1, last, &found.io, struct {
        fn f(io: *Io, handle: u16, uuid: u16) void {
            if (uuid == bthid.uuid_cccd) io.cccd = handle;
        }
    }.f);
    return found.io;
}

/// MIDI messages from BLE MIDI packets: their timestamps dropped, and
/// running status and system exclusive messages (which may span packets)
/// followed. Each message is given whole; a long system exclusive one in
/// parts (as ALSA's are).
pub const Parser = struct {
    /// The longest part of a system exclusive message given at once.
    pub const sysex_max = 128;

    status: u8 = 0,
    data: [2]u8 = undefined,
    len: u8 = 0,
    in_sysex: bool = false,
    sysex: [sysex_max]u8 = undefined,
    sysex_len: usize = 0,

    pub fn packet(p: *Parser, bytes: []const u8, ctx: anytype, comptime emit: fn (@TypeOf(ctx), []const u8) void) void {
        // The header: bit 7 set, bit 6 clear (then the timestamp's top bits).
        if (bytes.len < 2 or bytes[0] & 0xc0 != 0x80) return;
        // A byte with bit 7 set is a timestamp before each status byte (or
        // a message with the last one's status), so it alternates with them.
        var timestamp_next = true;
        for (bytes[1..]) |b| {
            if (b & 0x80 != 0 and timestamp_next) {
                timestamp_next = false;
                continue;
            }
            timestamp_next = true;
            p.byte(b, ctx, emit);
        }
    }

    fn byte(p: *Parser, b: u8, ctx: anytype, comptime emit: fn (@TypeOf(ctx), []const u8) void) void {
        // Real-time messages come anywhere, even within others.
        if (b >= 0xf8) return emit(ctx, &.{b});
        if (p.in_sysex) {
            if (b & 0x80 == 0) return p.addSysex(b, ctx, emit);
            if (b == 0xf7) p.addSysex(b, ctx, emit);
            if (p.sysex_len > 0) emit(ctx, p.sysex[0..p.sysex_len]);
            p.sysex_len = 0;
            p.in_sysex = false;
            if (b == 0xf7) return;
        }
        if (b & 0x80 != 0) {
            p.len = 0;
            p.status = 0;
            switch (b) {
                0xf0 => {
                    p.in_sysex = true;
                    p.addSysex(b, ctx, emit);
                },
                0xf6 => emit(ctx, &.{b}),
                0xf4, 0xf5, 0xf7 => {},
                else => p.status = b,
            }
            return;
        }
        if (p.status == 0) return;
        p.data[p.len] = b;
        p.len += 1;
        if (p.len < dataLength(p.status)) return;
        const msg = [3]u8{ p.status, p.data[0], p.data[1] };
        emit(ctx, msg[0 .. 1 + p.len]);
        p.len = 0;
        // System common messages have no running status.
        if (p.status >= 0xf0) p.status = 0;
    }

    fn addSysex(p: *Parser, b: u8, ctx: anytype, comptime emit: fn (@TypeOf(ctx), []const u8) void) void {
        if (p.sysex_len == p.sysex.len) {
            emit(ctx, &p.sysex);
            p.sysex_len = 0;
        }
        p.sysex[p.sysex_len] = b;
        p.sysex_len += 1;
    }
};

/// How many data bytes follow status byte `s`.
fn dataLength(s: u8) u8 {
    return switch (s & 0xf0) {
        0xc0, 0xd0 => 1,
        0xf0 => switch (s) {
            0xf1, 0xf3 => 1,
            0xf2 => 2,
            else => 0,
        },
        else => 2,
    };
}

/// BLE MIDI packets for MIDI message `msg` (or part of a system exclusive
/// one), at most `max` bytes each, at time `ms` (in milliseconds): a header,
/// then the message with a timestamp before each status byte.
pub fn packets(msg: []const u8, ms: u64, max: usize, ctx: anytype, comptime send: fn (@TypeOf(ctx), []const u8) void) void {
    var pkt: [512]u8 = undefined;
    const limit = @min(max, pkt.len);
    pkt[0] = 0x80 | @as(u8, @truncate((ms >> 7) & 0x3f));
    const timestamp = 0x80 | @as(u8, @truncate(ms & 0x7f));
    var n: usize = 1;
    for (msg) |b| {
        const status = b & 0x80 != 0;
        if (n + 1 + @intFromBool(status) > limit) {
            send(ctx, pkt[0..n]);
            n = 1;
        }
        if (status) {
            pkt[n] = timestamp;
            n += 1;
        }
        pkt[n] = b;
        n += 1;
    }
    if (n > 1) send(ctx, pkt[0..n]);
}

// The ALSA sequencer (sound/asequencer.h).
const Addr = extern struct { client: u8, port: u8 };

const ClientInfo = extern struct {
    client: c_int,
    type: c_int,
    name: [64]u8,
    filter: c_uint,
    multicast_filter: [8]u8,
    event_filter: [32]u8,
    num_ports: c_int,
    event_lost: c_int,
    card: c_int,
    pid: c_int,
    midi_version: c_uint,
    group_filter: c_uint,
    reserved: [48]u8,
};

const PortInfo = extern struct {
    addr: Addr,
    name: [64]u8,
    capability: c_uint,
    type: c_uint,
    midi_channels: c_int,
    midi_voices: c_int,
    synth_voices: c_int,
    read_use: c_int,
    write_use: c_int,
    kernel: ?*anyopaque,
    flags: c_uint,
    time_queue: u8,
    direction: u8,
    ump_group: u8,
    reserved: [57]u8,
};

/// An event: its data are a note (channel, note, velocity), a controller
/// (channel, then the parameter and value as 32-bit numbers at 4 and 8),
/// or a variable length's (its length, then a pointer, unused here: the
/// bytes follow the event).
pub const Event = extern struct {
    type: u8,
    flags: u8 = 0,
    tag: u8 = 0,
    queue: u8 = queue_direct,
    time: [2]u32 = .{ 0, 0 },
    source: Addr = .{ .client = 0, .port = 0 },
    dest: Addr = .{ .client = address_subscribers, .port = address_unknown },
    data: [12]u8 = @splat(0),

    fn setInt(e: *Event, at: usize, v: i32) void {
        std.mem.writeInt(i32, e.data[at..][0..4], v, .native);
    }

    fn int(e: *const Event, at: usize) i32 {
        return std.mem.readInt(i32, e.data[at..][0..4], .native);
    }
};

comptime {
    std.debug.assert(@sizeOf(Event) == 28);
    std.debug.assert(@sizeOf(ClientInfo) == 188);
}

const queue_direct = 253;
const address_subscribers = 254;
const address_unknown = 253;
const length_variable = 1 << 2;
const length_mask = 3 << 2;

const ev_noteon = 6;
const ev_noteoff = 7;
const ev_keypress = 8;
const ev_controller = 10;
const ev_pgmchange = 11;
const ev_chanpress = 12;
const ev_pitchbend = 13;
const ev_songpos = 20;
const ev_songsel = 21;
const ev_qframe = 22;
const ev_start = 30;
const ev_continue = 31;
const ev_stop = 32;
const ev_clock = 36;
const ev_tune_request = 40;
const ev_reset = 41;
const ev_sensing = 42;
const ev_sysex = 130;

const cap_read = 1 << 0;
const cap_write = 1 << 1;
const cap_duplex = 1 << 4;
const cap_subs_read = 1 << 5;
const cap_subs_write = 1 << 6;
const type_midi_generic = 1 << 1;
const type_hardware = 1 << 16;
const type_port = 1 << 19;
const dir_both = 3;

const ioctl_client_id = linux.IOCTL.IOR('S', 0x01, c_int);
const ioctl_get_client_info = linux.IOCTL.IOWR('S', 0x10, ClientInfo);
const ioctl_set_client_info = linux.IOCTL.IOW('S', 0x11, ClientInfo);
const ioctl_create_port = linux.IOCTL.IOWR('S', 0x20, PortInfo);

/// The sequencer event for MIDI message `msg` (a system exclusive one's
/// bytes follow it), or null if it is not one.
pub fn eventOf(msg: []const u8) ?Event {
    if (msg.len == 0) return null;
    const s = msg[0];
    var e: Event = .{ .type = 0 };
    if (s == 0xf0 or s < 0x80) {
        // System exclusive (or a later part of one).
        e.type = ev_sysex;
        e.flags = length_variable;
        e.setInt(0, @intCast(msg.len));
        return e;
    }
    const d1: i32 = if (msg.len > 1) msg[1] else 0;
    const d2: i32 = if (msg.len > 2) msg[2] else 0;
    e.data[0] = s & 0x0f;
    switch (s & 0xf0) {
        0x80, 0x90, 0xa0 => {
            e.type = switch (s & 0xf0) {
                0x80 => ev_noteoff,
                0x90 => ev_noteon,
                else => ev_keypress,
            };
            e.data[1] = @intCast(d1);
            e.data[2] = @intCast(d2);
        },
        0xb0 => {
            e.type = ev_controller;
            e.setInt(4, d1);
            e.setInt(8, d2);
        },
        0xc0, 0xd0 => {
            e.type = if (s & 0xf0 == 0xc0) ev_pgmchange else ev_chanpress;
            e.setInt(8, d1);
        },
        0xe0 => {
            e.type = ev_pitchbend;
            e.setInt(8, (d2 << 7 | d1) - 8192);
        },
        else => {
            e.data[0] = 0;
            e.type = switch (s) {
                0xf1 => ev_qframe,
                0xf2 => ev_songpos,
                0xf3 => ev_songsel,
                0xf6 => ev_tune_request,
                0xf8 => ev_clock,
                0xfa => ev_start,
                0xfb => ev_continue,
                0xfc => ev_stop,
                0xfe => ev_sensing,
                0xff => ev_reset,
                else => return null,
            };
            e.setInt(8, if (s == 0xf2) d2 << 7 | d1 else d1);
        },
    }
    return e;
}

/// The MIDI message for sequencer event `e` (with `extra`, the bytes
/// following it), in `buf`; null if it is not one.
pub fn midiOf(e: *const Event, extra: []const u8, buf: *[3]u8) ?[]const u8 {
    const ch = e.data[0] & 0x0f;
    const value = e.int(8);
    const low: u8 = @intCast(value & 0x7f);
    switch (e.type) {
        ev_sysex => return extra,
        ev_noteon, ev_noteoff, ev_keypress => {
            buf.* = .{ @as(u8, switch (e.type) {
                ev_noteon => 0x90,
                ev_noteoff => 0x80,
                else => 0xa0,
            }) | ch, e.data[1] & 0x7f, e.data[2] & 0x7f };
            return buf[0..3];
        },
        ev_controller => {
            buf.* = .{ 0xb0 | ch, @intCast(e.int(4) & 0x7f), low };
            return buf[0..3];
        },
        ev_pgmchange, ev_chanpress => {
            buf[0] = @as(u8, if (e.type == ev_pgmchange) 0xc0 else 0xd0) | ch;
            buf[1] = low;
            return buf[0..2];
        },
        ev_pitchbend => {
            const v: u14 = @intCast(std.math.clamp(value + 8192, 0, 16383));
            buf.* = .{ 0xe0 | ch, @as(u8, @truncate(v)) & 0x7f, @truncate(v >> 7) };
            return buf[0..3];
        },
        ev_songpos => {
            buf.* = .{ 0xf2, low, @intCast((value >> 7) & 0x7f) };
            return buf[0..3];
        },
        ev_songsel, ev_qframe => {
            buf[0] = if (e.type == ev_songsel) 0xf3 else 0xf1;
            buf[1] = low;
            return buf[0..2];
        },
        else => {
            buf[0] = switch (e.type) {
                ev_tune_request => 0xf6,
                ev_clock => 0xf8,
                ev_start => 0xfa,
                ev_continue => 0xfb,
                ev_stop => 0xfc,
                ev_sensing => 0xfe,
                ev_reset => 0xff,
                else => return null,
            };
            return buf[0..1];
        },
    }
}

/// The device's sequencer client, and its one port.
const Sequencer = struct {
    fd: linux.fd_t,
    client: u8,
    port: u8,

    fn open(name: []const u8) !Sequencer {
        const fd: linux.fd_t = @intCast(try sys.check(linux.open("/dev/snd/seq", .{ .ACCMODE = .RDWR, .NONBLOCK = true, .CLOEXEC = true }, 0)));
        errdefer sys.close(fd);
        var id: c_int = 0;
        _ = try sys.check(linux.ioctl(fd, ioctl_client_id, @intFromPtr(&id)));

        var info = std.mem.zeroes(ClientInfo);
        info.client = id;
        _ = try sys.check(linux.ioctl(fd, ioctl_get_client_info, @intFromPtr(&info)));
        setName(&info.name, name);
        _ = try sys.check(linux.ioctl(fd, ioctl_set_client_info, @intFromPtr(&info)));

        var port = std.mem.zeroes(PortInfo);
        port.addr.client = @intCast(id);
        setName(&port.name, name);
        port.capability = cap_read | cap_write | cap_duplex | cap_subs_read | cap_subs_write;
        port.type = type_midi_generic | type_hardware | type_port;
        port.midi_channels = 16;
        port.direction = dir_both;
        _ = try sys.check(linux.ioctl(fd, ioctl_create_port, @intFromPtr(&port)));
        return .{ .fd = fd, .client = @intCast(id), .port = port.addr.port };
    }

    fn setName(field: *[64]u8, name: []const u8) void {
        const text = if (name.len > 0) name else "Bluetooth MIDI";
        const n = @min(text.len, field.len - 1);
        @memcpy(field[0..n], text[0..n]);
        field[n] = 0;
    }

    fn close(s: *Sequencer) void {
        sys.close(s.fd);
    }

    /// MIDI message `msg`, from the device: sent to whoever is subscribed
    /// to its port.
    fn send(s: *Sequencer, msg: []const u8) void {
        var e = eventOf(msg) orelse return;
        e.source = .{ .client = s.client, .port = s.port };
        var buf: [@sizeOf(Event) + Parser.sysex_max]u8 = undefined;
        @memcpy(buf[0..@sizeOf(Event)], std.mem.asBytes(&e));
        var len: usize = @sizeOf(Event);
        if (e.flags & length_mask == length_variable) {
            @memcpy(buf[len..][0..msg.len], msg);
            len += msg.len;
        }
        _ = linux.write(s.fd, &buf, len);
    }

    /// Events sent to its port: written to the device.
    fn receive(s: *Sequencer, att: *Att, handle: u16) void {
        var buf: [4096]u8 align(4) = undefined;
        const rc = linux.read(s.fd, &buf, buf.len);
        if (linux.errno(rc) != .SUCCESS) return;
        var i: usize = 0;
        while (i + @sizeOf(Event) <= rc) {
            var e: Event = undefined;
            @memcpy(std.mem.asBytes(&e), buf[i..][0..@sizeOf(Event)]);
            i += @sizeOf(Event);
            var extra: []const u8 = &.{};
            if (e.flags & length_mask == length_variable) {
                const len: usize = @intCast(@max(0, e.int(0)));
                extra = buf[i..@min(rc, i + len)];
                i += len;
            }
            var msg: [3]u8 = undefined;
            const bytes = midiOf(&e, extra, &msg) orelse continue;
            const Write = struct { att: *Att, handle: u16 };
            packets(bytes, now(), att.mtu - 3, Write{ .att = att, .handle = handle }, struct {
                fn f(w: Write, pkt: []const u8) void {
                    w.att.writeCommand(w.handle, pkt);
                }
            }.f);
        }
    }
};

fn now() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / std.time.ns_per_ms;
}

const testing = std.testing;

const Heard = struct {
    buf: [512]u8 = undefined,
    len: usize = 0,

    /// Each message written as its bytes, then a '|'.
    fn add(h: *Heard, msg: []const u8) void {
        @memcpy(h.buf[h.len..][0..msg.len], msg);
        h.len += msg.len;
        h.buf[h.len] = '|';
        h.len += 1;
    }

    fn slice(h: *const Heard) []const u8 {
        return h.buf[0..h.len];
    }
};

test "messages are read from packets, with running status" {
    var p: Parser = .{};
    var h: Heard = .{};
    // Note on (C4), then (running status, the same timestamp) note on E4.
    p.packet(&.{ 0x80, 0x81, 0x90, 60, 100, 64, 90 }, &h, Heard.add);
    try testing.expectEqualSlices(u8, &.{ 0x90, 60, 100, '|', 0x90, 64, 90, '|' }, h.slice());
    // Running status after a new timestamp; then a controller.
    h = .{};
    p.packet(&.{ 0x80, 0x82, 60, 0, 0x83, 0xb1, 7, 127 }, &h, Heard.add);
    try testing.expectEqualSlices(u8, &.{ 0x90, 60, 0, '|', 0xb1, 7, 127, '|' }, h.slice());
    // Program change (one data byte), and a clock between.
    h = .{};
    p.packet(&.{ 0x80, 0x84, 0xc2, 5, 0x85, 0xf8 }, &h, Heard.add);
    try testing.expectEqualSlices(u8, &.{ 0xc2, 5, '|', 0xf8, '|' }, h.slice());
    // Not a packet.
    h = .{};
    p.packet(&.{ 0x40, 0x81, 0x90, 60, 100 }, &h, Heard.add);
    try testing.expectEqual(0, h.len);
}

test "system exclusive messages across packets" {
    var p: Parser = .{};
    var h: Heard = .{};
    p.packet(&.{ 0x80, 0x81, 0xf0, 0x7e, 0x7f }, &h, Heard.add);
    try testing.expectEqual(0, h.len);
    p.packet(&.{ 0x80, 0x06, 0x01, 0x82, 0xf7, 0x83, 0x90, 1, 2 }, &h, Heard.add);
    try testing.expectEqualSlices(u8, &.{ 0xf0, 0x7e, 0x7f, 0x06, 0x01, 0xf7, '|', 0x90, 1, 2, '|' }, h.slice());
}

test "messages are written as packets" {
    const Sent = struct {
        h: Heard = .{},
        fn f(s: *@This(), pkt: []const u8) void {
            s.h.add(pkt);
        }
    };
    var s: Sent = .{};
    packets(&.{ 0x90, 60, 100 }, 0x1234, 20, &s, Sent.f);
    try testing.expectEqualSlices(u8, &.{ 0x80 | 0x24, 0x80 | 0x34, 0x90, 60, 100, '|' }, s.h.slice());
    // Too long for one: data continue after the next header, and the end
    // has its timestamp.
    s = .{};
    packets(&.{ 0xf0, 1, 2, 3, 0xf7 }, 0, 5, &s, Sent.f);
    try testing.expectEqualSlices(u8, &.{ 0x80, 0x80, 0xf0, 1, 2, '|', 0x80, 3, 0x80, 0xf7, '|' }, s.h.slice());
}

test "MIDI messages and sequencer events" {
    const cases = [_][]const u8{
        &.{ 0x93, 60, 100 },
        &.{ 0x80, 61, 0 },
        &.{ 0xa1, 62, 3 },
        &.{ 0xb2, 7, 99 },
        &.{ 0xc4, 12 },
        &.{ 0xd5, 70 },
        &.{ 0xe6, 0x00, 0x40 },
        &.{ 0xe6, 0x7f, 0x7f },
        &.{ 0xf2, 0x10, 0x02 },
        &.{ 0xf3, 4 },
        &.{0xf8},
        &.{0xfc},
    };
    for (cases) |msg| {
        const e = eventOf(msg).?;
        var buf: [3]u8 = undefined;
        try testing.expectEqualSlices(u8, msg, midiOf(&e, &.{}, &buf).?);
    }
    // The middle of the pitch wheel is 0.
    try testing.expectEqual(0, eventOf(&.{ 0xe0, 0x00, 0x40 }).?.int(8));
    const sysex = eventOf(&.{ 0xf0, 1, 0xf7 }).?;
    try testing.expectEqual(ev_sysex, sysex.type);
    try testing.expectEqual(3, sysex.int(0));
    try testing.expect(eventOf(&.{0xf4}) == null);
}
