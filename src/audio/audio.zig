//! Audio output enumeration, sound settings, and streaming `.wav` playback.
//!
//! Sound settings (volume 0–100%, mute, and chosen output card ID) are stored
//! in `/data/apps/.sound` so both Settings and unprivileged apps (`dazzle-files`)
//! can read and update them directly.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");

pub const wav = @import("wav.zig");
pub const alsa = @import("alsa.zig");
pub const aac = @import("aac.zig");
pub const mp3 = @import("mp3.zig");
/// The codec of Bluetooth audio.
pub const sbc = @import("sbc.zig");
/// Playing sound, through the sound manager (apps play at once, mixed).
pub const stream = @import("stream.zig");
pub const Stream = stream.Stream;
/// The sound manager's mixing.
pub const mixer = @import("mixer.zig");

pub const settings_file = sys.system.apps_dir ++ "/.sound";
pub const max_devices = 8;

/// Where Bluetooth headphones or a speaker, while one is connected, take
/// what the sound manager plays (see init's bta2dp.zig): on connecting,
/// it is told the rate (4 bytes, little-endian), then sends frames of
/// 16-bit stereo. Beside it, the device's name.
pub const bluetooth_socket = "/os/sockets/bluetooth-audio";
pub const bluetooth_name_file = "/os/sockets/bluetooth-audio.name";
/// The output's ID, in the settings.
pub const bluetooth_id = "bluetooth";

pub const Kind = enum {
    headphones,
    hdmi,
    usb,
    speaker,
    bluetooth,
};

pub const Device = struct {
    card: u8 = 0,
    pcm_device: u8 = 0,
    id_buf: [16]u8 = @splat(0),
    id_len: u8 = 0,
    name_buf: [48]u8 = @splat(0),
    name_len: u8 = 0,
    kind: Kind = .speaker,

    pub fn id(d: *const Device) []const u8 {
        return d.id_buf[0..d.id_len];
    }

    pub fn name(d: *const Device) []const u8 {
        return d.name_buf[0..d.name_len];
    }

    pub fn init(card: u8, pcm_device: u8, card_id: []const u8, label: []const u8, kind: Kind) Device {
        var d: Device = .{ .card = card, .pcm_device = pcm_device, .kind = kind };
        d.id_len = @intCast(@min(card_id.len, d.id_buf.len));
        @memcpy(d.id_buf[0..d.id_len], card_id[0..d.id_len]);
        d.name_len = @intCast(@min(label.len, d.name_buf.len));
        @memcpy(d.name_buf[0..d.name_len], label[0..d.name_len]);
        return d;
    }
};

pub const Devices = struct {
    items: [max_devices]Device = @splat(.{}),
    len: u8 = 0,

    pub fn slice(d: *const Devices) []const Device {
        return d.items[0..d.len];
    }
};

/// Classifies an ALSA card's raw identifiers into a user-facing `Kind` and
/// label.
pub fn classifyCard(card_id: []const u8, driver: []const u8, raw_name: []const u8, longname: []const u8, out_buf: *[48]u8) struct { kind: Kind, label: []const u8 } {
    if (containsIgnoreCase(card_id, "Headphones") or
        containsIgnoreCase(raw_name, "Headphones") or
        (containsIgnoreCase(driver, "bcm2835") and !containsIgnoreCase(raw_name, "HDMI")))
    {
        return .{ .kind = .headphones, .label = copyLabel(out_buf, "Headphones") };
    }
    if (containsIgnoreCase(card_id, "vc4hdmi") or
        containsIgnoreCase(driver, "vc4-hdmi") or
        containsIgnoreCase(raw_name, "vc4-hdmi") or
        containsIgnoreCase(raw_name, "HDMI"))
    {
        if (std.mem.endsWith(u8, card_id, "0") or std.mem.endsWith(u8, raw_name, "-0") or std.mem.endsWith(u8, raw_name, " 1")) {
            return .{ .kind = .hdmi, .label = copyLabel(out_buf, "HDMI 1") };
        }
        if (std.mem.endsWith(u8, card_id, "1") or std.mem.endsWith(u8, raw_name, "-1") or std.mem.endsWith(u8, raw_name, " 2")) {
            return .{ .kind = .hdmi, .label = copyLabel(out_buf, "HDMI 2") };
        }
        return .{ .kind = .hdmi, .label = copyLabel(out_buf, "HDMI") };
    }
    if (containsIgnoreCase(driver, "USB") or containsIgnoreCase(longname, "USB")) {
        const clean = if (raw_name.len > 0) raw_name else "USB Audio";
        return .{ .kind = .usb, .label = copyLabel(out_buf, clean) };
    }
    const fallback = if (raw_name.len > 0) raw_name else if (card_id.len > 0) card_id else "Audio Output";
    return .{ .kind = .speaker, .label = copyLabel(out_buf, fallback) };
}

