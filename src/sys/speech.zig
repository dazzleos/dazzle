//! The speech service's protocol. Init runs the service, Reo's
//! `reo-speech` (/os/speech), as the Dazzle user; it listens on
//! /os/sockets/speech. Reo is GPL licensed, so it is a program of its own
//! that Dazzle and its apps talk to, and is not built into them.
//!
//! A client sends lines:
//!
//!     language <voice>  the voice to speak with (see `voiceFor`): answered
//!                       "ok", or "unavailable"
//!     say <text>        say the text (on one line), stopping what is being
//!                       said: answered with "audio <n>" lines, each followed
//!                       by n samples (16 bit little endian, mono, at
//!                       `sample_rate`), then "done"
//!     stop              stop what is being said
//!
//! Each "say" ends with one "done", whether it finished or was stopped.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

/// The service's socket.
pub const socket_path = "/os/sockets/speech";

/// The service's program, and the folders of its dictionaries: the
/// system's, and the language packs' with the big ones (found when they
/// are installed).
pub const program_path = "/os/speech/reo-speech";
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

pub const Event = union(enum) {
    /// Some of what is being said (in the buffer given to `Client.next`).
    audio: []i16,
    /// The end of what was being said.
    done,
    /// Answers to "language".
    ok,
    unavailable,
};

pub const Error = sys.Error || error{
    /// The service went away.
    Closed,
    /// It said something not in the protocol.
    BadAnswer,
};

/// A connection to the service. Its `fd` can be polled: when it is
/// readable, `next` has something.
pub const Client = struct {
    fd: linux.fd_t,
    /// Read and not yet taken.
    buf: [8192]u8 = undefined,
    len: usize = 0,
    /// Samples of the last "audio" still to be taken.
    pending: usize = 0,

    pub fn connect() Error!Client {
        return connectTo(socket_path);
    }

    pub fn connectTo(path: []const u8) Error!Client {
        const fd: linux.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)));
        errdefer sys.close(fd);
        var addr: linux.sockaddr.un = .{ .path = @splat(0) };
        if (path.len >= addr.path.len) return error.InvalidArgument;
        @memcpy(addr.path[0..path.len], path);
        _ = try sys.check(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
        return .{ .fd = fd };
    }

    pub fn close(c: *Client) void {
        sys.close(c.fd);
    }

    /// Speak with `voice` (see `voiceFor`) from now on; answered "ok" or
    /// "unavailable".
    pub fn language(c: *Client, voice: []const u8) Error!void {
        try c.send(&.{ "language ", voice, "\n" });
    }

    /// Say `text` (its line breaks are taken as spaces), stopping what is
    /// being said.
    pub fn say(c: *Client, text: []const u8) Error!void {
        var line: [4096]u8 = undefined;
        const n = @min(text.len, line.len);
        for (line[0..n], text[0..n]) |*d, s| d.* = if (s == '\n' or s == '\r') ' ' else s;
        try c.send(&.{ "say ", line[0..n], "\n" });
    }

    /// Stop what is being said.
    pub fn stop(c: *Client) Error!void {
        try c.send(&.{"stop\n"});
    }

    /// The next thing the service has said, or null if there is nothing
    /// yet. Audio is put in `samples` (any length).
    pub fn next(c: *Client, samples: []i16) Error!?Event {
        while (true) {
            if (try c.take(samples)) |e| return e;
            if (c.len == c.buf.len) return error.BadAnswer;
            const rc = linux.recvfrom(c.fd, c.buf[c.len..].ptr, c.buf.len - c.len, linux.MSG.DONTWAIT, null, null);
            switch (linux.errno(rc)) {
                .SUCCESS => if (rc == 0) return error.Closed else {
                    c.len += rc;
                },
                .AGAIN => return null,
                .INTR => {},
                else => |e| return sys.errorFromErrno(e),
            }
        }
    }

    /// The next event in what has been read, if it is all there.
    fn take(c: *Client, samples: []i16) Error!?Event {
        while (true) {
            if (c.pending > 0) {
                const n = @min(c.pending, samples.len, c.len / 2);
                if (n == 0) return null;
                for (samples[0..n], 0..) |*s, i| s.* = std.mem.readInt(i16, c.buf[2 * i ..][0..2], .little);
                c.consume(2 * n);
                c.pending -= n;
                return .{ .audio = samples[0..n] };
            }
            const end = std.mem.indexOfScalar(u8, c.buf[0..c.len], '\n') orelse return null;
            const line = c.buf[0..end];
            if (std.mem.startsWith(u8, line, "audio ")) {
                c.pending = std.fmt.parseInt(usize, line["audio ".len..], 10) catch return error.BadAnswer;
                c.consume(end + 1);
                continue;
            }
            const event: Event = if (std.mem.eql(u8, line, "done"))
                .done
            else if (std.mem.eql(u8, line, "ok"))
                .ok
            else if (std.mem.eql(u8, line, "unavailable"))
                .unavailable
            else
                return error.BadAnswer;
            c.consume(end + 1);
            return event;
        }
    }

    fn consume(c: *Client, n: usize) void {
        std.mem.copyForwards(u8, c.buf[0 .. c.len - n], c.buf[n..c.len]);
        c.len -= n;
    }

    fn send(c: *Client, parts: []const []const u8) Error!void {
        for (parts) |part| {
            var rest = part;
            while (rest.len > 0) {
                const rc = linux.write(c.fd, rest.ptr, rest.len);
                switch (linux.errno(rc)) {
                    .SUCCESS => rest = rest[rc..],
                    .INTR => {},
                    .PIPE => return error.Closed,
                    else => |e| return sys.errorFromErrno(e),
                }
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

test "events" {
    var fds: [2]i32 = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds));
    var c: Client = .{ .fd = fds[0] };
    defer c.close();
    var samples: [2]i16 = undefined;
    try std.testing.expect(try c.next(&samples) == null);
    const said = "ok\naudio 3\n\x01\x00\xff\xff\x00\x80done\n";
    _ = linux.write(fds[1], said, said.len);
    try std.testing.expectEqual(Event.ok, try c.next(&samples));
    try std.testing.expectEqualSlices(i16, &.{ 1, -1 }, (try c.next(&samples)).?.audio);
    try std.testing.expectEqualSlices(i16, &.{-32768}, (try c.next(&samples)).?.audio);
    try std.testing.expectEqual(Event.done, try c.next(&samples));
    try std.testing.expect(try c.next(&samples) == null);
    sys.close(fds[1]);
    try std.testing.expectError(error.Closed, c.next(&samples));
}
