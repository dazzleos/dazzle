//! The sound manager (see the audio module's stream.zig): the one program
//! that opens the sound card. Apps each send it a stream; it mixes them
//! (each made the card's rate), at the volume the sound settings say, on
//! the output they choose, a period at a time as the card takes it. It
//! runs as the Dazzle user, keeping only the right to run in real time,
//! so that it is not late with the next period while the computer is
//! busy; the card's buffer is short (a few periods of 10 ms), so what an
//! app plays is heard at once.
//!
//! The card is opened when a stream starts, and let go a few seconds
//! after the last ends.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const audio = @import("audio");

const alsa = audio.alsa;
const mixer = audio.mixer;
const print = sys.print;

const max_clients = 16;
/// The card's buffer: periods of `period_ms`, `periods` of them.
const timing: alsa.PcmOutput.Timing = .{ .period_ms = 10, .periods = 3 };
/// The rate asked of the card.
const card_rate = 48000;
/// How long the card is kept with no streams.
const idle_ns = 3 * std.time.ns_per_s;
/// How often the settings are read again.
const settings_ns = 500 * std.time.ns_per_ms;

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

const Client = struct {
    fd: linux.fd_t,
    /// Its "play" line, until it has come.
    line: [audio.stream.max_line]u8 = undefined,
    line_len: usize = 0,
    playing: bool = false,
    source: mixer.Source = .{ .rate = card_rate },
    /// The bytes of a frame read in part.
    partial: [4]u8 = undefined,
    partial_len: usize = 0,
    /// It hung up: once what it sent is played, it goes.
    gone: bool = false,
    /// It had enough for the last period (one it has not now is a gap).
    flowing: bool = false,
};