fn copyLabel(out: *[48]u8, s: []const u8) []const u8 {
    const n = @min(s.len, out.len);
    @memcpy(out[0..n], s[0..n]);
    return out[0..n];
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// Enumerates all ALSA playback devices currently present under `/dev/snd`.
pub fn listDevices() Devices {
    var list: Devices = .{};
    for (0..8) |card_usize| {
        if (list.len >= max_devices) break;
        const card: u8 = @intCast(card_usize);
        var ctl_path_buf: [32]u8 = undefined;
        const ctl_path = std.mem.printSentinel(&ctl_path_buf, "/dev/snd/controlC{d}", .{card}, 0) catch continue;
        const ctl_fd = sys.open(ctl_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch continue;
        defer sys.close(ctl_fd);

        var card_info: alsa.SndCtlCardInfo = .{};
        if (linux.errno(linux.ioctl(ctl_fd, alsa.SNDRV_CTL_IOCTL_CARD_INFO, @intFromPtr(&card_info))) != .SUCCESS) continue;

        const pcm_dev = findPlaybackDevice(ctl_fd, card) orelse continue;
        const card_id = alsa.cStr(&card_info.id);
        const driver = alsa.cStr(&card_info.driver);
        const raw_name = alsa.cStr(&card_info.name);
        const longname = alsa.cStr(&card_info.longname);

        var label_buf: [48]u8 = undefined;
        const classified = classifyCard(card_id, driver, raw_name, longname, &label_buf);
        // HDMI to a screen without speakers (or no screen): nothing to play to.
        if (classified.kind == .hdmi and !screenPlays(card)) continue;
        list.items[list.len] = Device.init(card, pcm_dev, card_id, classified.label, classified.kind);
        list.len += 1;
    }
    if (list.len < max_devices) if (bluetoothDevice()) |d| {
        list.items[list.len] = d;
        list.len += 1;
    };
    return list;
}

/// Whether the screen on HDMI card `card` plays sound, as its EDID says
/// (the kernel's ELD): true if that cannot be read.
fn screenPlays(card: u8) bool {
    var buf: [2048]u8 = undefined;
    for ([_][]const u8{ "eld#0", "eld#0.0" }) |name| {
        var path_buf: [48]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&path_buf, "/proc/asound/card{d}/{s}", .{ card, name }, 0) catch continue;
        const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch continue;
        defer sys.close(fd);
        const rc = linux.read(fd, &buf, buf.len);
        if (linux.errno(rc) != .SUCCESS) return true;
        return eldPlays(buf[0..rc]);
    }
    return true;
}

/// Whether an ELD (as /proc/asound shows it) is of a screen that plays
/// sound: one there, with audio formats (`sad_count`) to play.
fn eldPlays(text: []const u8) bool {
    var present = false;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const key = words.next() orelse continue;
        const value = words.next() orelse continue;
        if (std.mem.eql(u8, key, "monitor_present") and std.mem.eql(u8, value, "0")) return false;
        if (std.mem.eql(u8, key, "monitor_name") or std.mem.eql(u8, key, "monitor_present")) present = true;
        if (std.mem.eql(u8, key, "sad_count") and std.mem.eql(u8, value, "0")) return false;
    }
    return present;
}

