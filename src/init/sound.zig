//! The sound manager (see the audio module's stream.zig): the one program
//! that opens the sound card. Apps each ask it for a stream (a socket
//! pair: it keeps one end, and answers with the other); it mixes them
//! (each made the card's rate), at the volume the sound settings say, on
//! the output they choose, a period at a time as the card takes it. It
//! runs as the Dazzle user, keeping only the right to run in real time,
//! so that it is not late with the next period while the computer is
//! busy; the card's buffer is short (a few periods of 10 ms), so what an
//! app plays is heard at once.
//!
//! The card is opened when a stream starts, and let go a few seconds
//! after the last ends.
//!
//! It keeps the sound settings: the shell and Settings change them by
//! asking it ("set"), and hear them as they change (its "settings"
//! topic), so that each shows what the other did.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const audio = @import("audio");

const alsa = audio.alsa;
const mixer = audio.mixer;
const print = sys.print;

const stream = audio.stream;

const max_streams = 16;
/// The card's buffer: periods of `period_ms`, `periods` of them.
const timing: alsa.PcmOutput.Timing = .{ .period_ms = 10, .periods = 3 };
/// The rate asked of the card.
const card_rate = 48000;
/// How long the card is kept with no streams.
const idle_ns = 3 * std.time.ns_per_s;
/// More turns of the loop in a second than this, and it is slowed (it
/// takes a period at least every 10 ms, and a few calls between).
const max_turns = 1000;
/// How often it looks for Bluetooth headphones or a speaker come.
const bluetooth_ns = 500 * std.time.ns_per_ms;
/// How long the settings are changed for before they are kept (the volume
/// slider dragged writes them once, after).
const save_ns = std.time.ns_per_s;

/// Starts it; its PID, or null if it could not be started.
pub fn start() ?linux.pid_t {
    const rc = linux.fork();
    switch (linux.errno(rc)) {
        .SUCCESS => if (rc != 0) return @intCast(rc),
        else => |e| {
            print(sys.log_error ++ "dazzle: sound: fork failed ({s})\n", .{@tagName(e)});
            return null;
        },
    }
    sys.dropPrivilegesKeeping(&.{.sys_nice}) catch |err| {
        print(sys.log_warning ++ "dazzle: sound: cannot drop privileges ({s})\n", .{@errorName(err)});
        linux.exit(1);
    };
    // In real time: the next period is never late for others' work.
    const param: linux.sched_param = .{ .priority = 50 };
    if (linux.errno(linux.sched_setscheduler(0, .{ .mode = .FIFO }, &param)) != .SUCCESS)
        print(sys.log_warning ++ "dazzle: sound: cannot run in real time\n", .{});
    sys.ignoreBrokenPipes();
    var m: Manager = .{};
    m.run() catch |err| print(sys.log_error ++ "dazzle: sound: {s}\n", .{@errorName(err)});
    linux.exit(1);
}

/// A stream: the manager's end of its socket, and what has come.
const Stream = struct {
    fd: linux.fd_t,
    source: mixer.Source,
    latency: stream.Latency = .smooth,
    /// The bytes of a frame read in part.
    partial: [4]u8 = undefined,
    partial_len: usize = 0,
    /// It hung up: once what it sent is played, it goes.
    gone: bool = false,
    /// It had enough for the last period (one it has not now is a gap).
    flowing: bool = false,
};

