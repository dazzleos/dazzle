//! dazzle-speech [<socket>]: the speech service (see src/sys/speech.zig),
//! with Reo. It listens at `sys.speech.socket_path` unless given another
//! socket (to try apps that speak on Linux: `zig build speech`).
//! Each client has a voice of its own. Languages other than English need
//! their dictionary, <name>_dict, in one of `sys.speech.dictionaries_dirs`;
//! one put there later (a language pack installed) is found when its
//! language is asked for.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const reo = @import("reo");
const ipc = sys.ipc;
const speech = sys.speech;
const print = sys.print;

/// Samples in each "audio" event (about 46 ms).
const chunk_samples = 1024;

pub fn main(init: std.process.Init) u8 {
    var args = init.minimal.args.iterate();
    _ = args.next();
    const path = args.next() orelse speech.socket_path;
    var s: Service = .{ .gpa = init.gpa, .server = ipc.Server.listen(init.gpa, path, speech.service, 0o600) catch |err| {
        print(sys.log_error ++ "dazzle-speech: cannot listen ({s})\n", .{@errorName(err)});
        return 1;
    } };
    s.readDictionaries();
    s.run();
}

const Service = struct {
    gpa: std.mem.Allocator,
    server: ipc.Server,
    /// The dictionaries found, read when it starts or when their language
    /// is first asked for (kept, as speakers use them: their own, and other
    /// languages' for their words). Never moved, as speakers hold them.
    loaded_buf: [std.enums.values(reo.Language).len]reo.Dictionary = undefined,
    n_loaded: usize = 0,
    /// Each client's voice, by its slot in the server.
    voices: [ipc.Server.max_clients]Voice = @splat(.{}),

    fn run(s: *Service) noreturn {
        while (true) {
            var fds: [1 + ipc.Server.max_clients]linux.pollfd = undefined;
            const n = s.server.pollFds(&fds);
            // A client being spoken to is written to as its socket has room.
            for (&s.voices, fds[1..n], 0..) |*v, *f, i| {
                v.check(s, i);
                if (v.speech != null) f.events |= linux.POLL.OUT;
            }
            _ = linux.poll(&fds, n, -1);
            s.server.ready(fds[0..n]);
            while (s.server.next()) |call| s.called(call);
            for (&s.voices, fds[1..n], 0..) |*v, f, i| {
                if (f.revents & linux.POLL.OUT != 0 and s.server.serial(i) == v.client) v.more(s, i);
            }
        }
    }

    fn called(s: *Service, call: ipc.Server.Call) void {
        const v = &s.voices[call.client];
        v.check(s, call.client);
        const method = call.frame.name;
        if (std.mem.eql(u8, method, "say")) {
            const said = call.frame.as(speech.Say, s.gpa) catch return;
            v.say(s, call.client, said.text) catch |err| print(sys.log_warning ++ "dazzle-speech: cannot say ({s})\n", .{@errorName(err)});
        } else if (std.mem.eql(u8, method, "stop")) {
            v.stop(s, call.client);
        } else if (std.mem.eql(u8, method, "language")) {
            const asked = call.frame.as(speech.Language, s.gpa) catch return s.server.fail(call, "bad_arguments", "");
            const language = std.meta.stringToEnum(reo.Language, asked.voice) orelse return s.server.fail(call, "unavailable", "no such voice");
            if (!s.speaks(language)) return s.server.fail(call, "unavailable", "its dictionary is not installed");
            v.stop(s, call.client);
            if (language != v.language) v.dropSpeaker(s.gpa);
            v.language = language;
            s.server.reply(call, {});
        } else s.server.fail(call, "unknown_method", method);
    }

    fn loaded(s: *const Service) []const reo.Dictionary {
        return s.loaded_buf[0..s.n_loaded];
    }

    /// Every language's dictionary that is there and not yet read, read
    /// (one for each dictionary: Portugal's serves Brazil's Portuguese too).
    fn readDictionaries(s: *Service) void {
        for (std.enums.values(reo.Language)) |language| {
            if (language.isEnglish() or s.has(language)) continue;
            for (speech.dictionaries_dirs) |dir| {
                var path_buf: [256]u8 = undefined;
                const path = std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}_dict", .{ dir, language.dictionaryName() }, 0) catch continue;
                const data = readFile(s.gpa, path) orelse continue;
                s.loaded_buf[s.n_loaded] = .{ .language = language, .data = data };
                s.n_loaded += 1;
                break;
            }
        }
    }

    /// Whether `language`'s dictionary has been read.
    fn has(s: *const Service, language: reo.Language) bool {
        for (s.loaded()) |d| if (std.mem.eql(u8, d.language.dictionaryName(), language.dictionaryName())) return true;
        return false;
    }

    /// Whether `language` can be spoken (English always can; the others
    /// need their dictionary, looked for again if it was not there).
    fn speaks(s: *Service, language: reo.Language) bool {
        if (language.isEnglish() or s.has(language)) return true;
        s.readDictionaries();
        return s.has(language);
    }
};