/// The Bluetooth headphones or speaker connected, if any.
pub fn bluetoothDevice() ?Device {
    if (linux.errno(linux.access(bluetooth_socket, linux.F_OK)) != .SUCCESS) return null;
    var name_buf: [48]u8 = undefined;
    const fd = sys.open(bluetooth_name_file, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch return Device.init(0, 0, bluetooth_id, "Bluetooth", .bluetooth);
    defer sys.close(fd);
    const rc = linux.read(fd, &name_buf, name_buf.len);
    const n: usize = if (linux.errno(rc) == .SUCCESS) rc else 0;
    const name = std.mem.trim(u8, name_buf[0..n], " \n");
    return Device.init(0, 0, bluetooth_id, if (name.len > 0) name else "Bluetooth", .bluetooth);
}

fn findPlaybackDevice(ctl_fd: linux.fd_t, card: u8) ?u8 {
    var dev: c_int = -1;
    while (linux.errno(linux.ioctl(ctl_fd, alsa.SNDRV_CTL_IOCTL_PCM_NEXT_DEVICE, @intFromPtr(&dev))) == .SUCCESS) {
        if (dev < 0 or dev >= 8) break;
        var pcm_info: alsa.SndPcmInfo = .{
            .device = @intCast(dev),
            .subdevice = 0,
            .stream = alsa.SNDRV_PCM_STREAM_PLAYBACK,
        };
        if (linux.errno(linux.ioctl(ctl_fd, alsa.SNDRV_CTL_IOCTL_PCM_INFO, @intFromPtr(&pcm_info))) == .SUCCESS) {
            return @intCast(dev);
        }
    }
    // Fallback: check whether /dev/snd/pcmC<card>D0p exists.
    var path_buf: [32]u8 = undefined;
    const path = std.mem.printSentinel(&path_buf, "/dev/snd/pcmC{d}D0p", .{card}, 0) catch return null;
    if (linux.errno(linux.access(path, linux.F_OK)) == .SUCCESS) return 0;
    return null;
}

// --- Persistent Sound Settings -----------------------------------------------
//
// The sound manager's: it keeps them in `settings_file`; others ask it for
// them, and to change them (`SettingsLink`).

pub const Settings = struct {
    volume: u8 = 80,
    muted: bool = false,
    output_buf: [16]u8 = @splat(0),
    output_len: u8 = 0,

    pub fn output(s: *const Settings) []const u8 {
        return s.output_buf[0..s.output_len];
    }

    pub fn setOutput(s: *Settings, card_id: []const u8) void {
        s.output_len = @intCast(@min(card_id.len, s.output_buf.len));
        @memcpy(s.output_buf[0..s.output_len], card_id[0..s.output_len]);
    }

    pub fn eql(a: *const Settings, b: *const Settings) bool {
        return a.volume == b.volume and a.muted == b.muted and std.mem.eql(u8, a.output(), b.output());
    }

    pub fn parse(text: []const u8) Settings {
        var s: Settings = .{};
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            var tok = std.mem.tokenizeAny(u8, line, " \t\r");
            const key = tok.next() orelse continue;
            const val = tok.next() orelse continue;
            if (std.mem.eql(u8, key, "volume")) {
                if (std.fmt.parseInt(u8, val, 10)) |v| s.volume = @min(v, 100) else |_| {}
            } else if (std.mem.eql(u8, key, "muted")) {
                s.muted = std.mem.eql(u8, val, "1") or std.mem.eql(u8, val, "true");
            } else if (std.mem.eql(u8, key, "output")) {
                s.setOutput(val);
            }
        }
        return s;
    }

    pub fn formatBuf(s: *const Settings, buf: []u8) []const u8 {
        const muted_int: u8 = if (s.muted) 1 else 0;
        if (s.output_len > 0) {
            return std.fmt.bufPrint(buf, "volume {d}\nmuted {d}\noutput {s}\n", .{ @min(s.volume, 100), muted_int, s.output() }) catch "";
        }
        return std.fmt.bufPrint(buf, "volume {d}\nmuted {d}\n", .{ @min(s.volume, 100), muted_int }) catch "";
    }
};