/// Where the sound goes: a sound card, or Bluetooth headphones or a
/// speaker (through the process playing to them, which takes it as fast
/// as it is played: its socket's buffer is the card's).
const Output = union(enum) {
    card: alsa.PcmOutput,
    bluetooth: Bluetooth,

    fn fd(o: *const Output) linux.fd_t {
        return switch (o.*) {
            .card => |c| c.fd,
            .bluetooth => |b| b.fd,
        };
    }

    fn rate(o: *const Output) u32 {
        return switch (o.*) {
            .card => |c| c.rate,
            .bluetooth => |b| b.rate,
        };
    }

    fn periodFrames(o: *const Output) usize {
        return switch (o.*) {
            .card => |c| c.period_frames,
            .bluetooth => Bluetooth.period_frames,
        };
    }

    fn write(o: *Output, frames: []const [2]i16, volume: u8, muted: bool) usize {
        return switch (o.*) {
            .card => |*c| c.writeStereoFrames(frames, volume, muted),
            .bluetooth => |*b| b.write(frames, volume, muted),
        };
    }

    fn setVolume(o: *Output, volume: u8, muted: bool) void {
        switch (o.*) {
            .card => |*c| c.hw_volume = alsa.setCardVolume(c.card, volume, muted),
            .bluetooth => {},
        }
    }

    fn close(o: *Output) void {
        switch (o.*) {
            .card => |*c| c.close(),
            .bluetooth => |*b| sys.close(b.fd),
        }
    }
};

