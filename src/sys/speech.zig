//! The speech service's protocol (`sys.ipc`, service "speech"). Init runs
//! the service, `dazzle-speech` (src/speech), as the Dazzle user; it
//! listens on /os/sockets/speech. It speaks with Reo, which is GPL
//! licensed, so it is a program of its own that Dazzle and its apps talk
//! to, and Reo is not built into them.
//!
//!     language(Language)  the voice to speak with (see `voiceFor`):
//!                         answered, or failed "unavailable"
//!     say(Say)            one-way: say the text, stopping what is being
//!                         said; its audio comes as "audio" events
//!                         (`Audio`), then a "done" event
//!     stop                one-way: stop what is being said
//!
//! Each "say" ends with one "done", whether it finished or was stopped.
//! Audio is made a chunk at a time, as the client takes it, so a "stop"
//! takes effect at once. The events come to the client that said; there
//! is nothing to subscribe to.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");
const ipc = sys.ipc;

/// The service's socket.
pub const socket_path = "/os/sockets/speech";

/// The service's program, and the folders of its dictionaries: the
/// system's, and the language packs' with the big ones (found when they
/// are installed).
pub const program_path = "/os/speech/dazzle-speech";
pub const dictionaries_dirs = [_][:0]const u8{
    "/os/speech",
    sys.system.apps_dir ++ "/dazzle-language-ru",
    sys.system.apps_dir ++ "/dazzle-language-zh",
};

/// Samples a second.
pub const sample_rate = 22050;

/// The voice for a language (a locale code, "pt-BR"), or null if there is
/// none. New Zealand's English says Māori words in Māori; Britain's and
/// Australia's are British English; the rest American.
pub fn voiceFor(code: []const u8) ?[]const u8 {
    const voices = [_]struct { []const u8, []const u8 }{
        .{ "en-NZ", "en_nz" }, .{ "en-GB", "en_gb" }, .{ "en-AU", "en_gb" }, .{ "en", "en_us" },
        .{ "mi", "mi" },       .{ "pt-BR", "pt_br" }, .{ "pt", "pt_pt" },    .{ "es", "es" },
        .{ "fr", "fr" },       .{ "de", "de" },       .{ "ar", "ar" },       .{ "ja", "ja" },
        .{ "zh", "cmn" },      .{ "hi", "hi" },       .{ "mr", "mr" },       .{ "bn", "bn" },
        .{ "te", "te" },       .{ "ta", "ta" },       .{ "ur", "ur" },       .{ "ru", "ru" },
        .{ "uk", "uk" },       .{ "tr", "tr" },       .{ "vi", "vi" },       .{ "id", "id" },
        .{ "it", "it" },       .{ "fa", "fa" },       .{ "pa", "pa" },       .{ "gu", "gu" },
        .{ "ko", "ko" },       .{ "sw", "sw" },       .{ "pl", "pl" },       .{ "ms", "ms" },
        .{ "nl", "nl" },       .{ "ro", "ro" },       .{ "ne", "ne" },       .{ "kn", "kn" },
        .{ "ml", "ml" },       .{ "or", "or" },
    };
    for (voices) |v| {
        const prefix, const voice = v;
        if (std.mem.startsWith(u8, code, prefix) and (code.len == prefix.len or code[prefix.len] == '-')) return voice;
    }
    return null;
}

/// The service's name.
pub const service = "speech";

pub const Language = struct { voice: []const u8 };
pub const Say = struct { text: []const u8 };
pub const Audio = struct { samples: []const i16 };

/// Most samples in one "audio" event.
pub const max_chunk = 2048;

pub const Event = union(enum) {
    /// Some of what is being said (in the buffer given to `Client.next`).
    audio: []i16,
    /// The end of what was being said.
    done,
    /// Answers to "language".
    ok,
    unavailable,
};

pub const Error = error{
    /// The service went away (or broke the protocol).
    Closed,
};

