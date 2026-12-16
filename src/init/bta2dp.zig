//! Playing to Bluetooth headphones and speakers (A2DP, as its source): a
//! process for the device (forked by the Bluetooth manager), which sets
//! up a stream to it over AVDTP (SBC, stereo, 48 kHz if it takes it),
//! then waits at `audio.bluetooth_socket` for the sound manager. What
//! that plays is sent on as it comes, a packet of SBC frames at a time,
//! at the rate it is played; the stream is suspended while nothing is.
//! It also opens hands-free to the device (bthfp.zig), and a JBL
//! speaker's own channel (btjbl.zig), for what they say of its battery,
//! and AVRCP (btavrcp.zig), for its buttons. The process ends when the
//! device goes.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const audio = @import("audio");
const mgmt = @import("btmgmt.zig");
const bthid = @import("bthid.zig");
const bthfp = @import("bthfp.zig");
const btjbl = @import("btjbl.zig");
const btavrcp = @import("btavrcp.zig");

const sbc = audio.sbc;
const Address = sys.bluetooth.Address;
const print = sys.print;

pub const psm_avdtp = 0x19;

/// Our one stream end point: an SBC source.
const local_seid = 1;

const Signal = enum(u6) {
    discover = 1,
    get_capabilities = 2,
    set_configuration = 3,
    get_configuration = 4,
    reconfigure = 5,
    open = 6,
    start = 7,
    close = 8,
    suspend_ = 9,
    abort = 10,
    security_control = 11,
    get_all_capabilities = 12,
    delay_report = 13,
    _,
};

const MessageType = enum(u2) { command = 0, general_reject = 1, accept = 2, reject = 3 };

/// Service categories in capabilities.
const media_transport = 1;
const media_codec = 7;
const delay_reporting = 8;
const codec_sbc = 0;

/// An SBC configuration (or, from a device, what it takes): the codec
/// information's four bytes.
pub const SbcConfig = struct {
    rate: sbc.Rate,
    mode: sbc.Mode,
    bitpool_min: u8,
    bitpool: u8,

    /// What to ask of a device that takes `caps` (its SBC codec
    /// information): stereo at 48 or 44.1 kHz (or mono), 16 blocks, 8
    /// subbands, loudness, and as many bits as it takes up to "high
    /// quality"; null if it takes none of those.
    pub fn choose(caps: [4]u8) ?SbcConfig {
        const rate: sbc.Rate = if (caps[0] & 0x10 != 0) .@"48000" else if (caps[0] & 0x20 != 0) .@"44100" else return null;
        const mode: sbc.Mode = if (caps[0] & 0x02 != 0) .stereo else if (caps[0] & 0x08 != 0) .mono else return null;
        if (caps[1] & 0x10 == 0 or caps[1] & 0x04 == 0 or caps[1] & 0x01 == 0) return null;
        const high: u8 = if (mode == .mono) 31 else 53;
        const min = @max(caps[2], 2);
        const max = @min(caps[3], high);
        if (max < min) return null;
        return .{ .rate = rate, .mode = mode, .bitpool_min = min, .bitpool = max };
    }

    pub fn bytes(c: SbcConfig) [4]u8 {
        const rate_bit: u8 = switch (c.rate) {
            .@"16000" => 0x80,
            .@"32000" => 0x40,
            .@"44100" => 0x20,
            .@"48000" => 0x10,
        };
        const mode_bit: u8 = switch (c.mode) {
            .mono => 0x08,
            .dual => 0x04,
            .stereo => 0x02,
            .joint => 0x01,
        };
        return .{ rate_bit | mode_bit, 0x10 | 0x04 | 0x01, c.bitpool_min, c.bitpool };
    }
};

/// What we take (as a source): mono or stereo, 44.1 or 48 kHz, 16
/// blocks, 8 subbands, loudness.
const our_caps = [4]u8{ 0x20 | 0x10 | 0x08 | 0x02, 0x10 | 0x04 | 0x01, 2, 53 };

/// A device's stream end point.
const Sep = struct { seid: u6, in_use: bool, audio: bool, sink: bool };

