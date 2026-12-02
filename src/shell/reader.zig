//! The screen reader (see `sys.reader`): while it is on, it says what the
//! apps tell it (what has the focus in the front window, what changes in
//! it, what they announce), and the window's title when another comes to
//! the front. It speaks with the speech service (`sys.speech`), in the
//! system's language, and plays what it says itself. Super+Alt+S turns it
//! on and off.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const audio = @import("audio");
const locale = @import("locale");
const server_mod = @import("server.zig");

const proto = sys.reader;
const speech = sys.speech;
const print = sys.print;

/// The apps heard at once.
const max_clients = 8;
/// The files it is woken by: its socket, the apps', and the speech
/// service.
pub const max_fds = 1 + max_clients + 1;

const Client = struct {
    fd: linux.fd_t,
    pid: ?linux.pid_t,
    buf: [proto.max_line]u8 = undefined,
    len: usize = 0,
};

pub const Reader = struct {
    gpa: std.mem.Allocator,
    on: bool,
    listener: ?linux.fd_t = null,
    clients: [max_clients]?Client = @splat(null),
    speech: ?speech.Client = null,
    /// The language the service was asked to speak.
    language: ?locale.Language = null,
    /// What is being said, as a WAV: its samples as they come, then the
    /// header, once they all have, to be played.
    wav: std.ArrayList(u8) = .empty,
    hearing: bool = false,
    /// "say"s stopped by later ones, whose "done" is still to come.
    stale: u32 = 0,
    player: ?audio.Player = null,
    /// What is to be said after what is being said.
    queue: std.ArrayList([]u8) = .empty,
    /// The windows that have been at the front (their titles are said
    /// when they come back to it; a window come says its own).
    seen: [16]?*const anyopaque = @splat(null),
    top: ?*const anyopaque = null,
    /// What it last asked to be said (for remote control's /status).
    said_buf: [256]u8 = undefined,
    said_len: usize = 0,

    /// It listens (unless `listen` is false: the shell run elsewhere).
    pub fn init(gpa: std.mem.Allocator, listen: bool) Reader {
        var r: Reader = .{ .gpa = gpa, .on = proto.load() };
        if (listen) r.listener = sys.shell.listen(proto.socket_path) catch |err| blk: {
            print(sys.log_warning ++ "dazzle-shell: cannot listen on {s}: {s}\n", .{ proto.socket_path, @errorName(err) });
            break :blk null;
        };
        return r;
    }

    pub fn deinit(r: *Reader) void {
        r.stop();
        if (r.speech) |*c| c.close();
        for (&r.clients) |*slot| if (slot.*) |c| {
            sys.close(c.fd);
            slot.* = null;
        };
        if (r.listener) |fd| sys.close(fd);
        r.wav.deinit(r.gpa);
        r.queue.deinit(r.gpa);
    }

    /// Turns it on, or off, saying so.
    pub fn toggle(r: *Reader) void {
        r.on = !r.on;
        proto.save(r.on);
        print("dazzle-shell: screen reader {s}\n", .{if (r.on) "on" else "off"});
        r.speak(if (r.on) locale.text("Screen reader on") else locale.text("Screen reader off"), .interrupt);
    }

    /// Its files to wait on, in `out`; how many.
    pub fn pollFds(r: *const Reader, out: []linux.pollfd) usize {
        var n: usize = 0;
        const add = struct {
            fn f(o: []linux.pollfd, i: *usize, fd: ?linux.fd_t) void {
                o[i.*] = .{ .fd = fd orelse -1, .events = linux.POLL.IN, .revents = 0 };
                i.* += 1;
            }
        }.f;
        add(out, &n, r.listener);
        for (r.clients) |c| add(out, &n, if (c) |x| x.fd else null);
        add(out, &n, if (r.speech) |c| c.fd else null);
        return n;
    }

    /// Takes what the apps and the speech service have sent (as `fds`,
    /// from `pollFds`, say), with `server` to tell which app is in front.
    pub fn service(r: *Reader, fds: []const linux.pollfd, server: *const server_mod.Server) void {
        if (fds[0].revents != 0) r.accept();
        for (&r.clients, fds[1..][0..max_clients]) |*slot, f| {
            if (f.revents == 0) continue;
            const c = if (slot.*) |*c| c else continue;
            if (!r.read(c, server)) {
                sys.close(c.fd);
                slot.* = null;
            }
        }
        if (fds[1 + max_clients].revents != 0) r.hear();
    }

    /// When it is next to be stepped (while it plays).
    pub fn wakeAt(r: *const Reader, now: u64) ?u64 {
        return if (r.player != null) now + 16 * std.time.ns_per_ms else null;
    }

    /// Plays on, and says what is next once it has played.
    pub fn step(r: *Reader, now: u64) void {
        const p = if (r.player) |*p| p else return;
        if (p.step(@intCast(now)) != null) return;
        r.stopPlaying();
        r.next();
    }

    /// Says the title of the window come to the front (`top`, the server's
    /// top window), if it has been there before (one come says its own).
    pub fn follow(r: *Reader, top: ?*const server_mod.Toplevel) void {
        const key: ?*const anyopaque = if (top) |t| t else null;
        if (key == r.top) return;
        r.top = key;
        const t = top orelse return;
        for (r.seen) |s| if (s == key) {
            r.speak(t.title(), .interrupt);
            return;
        };
        std.mem.copyBackwards(?*const anyopaque, r.seen[1..], r.seen[0 .. r.seen.len - 1]);
        r.seen[0] = key;
    }

    fn accept(r: *Reader) void {
        const l = r.listener orelse return;
        const rc = linux.accept4(l, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: linux.fd_t = @intCast(rc);
        for (&r.clients) |*slot| if (slot.* == null) {
            slot.* = .{ .fd = fd, .pid = server_mod.peerPid(fd) };
            return;
        };
        sys.close(fd);
    }

    /// Reads what `c` sent, and says it; false once it has gone.
    fn read(r: *Reader, c: *Client, server: *const server_mod.Server) bool {
        const rc = linux.read(c.fd, c.buf[c.len..].ptr, c.buf.len - c.len);
        switch (linux.errno(rc)) {
            .SUCCESS => if (rc == 0) return false,
            .AGAIN, .INTR => return true,
            else => return false,
        }
        c.len += rc;
        var start: usize = 0;
        while (std.mem.indexOfScalarPos(u8, c.buf[0..c.len], start, '\n')) |end| : (start = end + 1) {
            const m = proto.Message.parse(c.buf[start..end]) orelse continue;
            // What the focus does is heard from the app in front (or one
            // whose window is still to be shown: just opened).
            if (m.kind == .interrupt) if (c.pid) |pid| {
                if (server.topPid() != pid and server.hasWindow(pid)) continue;
            };
            r.speak(m.text, m.kind);
        }
        std.mem.copyForwards(u8, c.buf[0 .. c.len - start], c.buf[start..c.len]);
        c.len -= start;
        // A line too long for it: dropped.
        if (c.len == c.buf.len) c.len = 0;
        return true;
    }

    /// Says `text`: at once, or after what is being said.
    fn speak(r: *Reader, text: []const u8, kind: proto.Kind) void {
        if (!r.on and !std.mem.eql(u8, text, locale.text("Screen reader off"))) return;
        switch (kind) {
            .interrupt => {
                for (r.queue.items) |q| r.gpa.free(q);
                r.queue.clearRetainingCapacity();
                r.stop();
                r.say(text);
            },
            .queue => if (r.hearing or r.player != null) {
                const copy = r.gpa.dupe(u8, text) catch return;
                r.queue.append(r.gpa, copy) catch r.gpa.free(copy);
            } else r.say(text),
        }
    }

    /// Stops what is being said (and what is coming of it).
    fn stop(r: *Reader) void {
        r.stopPlaying();
        if (r.hearing) {
            r.hearing = false;
            r.stale += 1;
            if (r.speech) |*c| c.stop() catch {};
        }
    }

    fn stopPlaying(r: *Reader) void {
        if (r.player) |*p| p.close();
        r.player = null;
    }

    /// What is queued, said.
    fn next(r: *Reader) void {
        if (r.queue.items.len == 0) return;
        const text = r.queue.orderedRemove(0);
        defer r.gpa.free(text);
        r.say(text);
    }

    /// What it last said (for testing, from another computer).
    pub fn lastSaid(r: *const Reader) []const u8 {
        return r.said_buf[0..r.said_len];
    }

    /// Asks the speech service to say `text`.
    fn say(r: *Reader, text: []const u8) void {
        r.said_len = @min(text.len, r.said_buf.len);
        @memcpy(r.said_buf[0..r.said_len], text[0..r.said_len]);
        const c = r.connected() orelse return;
        if (r.language != locale.current) {
            if (speech.voiceFor(locale.current.code())) |voice| c.language(voice) catch {};
            r.language = locale.current;
        }
        c.say(text) catch |err| return r.lost(err);
        r.hearing = true;
        r.wav.clearRetainingCapacity();
        r.wav.appendNTimes(r.gpa, 0, 44) catch {};
    }

    fn connected(r: *Reader) ?*speech.Client {
        if (r.speech == null) {
            r.speech = speech.Client.connect() catch |err| {
                print(sys.log_warning ++ "dazzle-shell: screen reader: no speech ({s})\n", .{@errorName(err)});
                return null;
            };
            r.language = null;
            r.stale = 0;
        }
        return &r.speech.?;
    }

    fn lost(r: *Reader, err: anyerror) void {
        print(sys.log_warning ++ "dazzle-shell: screen reader: lost speech ({s})\n", .{@errorName(err)});
        if (r.speech) |*c| c.close();
        r.speech = null;
        r.hearing = false;
        r.stale = 0;
    }

    /// Takes what the speech service has said, and plays it once it is
    /// all there.
    fn hear(r: *Reader) void {
        const c = if (r.speech) |*c| c else return;
        var samples: [1024]i16 = undefined;
        while (true) {
            const event = (c.next(&samples) catch |err| return r.lost(err)) orelse return;
            switch (event) {
                .audio => |got| if (r.hearing and r.stale == 0) {
                    for (got) |s| r.wav.appendSlice(r.gpa, &std.mem.toBytes(std.mem.nativeToLittle(i16, s))) catch {};
                },
                .done => if (r.stale > 0) {
                    r.stale -= 1;
                } else if (r.hearing) {
                    r.hearing = false;
                    r.play();
                },
                .ok, .unavailable => {},
            }
        }
    }

    fn play(r: *Reader) void {
        const frames: u32 = @intCast((r.wav.items.len - 44) / 2);
        if (frames == 0) return r.next();
        audio.wav.writePcm16Header(r.wav.items[0..44], speech.sample_rate, 1, frames);
        r.player = audio.Player.openMemory(r.wav.items);
        if (r.player == null) r.next();
    }
};