pub fn loadSettings() Settings {
    return loadSettingsFrom(settings_file);
}

pub fn loadSettingsFrom(path: [:0]const u8) Settings {
    var buf: [128]u8 = undefined;
    const text = sys.readFile(path, &buf) orelse return .{};
    return Settings.parse(text);
}

pub fn saveSettings(s: Settings) void {
    _ = linux.mkdir(sys.system.apps_dir, 0o755);
    saveSettingsTo(settings_file, s);
}

pub fn saveSettingsTo(path: [:0]const u8, s: Settings) void {
    var buf: [128]u8 = undefined;
    const content = s.formatBuf(&buf);
    if (content.len == 0) return;
    _ = linux.unlink(path);
    sys.files.writeNew(path, content) catch {};
}

/// Resolves which `Device` in `devices` should be used for `settings`.
/// Prefers an exact match on `settings.output()`, then Bluetooth, then USB
/// audio, then headphones, then HDMI/first available device.
pub fn activeDevice(devices: *const Devices, settings: *const Settings) ?Device {
    const items = devices.slice();
    if (items.len == 0) return null;
    const wanted = settings.output();
    if (wanted.len > 0) {
        for (items) |d| {
            if (std.mem.eql(u8, d.id(), wanted)) return d;
        }
    }
    for (items) |d| if (d.kind == .bluetooth) return d;
    for (items) |d| if (d.kind == .usb) return d;
    for (items) |d| if (d.kind == .headphones) return d;
    return items[0];
}

/// The sound settings, as the sound manager has them: they come as they
/// change (its "settings" topic, the current ones first), and are changed
/// by asking it ("set"), which applies and keeps them. Its `fd`, while
/// connected, is readable when `poll` has something.
pub const SettingsLink = struct {
    sub: Subscription = .{},
    /// The manager's socket (another, for testing).
    path: []const u8 = stream.socket_path,

    const Subscription = sys.ipc.Subscription(Settings, stream.socket_path, stream.service, settings_topic);

    pub fn deinit(l: *SettingsLink) void {
        l.sub.deinit();
    }

    /// Connects (if not yet): the current settings come soon after.
    pub fn connect(l: *SettingsLink) void {
        _ = l.sub.connectTo(l.path);
    }

    pub fn fd(l: *const SettingsLink) ?linux.fd_t {
        return l.sub.fd;
    }

    /// The latest settings come, if any did.
    pub fn poll(l: *SettingsLink) ?Settings {
        return l.sub.pollFrom(l.path);
    }

    /// Asks for `s`; false if the manager cannot be reached.
    pub fn set(l: *SettingsLink, s: Settings) bool {
        l.connect();
        const c = &(l.sub.client orelse return false);
        c.oneway("set", s) catch {
            l.sub.deinit();
            return false;
        };
        return true;
    }
};

/// The sound manager's topic of the settings.
pub const settings_topic = "settings";

// --- Streaming WAV & Test Tone Player ----------------------------------------