const Manager = struct {
    listener: linux.fd_t = -1,
    clients: [max_clients]?*Client = @splat(null),
    out: ?alsa.PcmOutput = null,
    settings: audio.Settings = .{},
    settings_at: u64 = 0,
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
        m.listener = try listen(audio.stream.socket_path);
        m.settings = audio.loadSettings();
        m.settings_at = sys.nowNs();
        while (true) {
            var fds: [2 + max_clients]linux.pollfd = undefined;
            fds[0] = .{ .fd = m.listener, .events = linux.POLL.IN, .revents = 0 };
            fds[1] = .{ .fd = if (m.out) |o| o.fd else -1, .events = linux.POLL.OUT, .revents = 0 };
            for (m.clients, fds[2..]) |client, *f| {
                f.* = .{ .fd = -1, .events = linux.POLL.IN, .revents = 0 };
                const c = client orelse continue;
                // Read while there is room for what it sends: otherwise it
                // waits, its socket full.
                if (!c.gone and (!c.playing or c.source.room() > 0)) f.fd = c.fd;
            }
            const now = sys.nowNs();
            var timeout: i32 = @intCast(settings_ns / std.time.ns_per_ms);
            if (m.out == null and m.anyPlaying()) timeout = if (m.failed_at) |t| @intCast((t + std.time.ns_per_s -| now) / std.time.ns_per_ms + 1) else 0;
            if (m.quiet_since) |t| timeout = @min(timeout, @as(i32, @intCast((t + idle_ns -| now) / std.time.ns_per_ms + 1)));
            _ = linux.poll(&fds, fds.len, timeout);

            if (fds[0].revents != 0) m.accept();
            for (&m.clients, fds[2..]) |*slot, f| {
                const c = slot.* orelse continue;
                if (f.revents != 0) m.read(c);
            }
            m.followSettings();
            if (m.out == null and m.anyPlaying()) {
                if (m.failed_at) |t| {
                    if (sys.nowNs() - t >= std.time.ns_per_s) m.openCard();
                } else m.openCard();
            }
            // The card gone (a USB one pulled out): opened again when it
            // is next wanted.
            if (fds[1].revents & (linux.POLL.ERR | linux.POLL.HUP | linux.POLL.NVAL) != 0) {
                print(sys.log_warning ++ "dazzle: sound: the card went\n", .{});
                m.closeCard();
            } else if (m.out != null and fds[1].revents != 0) m.fill();
            m.dropGone();
            m.letGo();
        }
    }

    fn anyPlaying(m: *const Manager) bool {
        for (m.clients) |client| if (client) |c| if (c.playing) return true;
        return false;
    }

    fn accept(m: *Manager) void {
        const rc = linux.accept4(m.listener, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: linux.fd_t = @intCast(rc);
        for (&m.clients) |*slot| if (slot.* == null) {
            const c = std.heap.page_allocator.create(Client) catch break;
            c.* = .{ .fd = fd };
            slot.* = c;
            return;
        };
        sys.close(fd);
    }

    /// Takes what `c` has sent.
    fn read(m: *Manager, c: *Client) void {
        if (!c.playing) {
            const rc = linux.read(c.fd, c.line[c.line_len..].ptr, 1);
            if (linux.errno(rc) != .SUCCESS or rc == 0) {
                c.gone = true;
                return;
            }
            c.line_len += 1;
            if (c.line[c.line_len - 1] != '\n') {
                if (c.line_len == c.line.len) c.gone = true;
                return;
            }
            const rate = audio.stream.parsePlay(c.line[0..c.line_len]) orelse {
                c.gone = true;
                return;
            };
            c.source = .{ .rate = rate };
            c.playing = true;
            m.quiet_since = null;
            return;
        }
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
        for (&m.clients) |*slot| {
            const c = slot.* orelse continue;
            if (!c.gone or (c.playing and c.source.len > 0 and m.out != null)) continue;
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
        var out = alsa.PcmOutput.openWith(dev.card, dev.pcm_device, card_rate, timing) orelse {
            if (m.failed_at == null) print(sys.log_warning ++ "dazzle: sound: cannot open {s}\n", .{dev.id()});
            m.failed_at = sys.nowNs();
            return;
        };
        m.failed_at = null;
        out.hw_volume = alsa.setCardVolume(dev.card, m.settings.volume, m.settings.muted);
        print("dazzle: sound: playing on {s} at {d} Hz, {d} frames a period, {d} in all\n", .{ dev.id(), out.rate, out.period_frames, out.buffer_frames });
        m.out = out;
        m.pending_len = 0;
        m.pending_pos = 0;
    }

    fn closeCard(m: *Manager) void {
        if (m.out) |*o| {
            print("dazzle: sound: let go of the card after {d} periods ({d} gaps in streams, {d} underruns)\n", .{ m.periods, m.gaps, o.underruns });
            o.close();
        }
        m.periods = 0;
        m.gaps = 0;
        m.out = null;
        m.quiet_since = null;
    }

    /// The settings read again: a new volume set, another output used.
    fn followSettings(m: *Manager) void {
        const now = sys.nowNs();
        if (now - m.settings_at < settings_ns) return;
        m.settings_at = now;
        const s = audio.loadSettings();
        if (s.eql(&m.settings)) return;
        const moved = !std.mem.eql(u8, s.output(), m.settings.output());
        m.settings = s;
        if (moved) {
            m.closeCard();
        } else if (m.out) |*o| {
            o.hw_volume = alsa.setCardVolume(o.card, s.volume, s.muted);
        }
    }

    /// Gives the card as much as it takes: a period mixed at a time.
    fn fill(m: *Manager) void {
        const out = &(m.out orelse return);
        while (true) {
            if (m.pending_pos == m.pending_len) m.mix(@min(out.period_frames, m.pending.len), out.rate);
            const written = out.writeStereoFrames(m.pending[m.pending_pos..m.pending_len], m.settings.volume, m.settings.muted);
            m.pending_pos += written;
            if (m.pending_pos < m.pending_len) return;
        }
    }

    /// A period of the streams, mixed (silence where they have nothing).
    fn mix(m: *Manager, frames: usize, rate: u32) void {
        var sum: [2048][2]i32 = undefined;
        @memset(sum[0..frames], .{ 0, 0 });
        for (m.clients) |client| {
            const c = client orelse continue;
            if (!c.playing) continue;
            // What it has sent since, taken first: the card may take
            // periods one after another, faster than poll says it has more.
            m.read(c);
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

/// A socket listening at `path` (replacing what was there).
fn listen(path: [:0]const u8) !linux.fd_t {
    var addr: linux.sockaddr.un = .{ .path = @splat(0) };
    @memcpy(addr.path[0..path.len], path);
    _ = linux.unlink(path);
    const fd: linux.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)));
    _ = try sys.check(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
    _ = try sys.check(linux.listen(fd, 8));
    return fd;
}