/// A client's voice.
const Voice = struct {
    /// The client it is for (`ipc.Server.serial`).
    client: ?u32 = null,
    language: reo.Language = .en_us,
    /// Made when first needed, and again after speech is stopped part way.
    speaker: ?*reo.Speaker = null,
    /// The text being said (the speech reads it as it goes).
    text: std.ArrayList(u8) = .empty,
    speech: ?reo.Speech = null,

    /// Starts afresh if its client has gone (another may have its slot).
    fn check(v: *Voice, s: *Service, slot: usize) void {
        const client = s.server.serial(slot);
        if (client == v.client) return;
        v.dropSpeaker(s.gpa);
        v.text.deinit(s.gpa);
        v.* = .{ .client = client };
    }

    fn dropSpeaker(v: *Voice, gpa: std.mem.Allocator) void {
        v.speech = null;
        if (v.speaker) |sp| sp.destroy(gpa);
        v.speaker = null;
    }

    fn say(v: *Voice, s: *Service, slot: usize, text: []const u8) !void {
        v.stop(s, slot);
        const sp = v.speaker orelse sp: {
            v.speaker = try reo.Speaker.create(s.gpa, .{ .language = v.language, .dictionaries = s.loaded() });
            break :sp v.speaker.?;
        };
        v.text.clearRetainingCapacity();
        try v.text.appendSlice(s.gpa, text);
        v.speech = sp.speech(v.text.items);
    }

    /// Stops what is being said, with its "done". A speaker stopped part
    /// way still has the rest queued, so it is made afresh.
    fn stop(v: *Voice, s: *Service, slot: usize) void {
        if (v.speech == null) return;
        v.dropSpeaker(s.gpa);
        s.server.eventTo(slot, "done", {});
    }

    /// Sends the next chunk of what is being said, or its "done".
    fn more(v: *Voice, s: *Service, slot: usize) void {
        const sp = if (v.speech) |*sp| sp else return;
        var samples: [chunk_samples]i16 = undefined;
        const n = sp.read(&samples);
        if (n == 0) {
            v.speech = null;
            return s.server.eventTo(slot, "done", {});
        }
        s.server.eventTo(slot, "audio", speech.Audio{ .samples = samples[0..n] });
    }
};

/// All of the file at `path`, or null.
fn readFile(gpa: std.mem.Allocator, path: [:0]const u8) ?[]const u8 {
    const fd: linux.fd_t = @intCast(sys.check(linux.open(path, .{ .CLOEXEC = true }, 0)) catch return null);
    defer sys.close(fd);
    var data: std.ArrayList(u8) = .empty;
    var buf: [64 * 1024]u8 = undefined;
    while (true) {
        const n = sys.check(linux.read(fd, &buf, buf.len)) catch break;
        if (n == 0) return data.toOwnedSlice(gpa) catch break;
        data.appendSlice(gpa, buf[0..n]) catch break;
    }
    data.deinit(gpa);
    return null;
}