pub const Player = struct {
    fd: linux.fd_t = -1,
    owns_fd: bool = false,
    mem_bytes: ?[]const u8 = null,
    tone_Active: bool = false,
    header: wav.Header,
    playing: bool = true,
    ended: bool = false,
    /// Current playback frame position (`0..header.totalFrames()`).
    current_frame: u64 = 0,
    /// Highest source frame already written to the ALSA hardware buffer.
    fed_frame: u64 = 0,
    /// Monotonic timestamp (ns) corresponding to frame 0 of the current play run.
    start_ns: i128 = 0,
    /// Its sound, to the sound manager (which mixes it with others', at
    /// the volume the settings say).
    out: ?Stream = null,

    /// Opens a `.wav` file descriptor for streaming playback.
    pub fn open(fd: linux.fd_t) ?Player {
        var hdr_buf: [4096]u8 = undefined;
        const n = sys.check(linux.pread(fd, &hdr_buf, hdr_buf.len, 0)) catch return null;
        if (n < 44) return null;
        const header = wav.parseHeader(hdr_buf[0..n]) orelse return null;
        if (header.totalFrames() == 0) return null;

        var p: Player = .{
            .fd = fd,
            .header = header,
        };
        p.openHardware();
        return p;
    }

    /// Opens an in-memory `.wav` byte slice for playback (used in tests).
    pub fn openBytes(bytes: []const u8) ?Player {
        const header = wav.parseHeader(bytes) orelse return null;
        if (header.totalFrames() == 0) return null;
        return .{
            .mem_bytes = bytes,
            .header = header,
        };
    }

    /// Opens an in-memory `.wav` to play on the active output (as the sound
    /// settings have it). `bytes` must stay as they are while it plays.
    pub fn openMemory(bytes: []const u8) ?Player {
        var p = openBytes(bytes) orelse return null;
        p.openHardware();
        return p;
    }

    /// Opens a synthesized two-note chime (C5 -> G5, 400 ms at 48 kHz) for the
    /// Settings "Test sound" button.
    pub fn openTestTone() Player {
        const rate: u32 = 48000;
        const frames: u32 = (rate * 400) / 1000; // 400 ms
        var p: Player = .{
            .tone_Active = true,
            .header = .{
                .encoding = .pcm_s16le,
                .channels = 2,
                .sample_rate = rate,
                .bits_per_sample = 16,
                .block_align = 4,
                .data_offset = 0,
                .data_size = frames * 4,
            },
        };
        p.openHardware();
        return p;
    }

    fn openHardware(p: *Player) void {
        p.out = Stream.open(p.header.sample_rate);
    }

    pub fn close(p: *Player) void {
        if (p.out) |*o| {
            o.close();
            p.out = null;
        }
        if (p.owns_fd and p.fd >= 0) {
            sys.close(p.fd);
            p.fd = -1;
        }
    }

    pub fn durationMs(p: *const Player) u64 {
        return p.header.durationMs();
    }

    pub fn positionMs(p: *const Player) u64 {
        if (p.header.sample_rate == 0) return 0;
        return (p.current_frame * 1000) / p.header.sample_rate;
    }

    pub fn progress(p: *const Player) f32 {
        const total = p.header.totalFrames();
        if (total == 0) return 0;
        return std.math.clamp(
            @as(f32, @floatFromInt(p.current_frame)) / @as(f32, @floatFromInt(total)),
            0.0,
            1.0,
        );
    }

    pub fn togglePlay(p: *Player) void {
        if (p.ended) {
            p.current_frame = 0;
            p.fed_frame = 0;
            p.ended = false;
            p.playing = true;
            p.start_ns = 0;
            if (p.out) |*o| o.drop();
            return;
        }
        p.playing = !p.playing;
        p.start_ns = 0;
        if (!p.playing) {
            if (p.out) |*o| o.drop();
            p.fed_frame = p.current_frame;
        }
    }

    pub fn seekMs(p: *Player, target_ms: u64) void {
        const total = p.header.totalFrames();
        if (total == 0) return;
        const target_frame = @min((target_ms * p.header.sample_rate) / 1000, total);
        p.current_frame = target_frame;
        p.fed_frame = target_frame;
        p.ended = target_frame >= total;
        if (p.ended) p.playing = false;
        p.start_ns = 0;
        if (p.out) |*o| o.drop();
    }

    pub fn seekRelativeMs(p: *Player, delta_ms: i64) void {
        const cur: i64 = @intCast(p.positionMs());
        const next: u64 = @intCast(@max(0, cur + delta_ms));
        p.seekMs(next);
    }

    /// Advances audio playback according to monotonic clock `now_ns`, sending
    /// decoded frames to the sound manager. Returns the number of
    /// milliseconds until the next wakeup, or `null` when paused or finished.
    pub fn step(p: *Player, now_ns: i128) ?u32 {
        if (!p.playing) return null;
        const total = p.header.totalFrames();
        if (total == 0 or p.header.sample_rate == 0) {
            p.playing = false;
            p.ended = true;
            return null;
        }

        const frame_ns: i128 = @divTrunc(std.time.ns_per_s, @as(i128, p.header.sample_rate));
        if (p.start_ns == 0) {
            p.start_ns = now_ns - @as(i128, p.current_frame) * frame_ns;
        }

        const elapsed_ns = @max(@as(i128, 0), now_ns - p.start_ns);
        var wall_frame: u64 = @intCast(@divTrunc(elapsed_ns, @max(frame_ns, 1)));
        // The sound manager taking nothing (Bluetooth headphones starting,
        // say): the clock waits for it, so what is not yet sent still is,
        // rather than the end coming first.
        if (p.out != null and wall_frame > p.fed_frame and p.fed_frame < total) {
            p.start_ns += @as(i128, @intCast(wall_frame - p.fed_frame)) * frame_ns;
            wall_frame = p.fed_frame;
        }
        p.current_frame = @min(wall_frame, total);

        if (p.out != null) p.feed();

        if (p.current_frame >= total) {
            p.current_frame = total;
            p.playing = false;
            p.ended = true;
            return null;
        }

        return 16;
    }

    /// Sends what is next to the sound manager: as far ahead of where it is
    /// as the stream takes (the manager keeps it only a little ahead of
    /// what is heard), and no further than `lookahead_ms`.
    fn feed(p: *Player) void {
        const out = &(p.out orelse return);
        const total = p.header.totalFrames();
        const max_target = @min(total, p.current_frame + (p.header.sample_rate * lookahead_ms) / 1000);
        var frames: [512][2]i16 = undefined;
        while (p.fed_frame < max_target) {
            const want = @min(@as(usize, @intCast(max_target - p.fed_frame)), frames.len);
            const decoded = p.readSourceFrames(p.fed_frame, frames[0..want]);
            if (decoded == 0) {
                p.fed_frame = total;
                break;
            }
            const written = out.write(frames[0..decoded]);
            p.fed_frame += written;
            if (written < decoded) break;
        }
    }

    fn readSourceFrames(p: *Player, start_frame: u64, out: [][2]i16) usize {
        if (p.tone_Active) {
            return synthesizeTestTone(start_frame, p.header.totalFrames(), p.header.sample_rate, out);
        }
        const bpf: u64 = p.header.bytesPerFrame();
        if (bpf == 0) return 0;
        const byte_offset = p.header.data_offset + start_frame * bpf;
        const max_bytes_avail = if (start_frame * bpf < p.header.data_size)
            p.header.data_size - start_frame * bpf
        else
            0;
        if (max_bytes_avail == 0) return 0;

        var raw_buf: [512 * 16]u8 = undefined;
        const max_frames_in_buf = raw_buf.len / @as(usize, @intCast(bpf));
        const frames_to_read = @min(out.len, max_frames_in_buf);
        const bytes_to_read: usize = @intCast(@min(@as(u64, frames_to_read) * bpf, max_bytes_avail));
        if (bytes_to_read == 0) return 0;

        if (p.mem_bytes) |mem| {
            const start_usize: usize = @intCast(byte_offset);
            if (start_usize >= mem.len) return 0;
            const end_usize = @min(mem.len, start_usize + bytes_to_read);
            return wav.decodeFrames(p.header, mem[start_usize..end_usize], out);
        }
        if (p.fd >= 0) {
            const n = sys.check(linux.pread(p.fd, &raw_buf, bytes_to_read, @intCast(byte_offset))) catch return 0;
            if (n == 0) return 0;
            return wav.decodeFrames(p.header, raw_buf[0..n], out);
        }
        return 0;
    }
};