/// A connection to the service. Its `fd` can be polled: when it is
/// readable, `next` has something.
pub const Client = struct {
    conn: ipc.Client,
    fd: linux.fd_t,
    /// Samples of the last "audio" not yet taken.
    left: [max_chunk]i16 = undefined,
    left_at: usize = 0,
    left_len: usize = 0,

    pub fn connect() !Client {
        return connectTo(socket_path);
    }

    pub fn connectTo(path: []const u8) !Client {
        const conn: ipc.Client = try .connect(std.heap.page_allocator, path, service);
        return .{ .conn = conn, .fd = conn.fd };
    }

    pub fn close(c: *Client) void {
        c.conn.deinit();
    }

    /// Speak with `voice` (see `voiceFor`) from now on; answered `.ok` or
    /// `.unavailable`.
    pub fn language(c: *Client, voice: []const u8) Error!void {
        _ = c.conn.call("language", Language{ .voice = voice }) catch return error.Closed;
    }

    /// Say `text`, stopping what is being said.
    pub fn say(c: *Client, text: []const u8) Error!void {
        c.conn.oneway("say", Say{ .text = text }) catch return error.Closed;
    }

    /// Stop what is being said.
    pub fn stop(c: *Client) Error!void {
        c.conn.oneway("stop", {}) catch return error.Closed;
    }

    /// The next thing the service has said, or null if there is nothing
    /// yet. Audio is put in `samples` (any length).
    pub fn next(c: *Client, samples: []i16) Error!?Event {
        while (true) {
            if (c.left_len > 0) {
                const n = @min(c.left_len, samples.len);
                @memcpy(samples[0..n], c.left[c.left_at..][0..n]);
                c.left_at += n;
                c.left_len -= n;
                return .{ .audio = samples[0..n] };
            }
            const frame = (c.conn.next() catch return error.Closed) orelse {
                var pfd = [_]linux.pollfd{.{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 }};
                if (linux.poll(&pfd, 1, 0) == 0) return null;
                c.conn.ready() catch return error.Closed;
                continue;
            };
            switch (frame.kind) {
                .reply => return .ok,
                .@"error" => return .unavailable,
                .event => if (std.mem.eql(u8, frame.name, "done")) {
                    return .done;
                } else if (std.mem.eql(u8, frame.name, "audio")) {
                    var scratch: [2 * max_chunk + 64]u8 align(@alignOf(i16)) = undefined;
                    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
                    const chunk = frame.as(Audio, fba.allocator()) catch return error.Closed;
                    @memcpy(c.left[0..chunk.samples.len], chunk.samples);
                    c.left_at = 0;
                    c.left_len = chunk.samples.len;
                },
                else => {},
            }
        }
    }
};

test "voices" {
    try std.testing.expectEqualStrings("en_nz", voiceFor("en-NZ").?);
    try std.testing.expectEqualStrings("en_gb", voiceFor("en-GB").?);
    try std.testing.expectEqualStrings("en_gb", voiceFor("en-AU").?);
    try std.testing.expectEqualStrings("en_us", voiceFor("en-CA").?);
    try std.testing.expectEqualStrings("mi", voiceFor("mi-NZ").?);
    try std.testing.expectEqualStrings("pt_br", voiceFor("pt-BR").?);
    try std.testing.expectEqualStrings("pt_pt", voiceFor("pt-PT").?);
    try std.testing.expectEqualStrings("cmn", voiceFor("zh-CN").?);
    try std.testing.expect(voiceFor("eo") == null);
    try std.testing.expect(voiceFor("est") == null);
}

test "speaking, through a service that answers as dazzle-speech does" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-speech-test-{d}", .{linux.getpid()}, 0);
    var server = try ipc.Server.listen(std.testing.allocator, path, service, 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    // Two languages asked for (one there is), then a "say" whose audio is
    // two chunks, and its "done".
    const Service = struct {
        fn run(s: *ipc.Server) void {
            var calls: usize = 0;
            while (calls < 3) {
                var fds: [1 + ipc.Server.max_clients]linux.pollfd = undefined;
                const n = s.pollFds(&fds);
                _ = linux.poll(&fds, n, 1000);
                s.ready(fds[0..n]);
                while (s.next()) |call| {
                    calls += 1;
                    var scratch: [256]u8 = undefined;
                    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
                    if (std.mem.eql(u8, call.frame.name, "language")) {
                        const l = call.frame.as(Language, fba.allocator()) catch unreachable;
                        if (std.mem.eql(u8, l.voice, "mi")) s.reply(call, {}) else s.fail(call, "unavailable", "");
                    } else if (std.mem.eql(u8, call.frame.name, "say")) {
                        const said = call.frame.as(Say, fba.allocator()) catch unreachable;
                        std.debug.assert(std.mem.eql(u8, said.text, "Kia ora"));
                        s.eventTo(call.client, "audio", Audio{ .samples = &.{ 1, -1, -32768 } });
                        s.eventTo(call.client, "audio", Audio{ .samples = &.{7} });
                        s.eventTo(call.client, "done", {});
                    }
                }
            }
        }
    };
    const thread = try std.Thread.spawn(.{}, Service.run, .{&server});
    var c = try Client.connectTo(path);
    defer c.close();
    try c.language("xx");
    try c.language("mi");
    try c.say("Kia ora");
    var got: [8]Event = undefined;
    var audio: [8]i16 = undefined;
    var n_audio: usize = 0;
    var n: usize = 0;
    while (n < got.len) {
        var samples: [2]i16 = undefined;
        var pfd = [_]linux.pollfd{.{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 }};
        _ = linux.poll(&pfd, 1, 1000);
        const e = (try c.next(&samples)) orelse continue;
        if (e == .audio) {
            @memcpy(audio[n_audio..][0..e.audio.len], e.audio);
            n_audio += e.audio.len;
        }
        got[n] = e;
        n += 1;
        if (e == .done) break;
    }
    thread.join();
    try std.testing.expectEqual(Event.unavailable, got[0]);
    try std.testing.expectEqual(Event.ok, got[1]);
    try std.testing.expectEqualSlices(i16, &.{ 1, -1, -32768, 7 }, audio[0..n_audio]);
    // (in chunks of the caller's size)
    try std.testing.expectEqual(@as(usize, 2), got[2].audio.len);
    try std.testing.expectEqual(Event.done, got[n - 1]);
}
