//! The screen reader (see `sys.reader`): while it is on, it says what the
//! apps tell it (what has the focus in the front window, what changes in
//! it, what they announce), and the window's title when another comes to
//! the front; and, turned on, where the focus is in the front window. It
//! speaks with the speech service (`sys.speech`), in the
//! system's language, and plays what it says itself. Super+R turns it on
//! and off.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const audio = @import("audio");
const locale = @import("locale");
const server_mod = @import("server.zig");

const proto = sys.reader;
const speech = sys.speech;
const print = sys.print;

/// The files it is woken by: its service's (its socket, the apps'), and
/// the speech service's.
pub const max_fds = 1 + sys.ipc.Server.max_clients + 1;

pub const Reader = struct {
    gpa: std.mem.Allocator,
    on: bool,
    /// Its service, for the apps (none: the shell run elsewhere).
    apps: ?sys.ipc.Server = null,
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
    /// Where the focus is in the front window, as its app last said (to
    /// be said when the reader is turned on).
    current_buf: [proto.max_line]u8 = undefined,
    current_len: usize = 0,
    /// What it last asked to be said (for remote control's /status).
    said_buf: [256]u8 = undefined,
    said_len: usize = 0,

    /// It listens (unless `listen` is false: the shell run elsewhere).
    pub fn init(gpa: std.mem.Allocator, listen: bool) Reader {
        var r: Reader = .{ .gpa = gpa, .on = proto.load() };
        if (listen) r.apps = sys.ipc.Server.listen(gpa, proto.socket_path, proto.service, 0o600) catch |err| blk: {
            print(sys.log_warning ++ "dazzle-shell: cannot listen on {s}: {s}\n", .{ proto.socket_path, @errorName(err) });
            break :blk null;
        };
        return r;
    }

    pub fn deinit(r: *Reader) void {
        r.stop();
        if (r.speech) |*c| c.close();
        if (r.apps) |*s| s.deinit();
        r.wav.deinit(r.gpa);
        r.queue.deinit(r.gpa);
    }

    /// Turns it on, or off, saying so.
    pub fn toggle(r: *Reader) void {
        r.on = !r.on;
        proto.save(r.on);
        print("dazzle-shell: screen reader {s}\n", .{if (r.on) "on" else "off"});
        r.speak(if (r.on) locale.text("Screen reader on") else locale.text("Screen reader off"), .interrupt);
        if (r.on and r.current_len > 0) r.speak(r.current_buf[0..r.current_len], .queue);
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
        // (Always as many, as `service` reads them.)
        if (r.apps) |*s| n += s.pollFds(out) else for (0..1 + sys.ipc.Server.max_clients) |_| add(out, &n, null);
        add(out, &n, if (r.speech) |c| c.fd else null);
        return n;
    }

    /// Takes what the apps and the speech service have sent (as `fds`,
    /// from `pollFds`, say), with `server` to tell which app is in front.
    pub fn service(r: *Reader, fds: []const linux.pollfd, server: *const server_mod.Server) void {
        const n = 1 + sys.ipc.Server.max_clients;
        if (r.apps) |*s| {
            s.ready(fds[0..n]);
            while (s.next()) |call| r.heard(call, server);
        }
        if (fds[n].revents != 0) r.hear();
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

    /// An app's call: what to say, said.
    fn heard(r: *Reader, call: sys.ipc.Server.Call, server: *const server_mod.Server) void {
        const kind = std.meta.stringToEnum(proto.Kind, call.frame.name) orelse return;
        var scratch: [64]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&scratch);
        const words = (call.frame.as(proto.Say, fba.allocator()) catch return).text;
        // What the focus does is heard from the app in front (or one whose
        // window is still to be shown: just opened).
        if (kind != .queue and call.peer.pid != 0) {
            const pid = call.peer.pid;
            if (server.topPid() != pid and server.hasWindow(pid)) return;
        }
        // On one line, as the speech service takes it.
        var line: [proto.max_line]u8 = undefined;
        const n = @min(words.len, line.len);
        for (words[0..n], line[0..n]) |ch, *o| o.* = if (ch == '\n' or ch == '\r') ' ' else ch;
        const text = std.mem.trim(u8, line[0..n], " ");
        if (kind == .current) {
            r.current_len = text.len;
            @memcpy(r.current_buf[0..text.len], text);
            return;
        }
        if (text.len == 0) return;
        r.speak(text, kind);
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
            // (Kept, not said: see `heard`.)
            .current => {},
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