/// Generates a two-note chime (C5 523.25 Hz for the first half, G5 783.99 Hz
/// for the second half) with a soft envelope.
/// How far ahead of what is heard a player sends (a stream's socket holds
/// that, and more: see `stream.send_buffer`).
const lookahead_ms = 120;

pub fn synthesizeTestTone(start_frame: u64, total_frames: u64, sample_rate: u32, out: [][2]i16) usize {
    if (start_frame >= total_frames or sample_rate == 0) return 0;
    const count = @min(out.len, @as(usize, @intCast(total_frames - start_frame)));
    const half = total_frames / 2;
    const rate_f: f32 = @floatFromInt(sample_rate);

    for (0..count) |i| {
        const frame = start_frame + i;
        const in_note = if (frame < half) frame else frame - half;
        const note_len = if (frame < half) half else total_frames - half;
        const freq: f32 = if (frame < half) 523.25 else 783.99;

        const t: f32 = @as(f32, @floatFromInt(in_note)) / rate_f;
        const attack: f32 = @min(1.0, @as(f32, @floatFromInt(in_note)) / (rate_f * 0.008));
        const decay: f32 = 1.0 - (@as(f32, @floatFromInt(in_note)) / @as(f32, @floatFromInt(@max(note_len, 1)))) * 0.75;
        const env = attack * decay;
        const sample_f = @sin(t * freq * 2.0 * std.math.pi) * env * 12000.0;
        const sample: i16 = @intFromFloat(std.math.clamp(sample_f, -32767.0, 32767.0));
        out[i] = .{ sample, sample };
    }
    return count;
}