/// The end points in a discover answer.
fn parseSeps(params: []const u8, out: []Sep) []Sep {
    var n: usize = 0;
    var i: usize = 0;
    while (i + 2 <= params.len and n < out.len) : (i += 2) {
        out[n] = .{
            .seid = @intCast(params[i] >> 2),
            .in_use = params[i] & 0x02 != 0,
            .audio = params[i + 1] >> 4 == 0,
            .sink = params[i + 1] & 0x08 != 0,
        };
        n += 1;
    }
    return out[0..n];
}

/// Whether capabilities have a service category.
fn hasCategory(params: []const u8, category: u8) bool {
    var i: usize = 0;
    while (i + 2 <= params.len) : (i += 2 + params[i + 1]) {
        if (params[i] == category) return true;
    }
    return false;
}

/// The SBC codec information in capabilities, if there is.
fn sbcCaps(params: []const u8) ?[4]u8 {
    var i: usize = 0;
    while (i + 2 <= params.len) {
        const category = params[i];
        const len = params[i + 1];
        if (i + 2 + len > params.len) return null;
        const v = params[i + 2 ..][0..len];
        if (category == media_codec and len >= 6 and v[0] >> 4 == 0 and v[1] == codec_sbc) return v[2..6].*;
        i += 2 + len;
    }
    return null;
}