const Bluetooth = struct {
    fd: linux.fd_t,
    rate: u32,
    /// How soon what is sent must be heard (as the streams ask): said to
    /// the process playing to the device, which keeps what waits to go
    /// over the air short for `.low`.
    latency: stream.Latency,
    /// The rest of a frame sent in part (sent before any more).
    tail: [4]u8 = undefined,
    tail_len: usize = 0,
    /// It failed (not only full): let go.
    broken: bool = false,

    const period_frames = 480;
    /// What may wait in the socket: about 40 ms (the kernel counts more
    /// than the bytes themselves), or half that for low latency.
    const buffer_bytes = 8192;

    fn open(latency: stream.Latency) ?Bluetooth {
        const fd = sys.ipc.connectTo(audio.bluetooth_socket) catch return null;
        // The rate it plays at, said first.
        var r: [4]u8 = undefined;
        var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        const rc = if (linux.poll(&pfd, 1, 2000) == 1) linux.read(fd, &r, 4) else 0;
        if (linux.errno(rc) != .SUCCESS or rc != 4) {
            sys.close(fd);
            return null;
        }
        const size: i32 = if (latency == .low) buffer_bytes / 2 else buffer_bytes;
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.SNDBUF, std.mem.asBytes(&size), @sizeOf(i32));
        _ = linux.shutdown(fd, linux.SHUT.RD);
        const rate = std.mem.readInt(u32, &r, .little);
        // The latency, said before the sound.
        const said = linux.sendto(fd, &[1]u8{@intFromEnum(latency)}, 1, linux.MSG.NOSIGNAL, null, 0);
        if (rate < 8000 or rate > 96000 or linux.errno(said) != .SUCCESS) {
            sys.close(fd);
            return null;
        }
        return .{ .fd = fd, .rate = rate, .latency = latency };
    }

    /// As many of `frames` as the socket takes, at `volume` (whole frames).
    fn write(b: *Bluetooth, frames: []const [2]i16, volume: u8, muted: bool) usize {
        var bytes: [period_frames * 4]u8 = undefined;
        const n: usize = @min(frames.len, period_frames);
        const scale: i32 = if (muted) 0 else @min(@as(i32, volume), 100);
        for (frames[0..n], 0..) |f, i| {
            std.mem.writeInt(i16, bytes[4 * i ..][0..2], @intCast(@divTrunc(@as(i32, f[0]) * scale, 100)), .little);
            std.mem.writeInt(i16, bytes[4 * i + 2 ..][0..2], @intCast(@divTrunc(@as(i32, f[1]) * scale, 100)), .little);
        }
        if (b.tail_len > 0) {
            const rc = linux.sendto(b.fd, &b.tail, b.tail_len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
            if (linux.errno(rc) != .SUCCESS) return b.failed(linux.errno(rc));
            std.mem.copyForwards(u8, b.tail[0 .. b.tail_len - rc], b.tail[rc..b.tail_len]);
            b.tail_len -= rc;
            if (b.tail_len > 0) return 0;
        }
        const rc = linux.sendto(b.fd, &bytes, 4 * n, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
        if (linux.errno(rc) != .SUCCESS) return b.failed(linux.errno(rc));
        // A frame sent in part: the rest kept, to go first next time.
        const whole = rc / 4;
        if (rc % 4 == 0) return whole;
        b.tail_len = 4 - rc % 4;
        @memcpy(b.tail[0..b.tail_len], bytes[rc..][0..b.tail_len]);
        return whole + 1;
    }

    /// Nothing written: full (it waits), or broken.
    fn failed(b: *Bluetooth, e: linux.E) usize {
        if (e == .AGAIN or e == .INTR) return 0;
        print(sys.log_warning ++ "dazzle: sound: cannot play to Bluetooth ({s})\n", .{@tagName(e)});
        b.broken = true;
        return 0;
    }
};

const Manager = struct {
    server: sys.ipc.Server = undefined,
    streams: [max_streams]?*Stream = @splat(null),
    out: ?Output = null,
    /// Whether Bluetooth headphones or a speaker were there, when last looked.
    bluetooth_there: bool = false,
    settings: audio.Settings = .{},
    /// When Bluetooth was last looked for.
    bluetooth_at: u64 = 0,
    /// When the settings changed, if not yet kept.
    changed_at: ?u64 = null,
    /// The clients told the settings (by serial): a new subscriber is
    /// told them as they are.
    told: [sys.ipc.Server.max_clients]?u32 = @splat(null),
    /// When the last stream ended (the card is let go a while after).
    quiet_since: ?u64 = null,
    /// When the card last could not be opened (tried again a second after).
    failed_at: ?u64 = null,
    /// Since the card was opened: periods given it, and gaps in streams
    /// (a stream that had enough for one period, and not for the next).
    periods: u64 = 0,
    gaps: u64 = 0,
    /// A period mixed and not yet all taken by the card.
    pending: [2048][2]i16 = undefined,
    pending_pos: usize = 0,
    pending_len: usize = 0,

    fn run(m: *Manager) !void {
        m.server = try sys.ipc.Server.listen(std.heap.page_allocator, stream.socket_path, stream.service, 0o600);
        m.settings = audio.loadSettings();
        m.bluetooth_at = sys.nowNs();
        const ipc_fds = 1 + sys.ipc.Server.max_clients;
        // Turns of the loop in the last second: in real time, a loop that
        // does not wait would leave nothing for the rest of the system.
        var turns: u32 = 0;
        var turns_since: u64 = sys.nowNs();
        var told = false;
        while (true) {
            turns += 1;
            const now_turn = sys.nowNs();
            if (now_turn - turns_since >= std.time.ns_per_s) {
                turns = 0;
                turns_since = now_turn;
            }
            if (turns > max_turns) _ = linux.nanosleep(&.{ .sec = 0, .nsec = 2 * std.time.ns_per_ms }, null);
            var fds: [ipc_fds + 1 + max_streams]linux.pollfd = undefined;
            _ = m.server.pollFds(fds[0..ipc_fds]);
            const card = &fds[ipc_fds];
            card.* = .{ .fd = if (m.out) |*o| o.fd() else -1, .events = linux.POLL.OUT, .revents = 0 };
            for (m.streams, fds[ipc_fds + 1 ..]) |slot, *f| {
                f.* = .{ .fd = -1, .events = linux.POLL.IN, .revents = 0 };
                const c = slot orelse continue;
                // Read while there is room for what it sends: otherwise it
                // waits, its socket full.
                if (!c.gone and c.source.room() > 0) f.fd = c.fd;
            }
            const now = sys.nowNs();
            var timeout: i32 = @intCast(bluetooth_ns / std.time.ns_per_ms);
            if (m.out == null and m.anyPlaying()) timeout = if (m.failed_at) |t| @intCast((t + std.time.ns_per_s -| now) / std.time.ns_per_ms + 1) else 0;
            if (m.quiet_since) |t| timeout = @min(timeout, @as(i32, @intCast((t + idle_ns -| now) / std.time.ns_per_ms + 1)));
            _ = linux.poll(&fds, fds.len, timeout);
            if (turns == max_turns and !told) {
                told = true;
                print(sys.log_warning ++ "dazzle: sound: the loop is not waiting ({s} output): slowed\n", .{if (m.out) |o| @tagName(o) else "no"});
            }

            m.server.ready(fds[0..ipc_fds]);
            while (m.server.next()) |call| m.called(call);
            for (&m.streams, fds[ipc_fds + 1 ..]) |*slot, f| {
                const c = slot.* orelse continue;
                if (f.revents != 0) read(c);
            }
            m.followBluetooth();
            m.followLatency();
            m.keepSettings();
            m.tellSettings();
            if (m.out == null and m.anyPlaying()) {
                if (m.failed_at) |t| {
                    if (sys.nowNs() - t >= std.time.ns_per_s) m.openCard();
                } else m.openCard();
            }
            // The card gone (a USB one pulled out): opened again when it
            // is next wanted.
            if (card.revents & (linux.POLL.ERR | linux.POLL.HUP | linux.POLL.NVAL) != 0) {
                print(sys.log_warning ++ "dazzle: sound: the card went\n", .{});
                m.closeCard();
            } else if (m.out != null and card.revents != 0) {
                m.fill();
                if (m.out.? == .bluetooth and m.out.?.bluetooth.broken) m.closeCard();
            }
            m.dropGone();
            m.letGo();
        }
    }

    /// Low if any stream asks for it.
    fn latency(m: *const Manager) stream.Latency {
        for (m.streams) |slot| if (slot) |c| if (c.latency == .low) return .low;
        return .smooth;
    }

    /// Bluetooth played to again, saying the latency the streams now ask
    /// for (the process playing to it takes the new connection in place
    /// of the old, without stopping).
    fn followLatency(m: *Manager) void {
        const o = if (m.out) |*o| o else return;
        // Nothing playing: let go of soon, not worth connecting again for.
        if (o.* != .bluetooth or !m.anyPlaying()) return;
        const wanted = m.latency();
        if (o.bluetooth.latency == wanted) return;
        const b = Bluetooth.open(wanted) orelse return;
        sys.close(o.bluetooth.fd);
        o.bluetooth = b;
        print("dazzle: sound: Bluetooth played to with {s} latency\n", .{@tagName(wanted)});
    }

    fn anyPlaying(m: *const Manager) bool {
        for (m.streams) |slot| if (slot != null) return true;
        return false;
    }

    /// A call made: "play", answered with a new stream's socket.
    fn called(m: *Manager, call: sys.ipc.Server.Call) void {
        if (std.mem.eql(u8, call.frame.name, "set")) return m.setCalled(call);
        if (!std.mem.eql(u8, call.frame.name, "play")) return m.server.fail(call, "unknown_method", "play or set");
        var scratch: [64]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&scratch);
        const play = call.frame.as(stream.Play, fba.allocator()) catch return m.server.fail(call, "bad_arguments", "a rate");
        if (!play.valid()) return m.server.fail(call, "bad_arguments", "a rate from 4000 to 192000");
        const slot = for (&m.streams) |*slot| {
            if (slot.* == null) break slot;
        } else return m.server.fail(call, "busy", "too many streams");
        var pair: [2]linux.fd_t = undefined;
        if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0, &pair)) != .SUCCESS)
            return m.server.fail(call, "failed", "no socket");
        defer sys.close(pair[1]);
        const size: i32 = stream.send_buffer;
        _ = linux.setsockopt(pair[1], linux.SOL.SOCKET, linux.SO.SNDBUF, std.mem.asBytes(&size), @sizeOf(i32));
        // Its end only sends.
        _ = linux.shutdown(pair[1], linux.SHUT.RD);
        const c = std.heap.page_allocator.create(Stream) catch {
            sys.close(pair[0]);
            return m.server.fail(call, "failed", "out of memory");
        };
        c.* = .{ .fd = pair[0], .source = .{ .rate = play.rate }, .latency = play.latency };
        slot.* = c;
        m.quiet_since = null;
        m.server.reply(call, stream.Playing{ .socket = .{ .fd = pair[1] } });
    }

    /// Takes what `c` has sent.
    fn read(c: *Stream) void {
        if (c.gone or c.source.room() == 0) return;
        var bytes: [mixer.ring_frames * 4]u8 = undefined;
        @memcpy(bytes[0..c.partial_len], c.partial[0..c.partial_len]);
        const want = c.source.room() * 4 - c.partial_len;
        const rc = linux.read(c.fd, bytes[c.partial_len..].ptr, want);
        switch (linux.errno(rc)) {
            .SUCCESS => if (rc == 0) {
                c.gone = true;
                c.source.ended = true;
                return;
            },
            .AGAIN, .INTR => return,
            else => {
                c.gone = true;
                c.source.ended = true;
                return;
            },
        }
        const have = c.partial_len + rc;
        var frames: [mixer.ring_frames][2]i16 = undefined;
        const n = have / 4;
        for (frames[0..n], 0..) |*f, i| f.* = .{
            std.mem.readInt(i16, bytes[4 * i ..][0..2], .little),
            std.mem.readInt(i16, bytes[4 * i + 2 ..][0..2], .little),
        };
        _ = c.source.push(frames[0..n]);
        c.partial_len = have - 4 * n;
        @memcpy(c.partial[0..c.partial_len], bytes[4 * n ..][0..c.partial_len]);
    }

    /// The streams that have ended, and been played, let go.
    fn dropGone(m: *Manager) void {
        for (&m.streams) |*slot| {
            const c = slot.* orelse continue;
            if (!c.gone or (c.source.len > 0 and m.out != null)) continue;
            sys.close(c.fd);
            std.heap.page_allocator.destroy(c);
            slot.* = null;
        }
        if (!m.anyPlaying() and m.quiet_since == null and m.out != null) m.quiet_since = sys.nowNs();
    }

    /// The card let go, a while after the last stream.
    fn letGo(m: *Manager) void {
        const since = m.quiet_since orelse return;
        if (m.anyPlaying()) {
            m.quiet_since = null;
            return;
        }
        if (sys.nowNs() - since < idle_ns) return;
        m.closeCard();
    }

    fn openCard(m: *Manager) void {
        const devices = audio.listDevices();
        const dev = audio.activeDevice(&devices, &m.settings) orelse {
            if (m.failed_at == null) print(sys.log_warning ++ "dazzle: sound: no sound card\n", .{});
            m.failed_at = sys.nowNs();
            return;
        };
        var out: Output = if (dev.kind == .bluetooth)
            .{ .bluetooth = Bluetooth.open(m.latency()) orelse return m.cannotOpen(&dev) }
        else
            .{ .card = alsa.PcmOutput.openWith(dev.card, dev.pcm_device, card_rate, timing) orelse return m.cannotOpen(&dev) };
        m.failed_at = null;
        out.setVolume(m.settings.volume, m.settings.muted);
        switch (out) {
            .card => |c| print("dazzle: sound: playing on {s} at {d} Hz, {d} frames a period, {d} in all\n", .{ dev.id(), c.rate, c.period_frames, c.buffer_frames }),
            .bluetooth => |b| print("dazzle: sound: playing on Bluetooth ({s}) at {d} Hz\n", .{ dev.name(), b.rate }),
        }
        m.out = out;
        m.pending_len = 0;
        m.pending_pos = 0;
    }

    fn cannotOpen(m: *Manager, dev: *const audio.Device) void {
        if (m.failed_at == null) print(sys.log_warning ++ "dazzle: sound: cannot open {s}\n", .{dev.id()});
        m.failed_at = sys.nowNs();
    }

    fn closeCard(m: *Manager) void {
        if (m.out) |*o| {
            const underruns = switch (o.*) {
                .card => |c| c.underruns,
                .bluetooth => 0,
            };
            print("dazzle: sound: let go of the card after {d} periods ({d} gaps in streams, {d} underruns)\n", .{ m.periods, m.gaps, underruns });
            o.close();
        }
        m.periods = 0;
        m.gaps = 0;
        m.out = null;
        m.quiet_since = null;
    }

    /// The settings read again: a new volume set, another output used.
    /// "set": the settings changed, by the shell or Settings only.
    fn setCalled(m: *Manager, call: sys.ipc.Server.Call) void {
        const exe = call.peer.program();
        if (!std.mem.eql(u8, exe, sys.system.shell_program) and !std.mem.eql(u8, exe, sys.system.settings_program)) {
            print("dazzle: sound: refused set from {s} (pid {d})\n", .{ exe, call.peer.pid });
            return m.server.fail(call, "denied", "");
        }
        var scratch: [64]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&scratch);
        var s = call.frame.as(audio.Settings, fba.allocator()) catch return m.server.fail(call, "bad_arguments", "the settings");
        s.volume = @min(s.volume, 100);
        s.output_len = @min(s.output_len, s.output_buf.len);
        m.change(s);
        m.server.reply(call, {});
    }

    /// Plays as `s` says from now on, and tells those listening.
    fn change(m: *Manager, s: audio.Settings) void {
        if (s.eql(&m.settings)) return;
        const moved = !std.mem.eql(u8, s.output(), m.settings.output());
        m.settings = s;
        if (moved) {
            m.closeCard();
        } else if (m.out) |*o| {
            o.setVolume(s.volume, s.muted);
        }
        if (m.changed_at == null) m.changed_at = sys.nowNs();
        m.server.publish(audio.settings_topic, m.settings);
        for (&m.told, 0..) |*t, i| t.* = if (m.server.subscribed(i, audio.settings_topic)) m.server.serial(i) else null;
    }

    /// Those just subscribed, told the settings as they are.
    fn tellSettings(m: *Manager) void {
        for (&m.told, 0..) |*t, i| {
            if (!m.server.subscribed(i, audio.settings_topic) or t.* == m.server.serial(i)) continue;
            m.server.eventTo(i, audio.settings_topic, m.settings);
            t.* = m.server.serial(i);
        }
    }

    /// The settings kept, a while after they last changed.
    fn keepSettings(m: *Manager) void {
        const at = m.changed_at orelse return;
        if (sys.nowNs() - at < save_ns) return;
        m.changed_at = null;
        audio.saveSettings(m.settings);
    }

    /// Bluetooth headphones or a speaker, come: played to, from now on.
    fn followBluetooth(m: *Manager) void {
        const now = sys.nowNs();
        if (now - m.bluetooth_at < bluetooth_ns) return;
        m.bluetooth_at = now;
        const there = linux.errno(linux.access(audio.bluetooth_socket, linux.F_OK)) == .SUCCESS;
        if (there and !m.bluetooth_there and !std.mem.eql(u8, m.settings.output(), audio.bluetooth_id)) {
            var s = m.settings;
            s.setOutput(audio.bluetooth_id);
            m.change(s);
        }
        m.bluetooth_there = there;
    }

    /// Gives the card as much as it takes: a period mixed at a time.
    fn fill(m: *Manager) void {
        const out = if (m.out) |*o| o else return;
        while (true) {
            if (m.pending_pos == m.pending_len) m.mix(@min(out.periodFrames(), m.pending.len), out.rate());
            const written = out.write(m.pending[m.pending_pos..m.pending_len], m.settings.volume, m.settings.muted);
            m.pending_pos += written;
            if (m.pending_pos < m.pending_len) return;
        }
    }

    /// A period of the streams, mixed (silence where they have nothing).
    fn mix(m: *Manager, frames: usize, rate: u32) void {
        var sum: [2048][2]i32 = undefined;
        @memset(sum[0..frames], .{ 0, 0 });
        for (m.streams) |slot| {
            const c = slot orelse continue;
            // What it has sent since, taken first: the card may take
            // periods one after another, faster than poll says it has more.
            read(c);
            const got = c.source.mixInto(sum[0..frames], rate);
            if (got == frames) {
                c.flowing = true;
            } else if (c.flowing and !c.source.ended) {
                c.flowing = false;
                m.gaps += 1;
            }
        }
        mixer.clip(sum[0..frames], &m.pending);
        m.periods += 1;
        m.pending_pos = 0;
        m.pending_len = frames;
    }
};