const testing = std.testing;

test {
    _ = wav;
    _ = alsa;
    _ = stream;
    _ = mixer;
    _ = aac;
    _ = mp3;
    _ = sbc;
}

test "classifyCard identifies Headphones, HDMI and USB audio outputs" {
    var buf: [48]u8 = undefined;
    const hp = classifyCard("Headphones", "bcm2835_headpho", "bcm2835 Headphones", "bcm2835 Headphones", &buf);
    try testing.expectEqual(Kind.headphones, hp.kind);
    try testing.expectEqualStrings("Headphones", hp.label);

    const hdmi = classifyCard("vc4hdmi", "vc4-hdmi", "vc4-hdmi", "vc4-hdmi", &buf);
    try testing.expectEqual(Kind.hdmi, hdmi.kind);
    try testing.expectEqualStrings("HDMI", hdmi.label);

    const hdmi1 = classifyCard("vc4hdmi0", "vc4-hdmi", "vc4-hdmi-0", "vc4-hdmi-0", &buf);
    try testing.expectEqual(Kind.hdmi, hdmi1.kind);
    try testing.expectEqualStrings("HDMI 1", hdmi1.label);

    const usb_dac = classifyCard("DAC", "USB-Audio", "USB Audio DAC", "Burr-Brown USB Audio DAC at usb-1.2", &buf);
    try testing.expectEqual(Kind.usb, usb_dac.kind);
    try testing.expectEqualStrings("USB Audio DAC", usb_dac.label);
}

test "Settings round-trips volume, mute and output device" {
    var s: Settings = .{ .volume = 65, .muted = true };
    s.setOutput("Headphones");
    var buf: [128]u8 = undefined;
    const text = s.formatBuf(&buf);
    const parsed = Settings.parse(text);
    try testing.expect(s.eql(&parsed));
    try testing.expectEqual(@as(u8, 65), parsed.volume);
    try testing.expect(parsed.muted);
    try testing.expectEqualStrings("Headphones", parsed.output());
}

test "Player plays, pauses, seeks and replays WAV audio" {
    var wav_bytes: [44 + 4800 * 4]u8 = @splat(0);
    wav.writePcm16Header(wav_bytes[0..44], 4800, 2, 4800); // 1.0 second
    var player = Player.openBytes(&wav_bytes).?;
    defer player.close();

    try testing.expectEqual(@as(u64, 1000), player.durationMs());
    try testing.expectEqual(@as(u64, 0), player.positionMs());
    try testing.expect(player.playing);

    const t0: i128 = 1_000_000_000;
    try testing.expectEqual(@as(?u32, 16), player.step(t0));
    try testing.expectEqual(@as(?u32, 16), player.step(t0 + 500 * std.time.ns_per_ms));
    try testing.expectEqual(@as(u64, 500), player.positionMs());

    // Seek forward 250 ms.
    player.seekRelativeMs(250);
    try testing.expectEqual(@as(u64, 750), player.positionMs());

    // Reach the end.
    _ = player.step(t0 + 1_000 * std.time.ns_per_ms);
    try testing.expectEqual(@as(?u32, null), player.step(t0 + 1_300 * std.time.ns_per_ms));
    try testing.expect(player.ended);
    try testing.expect(!player.playing);

    // Toggle play after ended restarts from 0.
    player.togglePlay();
    try testing.expect(player.playing);
    try testing.expect(!player.ended);
    try testing.expectEqual(@as(u64, 0), player.positionMs());
}