/// AVDTP's signalling channel: commands to the device, and answers to its.
const Signalling = struct {
    fd: linux.fd_t,
    label: u4 = 0,
    /// The device asked to suspend (or to start again).
    paused: bool = false,
    /// The device closed or aborted the stream.
    closed: bool = false,
    /// How late the device says it plays, in tenths of a millisecond (0:
    /// it has not said).
    delay: u16 = 0,

    fn send(s: *Signalling, label: u4, kind: MessageType, signal: Signal, params: []const u8) void {
        var buf: [64]u8 = undefined;
        buf[0] = @as(u8, label) << 4 | @intFromEnum(kind);
        buf[1] = @intFromEnum(signal);
        const n: usize = @min(params.len, buf.len - 2);
        @memcpy(buf[2..][0..n], params[0..n]);
        _ = linux.sendto(s.fd, &buf, 2 + n, linux.MSG.NOSIGNAL, null, 0);
    }

    /// `signal` asked, and its answer's parameters (in `buf`).
    fn command(s: *Signalling, signal: Signal, params: []const u8, buf: []u8) ![]const u8 {
        s.label +%= 1;
        s.send(s.label, .command, signal, params);
        const until = sys.nowNs() + 5 * std.time.ns_per_s;
        while (true) {
            const now = sys.nowNs();
            if (now >= until) return error.TimedOut;
            const msg = try recv(s.fd, buf, @intCast((until - now) / std.time.ns_per_ms + 1));
            if (msg.len < 2) continue;
            const kind: MessageType = @enumFromInt(msg[0] & 0x03);
            if (kind == .command) {
                s.answer(msg);
                continue;
            }
            if (msg[0] >> 4 != s.label) continue;
            return switch (kind) {
                .accept => msg[2..],
                else => error.Rejected,
            };
        }
    }

    /// The device's command `msg`, answered.
    fn answer(s: *Signalling, msg: []const u8) void {
        const label: u4 = @intCast(msg[0] >> 4);
        // A command in parts (start, continue, end) is not taken.
        if ((msg[0] >> 2) & 0x03 != 0) return;
        const signal: Signal = @enumFromInt(msg[1] & 0x3f);
        switch (signal) {
            .discover => s.send(label, .accept, signal, &.{ local_seid << 2 | 0x02, 0 << 4 | 0 << 3 }),
            .get_capabilities, .get_all_capabilities => s.send(label, .accept, signal, &[_]u8{ media_transport, 0, media_codec, 6, 0, codec_sbc } ++ our_caps),
            .set_configuration, .reconfigure => s.send(label, .reject, signal, &.{ 0, 0x13 }),
            .start => {
                s.paused = false;
                s.send(label, .accept, signal, &.{});
            },
            .suspend_ => {
                s.paused = true;
                s.send(label, .accept, signal, &.{});
            },
            .close, .abort => {
                s.closed = true;
                s.send(label, .accept, signal, &.{});
            },
            .delay_report => {
                // How late it plays what it is sent, in tenths of a millisecond.
                if (msg.len >= 5) {
                    const delay = std.mem.readInt(u16, msg[3..5], .big);
                    if (delay != s.delay) print("dazzle: bluetooth: it plays {d} ms after it is sent sound\n", .{delay / 10});
                    s.delay = delay;
                }
                s.send(label, .accept, signal, &.{});
            },
            else => s.send(label, .general_reject, signal, &.{}),
        }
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

/// A stream set up: its end point on the device, its configuration and
/// its transport channel.
const Stream = struct {
    remote_seid: u6,
    config: SbcConfig,
    transport: linux.fd_t,
    mtu: usize,
};

fn setUp(s: *Signalling, a: Address) !Stream {
    var buf: [1024]u8 = undefined;
    var seps_buf: [16]Sep = undefined;
    const seps = parseSeps(try s.command(.discover, &.{}, &buf), &seps_buf);
    for (seps) |sep| {
        if (!sep.audio or !sep.sink or sep.in_use) continue;
        // All its capabilities (AVDTP 1.3), or those before them.
        const all = s.command(.get_all_capabilities, &.{@as(u8, sep.seid) << 2}, &buf) catch
            s.command(.get_capabilities, &.{@as(u8, sep.seid) << 2}, &buf) catch continue;
        const caps = sbcCaps(all) orelse continue;
        const reports = hasCategory(all, delay_reporting);
        const config = SbcConfig.choose(caps) orelse continue;
        const cfg = [_]u8{ @as(u8, sep.seid) << 2, local_seid << 2, media_transport, 0, media_codec, 6, 0, codec_sbc } ++ config.bytes();
        // It says how late it plays, if it can.
        const with_delay = cfg ++ [_]u8{ delay_reporting, 0 };
        _ = try s.command(.set_configuration, if (reports) &with_delay else &cfg, &buf);
        _ = try s.command(.open, &.{@as(u8, sep.seid) << 2}, &buf);
        // The transport channel: a second channel on AVDTP's PSM.
        const t = try bthid.connectL2cap(a, psm_avdtp, 0, mgmt.security_medium, 10_000);
        var mtu: u16 = 672;
        var len: linux.socklen_t = @sizeOf(u16);
        _ = linux.getsockopt(t, mgmt.sol_bluetooth, bt_sndmtu, std.mem.asBytes(&mtu), &len);
        return .{ .remote_seid = sep.seid, .config = config, .transport = t, .mtu = mtu };
    }
    return error.NoSbcSink;
}

const bt_sndmtu = 12;

/// RTP's header and A2DP's (the frames in the packet).
const header_len = 12 + 1;

pub fn run(a: Address, name: []const u8, local: Address, out: linux.fd_t) noreturn {
    runOrFail(a, name, local, out) catch |err| {
        if (err != error.Disconnected) print(sys.log_warning ++ "dazzle: bluetooth: {f}: cannot play to it ({s})\n", .{ a, @errorName(err) });
        linux.exit(1);
    };
    linux.exit(0);
}

fn runOrFail(a: Address, name: []const u8, local: Address, out: linux.fd_t) !void {
    // A device that has just connected by itself is let start first.
    _ = linux.nanosleep(&.{ .sec = 1, .nsec = 0 }, null);
    const sig_fd = try bthid.connectL2cap(a, psm_avdtp, 0, mgmt.security_medium, 10_000);
    defer sys.close(sig_fd);
    var s: Signalling = .{ .fd = sig_fd };
    const st = try setUp(&s, a);
    defer sys.close(st.transport);
    print("dazzle: bluetooth: {f}: playing to it: SBC, {d} Hz, {s}, bitpool {d}, MTU {d}\n", .{ a, st.config.rate.hz(), @tagName(st.config.mode), st.config.bitpool, st.mtu });

    const listener = try listen(name);
    defer {
        _ = linux.unlink(audio.bluetooth_socket);
        _ = linux.unlink(audio.bluetooth_name_file);
        sys.close(listener);
    }
    _ = linux.write(out, "ready\n", 6);

    // Hands-free, for its battery (played to without, if it has none).
    var hfp: bthfp.Hfp = undefined;
    hfp.open(a, out) catch |err| {
        print("dazzle: bluetooth: {f}: no hands-free ({s})\n", .{ a, @errorName(err) });
        hfp.gone = true;
    };
    defer hfp.close();
    // A JBL speaker's battery, from its own channel.
    var jbl: btjbl.Jbl = undefined;
    jbl.open(a, out) catch |err| {
        if (err != error.NotJbl) print("dazzle: bluetooth: {f}: no JBL channel ({s})\n", .{ a, @errorName(err) });
        jbl.gone = true;
    };
    defer jbl.close();
    // Its buttons, as media keys.
    var avrcp: btavrcp.Avrcp = undefined;
    avrcp.open(a, name, local) catch |err| {
        print("dazzle: bluetooth: {f}: no AVRCP ({s})\n", .{ a, @errorName(err) });
        avrcp.gone = true;
    };
    defer avrcp.close();

    var enc: sbc.Encoder = .{ .rate = st.config.rate, .mode = st.config.mode, .bitpool = st.config.bitpool };
    var link: Link = .{ .top = st.config.bitpool, .bottom = @max(st.config.bitpool_min, lowest_bitpool) };
    var sndbuf: i32 = 0;
    var sndbuf_len: linux.socklen_t = @sizeOf(i32);
    _ = linux.getsockopt(st.transport, linux.SOL.SOCKET, linux.SO.SNDBUF, std.mem.asBytes(&sndbuf), &sndbuf_len);
    const rate = st.config.rate.hz();
    var client: ?linux.fd_t = null;
    defer if (client) |c| sys.close(c);
    var pcm: Pcm = .{};
    var started = false;
    var start_ns: u64 = 0;
    var sent: u64 = 0;
    var seq: u16 = 0;
    // How it has gone, since started.
    var packets: u64 = 0;
    var unsent: u64 = 0;
    var late: u64 = 0;
    var short: u64 = 0;
    var behind_max: u64 = 0;
    var timestamp: u32 = 0;
    var buf: [1024]u8 = undefined;
    while (!s.closed) {
        const streaming = started and !s.paused and client != null;
        const deadline = start_ns + sent * std.time.ns_per_s / rate;
        var fds = [_]linux.pollfd{
            .{ .fd = sig_fd, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = st.transport, .events = 0, .revents = 0 },
            .{ .fd = listener, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = client orelse -1, .events = 0, .revents = 0 },
            .{ .fd = hfp.fd(), .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = jbl.fd(), .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = avrcp.socket(), .events = linux.POLL.IN, .revents = 0 },
        };
        const now = sys.nowNs();
        const timeout: i32 = if (!streaming) -1 else if (deadline <= now) 0 else @intCast((deadline - now) / std.time.ns_per_ms + 1);
        _ = linux.poll(&fds, fds.len, timeout);

        if (fds[0].revents & linux.POLL.IN != 0) {
            const msg = try recv(sig_fd, &buf, 0);
            if (msg.len >= 2 and @as(MessageType, @enumFromInt(msg[0] & 0x03)) == .command) s.answer(msg);
        } else if (fds[0].revents != 0) return error.Disconnected;
        if (fds[1].revents & (linux.POLL.HUP | linux.POLL.ERR) != 0) return error.Disconnected;
        if (fds[4].revents != 0) hfp.readable();
        if (fds[5].revents != 0) jbl.readable();
        if (fds[6].revents != 0) avrcp.readable();

        // The sound manager, come (again): told the rate, and told the
        // latency, and the stream started. Come while it was playing, its
        // new connection takes the old one's place (the latency changed).
        var handed_over = false;
        if (fds[2].revents != 0) {
            const rc = linux.accept4(listener, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
            if (linux.errno(rc) == .SUCCESS) {
                if (client) |c| {
                    sys.close(c);
                    handed_over = true;
                }
                const c: linux.fd_t = @intCast(rc);
                client = c;
                var r: [4]u8 = undefined;
                std.mem.writeInt(u32, &r, rate, .little);
                _ = linux.sendto(c, &r, 4, linux.MSG.NOSIGNAL, null, 0);
                link.setLatency(readLatency(c));
                pcm = .{};
                if (!started) {
                    _ = s.command(.start, &.{@as(u8, st.remote_seid) << 2}, &buf) catch |err| {
                        print(sys.log_warning ++ "dazzle: bluetooth: {f}: it would not start the stream ({s})\n", .{ a, @errorName(err) });
                        return err;
                    };
                    started = true;
                    print("dazzle: bluetooth: {f}: started\n", .{a});
                }
                s.paused = false;
                start_ns = sys.nowNs();
                sent = 0;
            }
        }
        // It has let go: the stream suspended.
        if (client != null and !handed_over and fds[3].revents & (linux.POLL.HUP | linux.POLL.ERR) != 0) {
            sys.close(client.?);
            client = null;
            if (started) {
                _ = s.command(.suspend_, &.{@as(u8, st.remote_seid) << 2}, &buf) catch {};
                started = false;
                print("dazzle: bluetooth: {f}: suspended, after {d} packets ({d} not sent, {d} late, {d} frames short of sound, up to {d} ms behind, bitpool down to {d}, up to {d} packets waiting)\n", .{ a, packets, unsent, late, short, behind_max / std.time.ns_per_ms, link.lowest, link.most_waiting });
                short = 0;
                behind_max = 0;
                link.lowest = enc.bitpool;
                link.most_waiting = 0;
                packets = 0;
                unsent = 0;
                late = 0;
            }
        }

        if (!(started and !s.paused and client != null)) continue;
        const t = sys.nowNs();
        if (t < start_ns + sent * std.time.ns_per_s / rate) continue;
        // Far behind (the computer was busy): what was missed is skipped.
        if (t - (start_ns + sent * std.time.ns_per_s / rate) > 200 * std.time.ns_per_ms) {
            start_ns = t;
            sent = 0;
            late += 1;
        }
        behind_max = @max(behind_max, t - (start_ns + sent * std.time.ns_per_s / rate));
        // What waits to go over the air: the bitrate follows it.
        var room: i32 = 0;
        _ = linux.ioctl(st.transport, linux.T.IOCOUTQ, @intFromPtr(&room));
        const waiting = link.waiting(sndbuf - room);
        enc.bitpool = link.bitpool(enc.bitpool, waiting, t);
        const per_packet: usize = std.math.clamp((st.mtu - header_len) / enc.frameLen(), 1, 15);
        var packet: [4096]u8 = undefined;
        var len: usize = header_len;
        for (0..per_packet) |_| {
            const frames = pcm.take(client.?);
            if (pcm.short) short += 1;
            len += enc.encode(frames, packet[len..]);
        }
        packet[0] = 0x80;
        packet[1] = 96;
        std.mem.writeInt(u16, packet[2..4], seq, .big);
        std.mem.writeInt(u32, packet[4..8], timestamp, .big);
        std.mem.writeInt(u32, packet[8..12], 1, .big);
        packet[12] = @intCast(per_packet);
        // Far behind over the air: dropped, so the device catches up
        // rather than falling further behind (as is one the channel has
        // no room for).
        const rc = if (waiting > link.drop_at) @as(usize, @bitCast(@as(isize, -@as(isize, @intFromEnum(linux.E.AGAIN))))) else linux.sendto(st.transport, &packet, len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
        packets += 1;
        if (waiting == 0 and linux.errno(rc) == .SUCCESS) {
            var after: i32 = 0;
            _ = linux.ioctl(st.transport, linux.T.IOCOUTQ, @intFromPtr(&after));
            link.measured(room - after);
        }
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .AGAIN => unsent += 1,
            else => |e| {
                if (unsent == 0) print(sys.log_warning ++ "dazzle: bluetooth: {f}: cannot send a packet of {d} bytes ({s})\n", .{ a, len, @tagName(e) });
                unsent += 1;
            },
        }
        seq +%= 1;
        timestamp +%= @intCast(per_packet * sbc.frame_samples);
        sent += per_packet * sbc.frame_samples;
    }
}

/// The least bitpool the bitrate is lowered to (about 170 kbit/s at
/// 48 kHz stereo).
const lowest_bitpool = 24;

/// How the link to the device keeps up: the bitpool lowered while packets
/// wait to go over the air (the radio is busy, or the device far), and
/// raised again while none do.
const Link = struct {
    top: u8,
    bottom: u8,
    /// A packet's size in the send buffer (the kernel counts more than
    /// its bytes), as last measured.
    packet_size: i32 = 1500,
    last_change: u64 = 0,
    clear_since: ?u64 = null,
    /// Since started.
    lowest: u8 = 255,
    most_waiting: usize = 0,

    /// Waiting packets (each about 13 ms of sound) past which it is
    /// lowered, and one is dropped: what waits is heard that much later.
    lower_at: usize = 3,
    drop_at: usize = 15,

    /// For smooth sound (music), up to about 200 ms may wait for a busy
    /// radio; for low latency (an instrument played), about 50 ms, and
    /// the sound breaks up a moment rather than being heard late.
    fn setLatency(l: *Link, latency: audio.stream.Latency) void {
        switch (latency) {
            .smooth => {
                l.lower_at = 3;
                l.drop_at = 15;
            },
            .low => {
                l.lower_at = 1;
                l.drop_at = 3;
            },
        }
    }

    fn measured(l: *Link, size: i32) void {
        if (size > 0) l.packet_size = size;
    }

    fn waiting(l: *Link, bytes: i32) usize {
        const n: usize = if (bytes <= 0) 0 else @intCast(@divTrunc(bytes, l.packet_size));
        l.most_waiting = @max(l.most_waiting, n);
        return n;
    }

    /// The bitpool for the next packet, from the one before and the packets waiting.
    fn bitpool(l: *Link, current: u8, n_waiting: usize, now: u64) u8 {
        var b = current;
        if (n_waiting > l.lower_at) {
            l.clear_since = null;
            if (now -| l.last_change >= 200 * std.time.ns_per_ms) {
                b = @max(l.bottom, current -| 4);
                l.last_change = now;
            }
        } else if (n_waiting == 0) {
            const since = l.clear_since orelse now;
            l.clear_since = since;
            if (now - since >= 3 * std.time.ns_per_s and now -| l.last_change >= std.time.ns_per_s) {
                b = @min(l.top, current + 2);
                l.last_change = now;
            }
        }
        l.lowest = @min(l.lowest, b);
        return b;
    }
};

/// The latency the sound manager says, first on its connection (smooth,
/// if it says nothing).
fn readLatency(fd: linux.fd_t) audio.stream.Latency {
    var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    if (linux.poll(&pfd, 1, 500) != 1) return .smooth;
    var b: [1]u8 = undefined;
    const rc = linux.read(fd, &b, 1);
    if (linux.errno(rc) != .SUCCESS or rc != 1) return .smooth;
    return std.enums.fromInt(audio.stream.Latency, b[0]) orelse .smooth;
}

/// What the sound manager has sent, a frame's samples at a time.
const Pcm = struct {
    frames: [sbc.frame_samples][2]i16 = undefined,
    bytes: [sbc.frame_samples * 4]u8 = undefined,
    have: usize = 0,
    /// The last frame taken was short (padded with silence).
    short: bool = false,

    /// The next 128 samples (silence for any not yet sent).
    fn take(p: *Pcm, fd: linux.fd_t) *const [sbc.frame_samples][2]i16 {
        while (p.have < p.bytes.len) {
            const rc = linux.read(fd, p.bytes[p.have..].ptr, p.bytes.len - p.have);
            if (linux.errno(rc) != .SUCCESS or rc == 0) break;
            p.have += rc;
        }
        const n = p.have / 4;
        p.short = n < sbc.frame_samples;
        for (p.frames[0..n], 0..) |*f, i| f.* = .{
            std.mem.readInt(i16, p.bytes[4 * i ..][0..2], .little),
            std.mem.readInt(i16, p.bytes[4 * i + 2 ..][0..2], .little),
        };
        @memset(p.frames[n..], .{ 0, 0 });
        const rest = p.have - 4 * n;
        std.mem.copyForwards(u8, p.bytes[0..rest], p.bytes[4 * n ..][0..rest]);
        p.have = rest;
        return &p.frames;
    }
};

/// The socket the sound manager plays to, and the device's name beside it.
fn listen(name: []const u8) !linux.fd_t {
    const fd: linux.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)));
    errdefer sys.close(fd);
    _ = linux.unlink(audio.bluetooth_socket);
    var addr: linux.sockaddr.un = .{ .path = @splat(0) };
    @memcpy(addr.path[0..audio.bluetooth_socket.len], audio.bluetooth_socket);
    _ = try sys.check(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
    _ = linux.chown(audio.bluetooth_socket, sys.user.uid, sys.user.gid);
    _ = linux.fchmodat(linux.AT.FDCWD, audio.bluetooth_socket, 0o600);
    _ = try sys.check(linux.listen(fd, 2));
    const nf = sys.check(linux.open(audio.bluetooth_name_file, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644)) catch return fd;
    defer sys.close(@intCast(nf));
    _ = linux.write(@intCast(nf), name.ptr, name.len);
    return fd;
}

const testing = std.testing;

test "a device's end points, and the SBC it takes" {
    var out: [4]Sep = undefined;
    // An audio sink (SEID 1), and one in use (SEID 2).
    const seps = parseSeps(&.{ 1 << 2, 0x08, 2 << 2 | 0x02, 0x08 }, &out);
    try testing.expectEqual(@as(usize, 2), seps.len);
    try testing.expect(seps[0].sink and seps[0].audio and !seps[0].in_use);
    try testing.expect(seps[1].in_use);
    // Capabilities: media transport, then SBC taking everything, bitpool 2 to 53.
    const caps = [_]u8{ 1, 0, 7, 6, 0, 0, 0xff, 0xff, 2, 53 };
    const c = SbcConfig.choose(sbcCaps(&caps).?).?;
    try testing.expectEqual(sbc.Rate.@"48000", c.rate);
    try testing.expectEqual(sbc.Mode.stereo, c.mode);
    try testing.expectEqualSlices(u8, &.{ 0x12, 0x15, 2, 53 }, &c.bytes());
    // Only 44.1 kHz, and at most bitpool 35.
    const d = SbcConfig.choose(.{ 0x2f, 0xff, 2, 35 }).?;
    try testing.expectEqual(sbc.Rate.@"44100", d.rate);
    try testing.expectEqual(@as(u8, 35), d.bitpool);
    // Not 16 blocks: not taken.
    try testing.expect(SbcConfig.choose(.{ 0xff, 0xef, 2, 53 }) == null);
}

test "the bitpool follows the link: down while packets wait, up again while none do" {
    const ms = std.time.ns_per_ms;
    var l: Link = .{ .top = 53, .bottom = 24 };
    try testing.expectEqual(@as(u8, 53), l.bitpool(53, 0, 1000 * ms));
    // Backed up: lowered, but not again within 200 ms.
    try testing.expectEqual(@as(u8, 49), l.bitpool(53, 5, 2000 * ms));
    try testing.expectEqual(@as(u8, 49), l.bitpool(49, 5, 2100 * ms));
    try testing.expectEqual(@as(u8, 45), l.bitpool(49, 5, 2200 * ms));
    // Never below the bottom.
    var b: u8 = 45;
    var t: u64 = 2400 * ms;
    while (t < 10_000 * ms) : (t += 200 * ms) b = l.bitpool(b, 20, t);
    try testing.expectEqual(@as(u8, 24), b);
    // Clear: raised after 3 seconds, then a step a second, up to the top.
    try testing.expectEqual(@as(u8, 24), l.bitpool(24, 0, 11_000 * ms));
    try testing.expectEqual(@as(u8, 24), l.bitpool(24, 0, 13_000 * ms));
    try testing.expectEqual(@as(u8, 26), l.bitpool(24, 0, 14_000 * ms));
    try testing.expectEqual(@as(u8, 26), l.bitpool(26, 0, 14_500 * ms));
    try testing.expectEqual(@as(u8, 28), l.bitpool(26, 0, 15_000 * ms));
    try testing.expectEqual(@as(u8, 24), l.lowest);
    // Measured in packets of the size last seen.
    l.measured(2000);
    try testing.expectEqual(@as(usize, 3), l.waiting(7000));
    try testing.expectEqual(@as(usize, 0), l.waiting(-5));
}

test "for low latency, fewer packets wait before one is dropped" {
    var l: Link = .{ .top = 53, .bottom = 24 };
    try testing.expectEqual(@as(usize, 15), l.drop_at);
    l.setLatency(.low);
    try testing.expectEqual(@as(usize, 3), l.drop_at);
    // Two waiting: lowered for low latency, not for smooth sound.
    try testing.expectEqual(@as(u8, 49), l.bitpool(53, 2, 1000 * std.time.ns_per_ms));
    l.setLatency(.smooth);
    try testing.expectEqual(@as(u8, 49), l.bitpool(49, 2, 2000 * std.time.ns_per_ms));
}

test "a device's capabilities: whether it can say how late it plays" {
    const caps = [_]u8{ media_transport, 0, media_codec, 6, 0, codec_sbc, 0xff, 0xff, 2, 53, delay_reporting, 0 };
    try testing.expect(hasCategory(&caps, delay_reporting));
    try testing.expect(!hasCategory(caps[0..10], delay_reporting));
    try testing.expectEqual([4]u8{ 0xff, 0xff, 2, 53 }, sbcCaps(&caps).?);
}