test "the test tone is all sent, however long the sound manager takes nothing" {
    var fds: [2]i32 = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0, &fds));
    defer sys.close(fds[1]);
    const size: i32 = stream.send_buffer;
    _ = linux.setsockopt(fds[0], linux.SOL.SOCKET, linux.SO.SNDBUF, std.mem.asBytes(&size), @sizeOf(i32));
    var player = Player.openTestTone();
    defer player.close();
    if (player.out) |*o| o.close();
    player.out = .{ .fd = fds[0], .rate = 48000 };
    const total = player.header.totalFrames();

    // Nothing taken for a second (the tone is 400 ms): it waits.
    const t0: i128 = 1_000_000_000;
    var t = t0;
    while (t < t0 + std.time.ns_per_s) : (t += 16 * std.time.ns_per_ms) {
        try testing.expect(player.step(t) != null);
    }
    try testing.expect(player.fed_frame < total);
    try testing.expect(player.current_frame <= player.fed_frame);

    // Then taken as it is played: all of it reaches the other end.
    var got: usize = 0;
    var buf: [65536]u8 = undefined;
    while (player.step(t) != null) : (t += 16 * std.time.ns_per_ms) {
        const rc = linux.read(fds[1], &buf, buf.len);
        if (linux.errno(rc) == .SUCCESS) got += rc;
        try testing.expect(t < t0 + 10 * std.time.ns_per_s);
    }
    while (true) {
        const rc = linux.read(fds[1], &buf, buf.len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        got += rc;
    }
    try testing.expectEqual(total * 4, got);
}

test "the settings link hears the settings as they change, and asks for others" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-sound-settings-{d}", .{linux.getpid()}, 0);
    var server = try sys.ipc.Server.listen(testing.allocator, path, stream.service, 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    var link: SettingsLink = .{ .path = path };
    defer link.deinit();
    link.connect();
    try testing.expect(link.fd() != null);
    try testing.expect(link.poll() == null);

    var asked: ?Settings = null;
    var told = false;
    var wanted: Settings = .{ .volume = 35, .muted = true };
    wanted.setOutput("bluetooth");
    var heard: ?Settings = null;
    var turns: usize = 0;
    while (heard == null or asked == null) : (turns += 1) {
        try testing.expect(turns < 100);
        var fds: [1 + sys.ipc.Server.max_clients]linux.pollfd = undefined;
        const n = server.pollFds(&fds);
        _ = linux.poll(&fds, n, 20);
        server.ready(fds[0..n]);
        while (server.next()) |call| {
            try testing.expectEqualStrings("set", call.frame.name);
            var scratch: [64]u8 = undefined;
            var fba: std.heap.FixedBufferAllocator = .init(&scratch);
            asked = try call.frame.as(Settings, fba.allocator());
        }
        // Subscribed: told the settings as they are, once.
        if (!told and server.subscribed(0, settings_topic)) {
            server.eventTo(0, settings_topic, Settings{ .volume = 60 });
            told = true;
        }
        if (link.poll()) |s| {
            heard = s;
            try testing.expect(link.set(wanted));
        }
    }
    try testing.expectEqual(@as(u8, 60), heard.?.volume);
    try testing.expect(asked.?.eql(&wanted));
}

test "a screen plays sound if its ELD has audio formats" {
    // The Dell S2330MX: DVI-like, no speakers.
    try testing.expect(!eldPlays("monitor_name\t\tDELL S2330MX\nconnection_type\t\tHDMI\nsad_count\t\t0\n"));
    try testing.expect(eldPlays("monitor_present\t\t1\nmonitor_name\t\tTV\nsad_count\t\t1\nsad0_coding_type\t[0x1] LPCM\n"));
    try testing.expect(!eldPlays("monitor_present\t\t0\n"));
    // No screen at all.
    try testing.expect(!eldPlays(""));
}
