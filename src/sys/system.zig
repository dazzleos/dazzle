//! The system manager's protocol. Init runs the manager
//! (src/init/system.zig), which on the first run prepares the SD card's
//! free space for files and sets the computer's name, and later installs
//! updates of the system into the OS slot not in use. It listens on a
//! socket, /os/sockets/system, and answers only the setup and settings
//! apps, checked by the program the connecting process runs.
//!
//! The protocol is `sys.ipc`'s, service "system". Each request
//! (`Request`) is a call named after it, its payload the arguments, and
//! answered with the `Report` after it; a client may subscribe to
//! "status", the `Report` each time it changes:
//!
//!     status
//!     prepare                  give the card's free space a filesystem (setup)
//!     hostname(Hostname)       name the computer (setup)
//!     finish(Hostname)         name the computer, and finish setting up (setup)
//!     update(Update)           install the system in update_archive, whose
//!                              SHA-256 and Ed25519 signature these are,
//!                              into the slot not in use, and start that
//!                              slot next time (settings, and the shell)
//!     restart                  restart the computer (settings, the shell)
//!     setup_again              have setup run at the next start (it
//!                              is marked unfinished: the card's files
//!                              are kept), and restart (the shell, for
//!                              remote control: for trying setup)
//!     boot('a' or 'b')         start that OS slot next time (settings):
//!                              the other slot is tried, as an update is,
//!                              so if it does not start the running one
//!                              comes back; the running one undoes that
//!     power_off                turn the computer off (the shell's quick
//!                              settings, and settings)
//!     locale(locale.Settings)  the language, keyboard and time zone
//!                              (setup and settings): kept in
//!                              /data/system/locale (once there is a /data)
//!     video_memory(MiB)        how much memory the GPU may have, from the
//!                              next start (settings): see `video_memory`
//!     orientation(port, orientation)
//!                              the display's on that port (settings): the
//!                              shell turns to it at once, and the boot
//!                              screen from the next start
//!     log_server(on)           serve the log over HTTP, or not (settings)
//!     software_keys(keys)      the public keys trusted besides the
//!                              built-in one, a custom software server's
//!                              (settings, and the shell for remote
//!                              control's /source): kept in
//!                              /data/system/software-keys, written before
//!                              the request is answered. The manager keeps
//!                              them because they say what it will install
//!                              as the system.
//!     parental_on(password, limits)
//!                              turn parental controls on (settings), the
//!                              password to unlock from now on
//!     parental_off(password)   turn them off, unlocking (settings, and the
//!                              shell's lock screen)
//!     parental_bonus(password, minutes)
//!                              more time today (settings)
//!
//! A client the manager does not serve, or a request it does not serve
//! that client, fails "denied"; one that is not right, "bad_arguments".
//!
//! "storage" is how the card's free space is: "none" (there is no card),
//! "unprepared", "preparing" with how far it has got (in percent),
//! "ready", or "failed" with why. "slot" is the OS slot running, "next" the
//! one the firmware starts next time (config.txt's os_prefix), and
//! "version" what each slot holds ("-": nothing, or not known). "update"
//! is how installing an update goes: "none", "installing", "ready" (the
//! next start runs it) or "failed" with why ("did_not_start" when it was
//! installed but did not work, and the system before is running again).
//! "failed_start" is the slot that last did not start properly, and how
//! its shell stopped (see `Stop`); its log is `failed_start_log`.
//! "video_memory" is the memory the GPU may have now and from the next
//! start, in MiB ("-": not known). "orientation" is each port's display's
//! (as it is kept, for the next start too). "parental" is whether parental
//! controls are on, and their limits; "parental_status" whether the
//! computer is locked ("none", "time" or "downtime"), when it will lock
//! and when it may be used again (seconds since 1970, by the manager's
//! clock), the minutes used and allowed today, the bonus minutes, and
//! the manager's clock less the system's (see `sys.parental`). The answer
//! to a request with a password says whether it was right (`password`).

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");
const locale = @import("locale");
const parental = @import("parental.zig");

/// The manager's socket.
pub const socket_path = "/os/sockets/system";

/// The programs the manager answers.
pub const setup_program = "/os/shell/dazzle-setup";
pub const settings_program = "/os/shell/dazzle-settings";
pub const shell_program = "/os/shell/dazzle-shell";

/// Where the card's free space is mounted, and the files in it.
pub const data_dir = "/data";
/// The system's settings (owned by root).
pub const config_dir = "/data/system";
/// The computer's name.
pub const hostname_file = "/data/system/hostname";
/// There once setup has finished.
pub const setup_done_file = "/data/system/setup-done";
/// "on" to serve the log over HTTP (see init's logserver.zig), which
/// Settings turns on and off; off without it.
pub const log_server_file = "/data/system/log-server";
/// On the kernel's command line, serves the log over HTTP whatever
/// `log_server_file` says (as `zig build qemu` does, having no card).
pub const log_server_cmdline = "dazzle.log_server=on";

/// Whether the log is to be served over HTTP: the kernel's command line
/// has `log_server_cmdline`, or `log_server_file` says "on".
pub fn logServerOn() bool {
    return logServerForced() or logServerChosen();
}

/// Whether the kernel's command line has `log_server_cmdline`.
pub fn logServerForced() bool {
    var buf: [1024]u8 = undefined;
    const cmdline = sys.readFile("/proc/cmdline", &buf) orelse return false;
    var words = std.mem.tokenizeAny(u8, cmdline, " \n");
    while (words.next()) |w| if (std.mem.eql(u8, w, log_server_cmdline)) return true;
    return false;
}

/// Whether `log_server_file` says "on".
pub fn logServerChosen() bool {
    var buf: [16]u8 = undefined;
    const text = sys.readFile(log_server_file, &buf) orelse return false;
    return std.mem.eql(u8, std.mem.trim(u8, text, " \n"), "on");
}

/// The Ed25519 public keys trusted besides the built-in one, 64 hex
/// digits each, one a line: a custom software server's. The manager
/// writes it (`software_keys`), as it gates what the manager will install
/// as the system; everyone else only reads it.
pub const software_keys_file = "/data/system/software-keys";
/// Where the keys were kept before: the apps' folder, which the user can
/// write, so a program running as the user could add its own and have the
/// manager install what it signed. Removed when it is found (the key has
/// to be given again, in Settings).
pub const old_software_keys_file = apps_dir ++ "/.keys";
/// A public key as hex, and the most that are kept.
pub const key_hex_len = 64;
pub const max_keys = 16;

/// The log of the last start that did not work (an OS slot tried, whose
/// shell did not run): see init's bootlog.zig. Anyone's to read.
pub const failed_start_log = "/data/system/start-failed.log";
/// The user's files.
pub const user_dir = "/data/user";
/// The apps installed, each in its own folder: /data/apps/<name>/<name> is
/// its program (the user's).
pub const apps_dir = data_dir ++ "/apps";
/// Where Settings downloads updates (the user's).
pub const update_dir = "/data/update";
/// An update: the files of an OS slot, as a tar archive of the folder "os",
/// compressed with xz (see tools/mkos.zig).
pub const update_archive = update_dir ++ "/dazzle-os.tar.xz";

/// Video memory: the kernel's CMA pool, which every buffer the GPU uses
/// comes from (the V3D has no MMU), and which the rest of the system can
/// use only for memory it can move. Its size is cma=<n>M on the kernel's
/// command line, the slots' cmdline.txt, so a change applies from the next
/// start (and updates keep it: they copy the running slot's command line).
/// The sizes offered, in MiB.
pub const video_memory_sizes = [_]u16{ 64, 96, 128, 192, 256, 384, 512 };

/// The video memory a computer with `ram_mib` of memory is given until
/// someone chooses (`video_memory_chosen_file`): more on those with more
/// (a Pi 4 or 400 with 4 GB has room for the GPU to have plenty, as the
/// Raspberry Pi's own system gives it).
pub fn defaultVideoMemory(ram_mib: u64) u16 {
    if (ram_mib >= 3 * 1024) return 512;
    if (ram_mib >= 3 * 512) return 256;
    return 128;
}

/// There when someone has chosen the video memory (in Settings), which is
/// then kept as it is.
pub const video_memory_chosen_file = "/data/system/video-memory-chosen";

/// Where a display is connected: a monitor on HDMI (the Pi 4 and 5 have
/// two ports), or a display attached to the board (DSI: the Touch Display
/// 2). Each keeps its own orientation, so a touchscreen is the way it was
/// when a monitor is unplugged from beside it.
pub const Port = enum {
    hdmi0,
    hdmi1,
    dsi,

    /// The port of a DRM connector: DSI, or HDMI's first or second
    /// (`index`, from 1, as DRM numbers connectors of a type).
    pub fn of(dsi_: bool, index: u32) Port {
        if (dsi_) return .dsi;
        return if (index >= 2) .hdmi1 else .hdmi0;
    }
};

/// Each port's display's orientation.
pub const Orientations = std.EnumArray(Port, Orientation);

/// Which way the screen is: wider than tall, or taller; and either way
/// up (flipped: turned half round, for a display mounted upside down). A
/// display the other way (the Touch Display 2 is upright; a monitor wide)
/// is turned a quarter, by the boot screen and the shell (see `turn`).
/// Each port's is kept on the kernel's command line (`orientation_arg`
/// and the port: dazzle.orientation.dsi=portrait), which both can read
/// from the start; failing that the one for all (dazzle.orientation=, as
/// it was once kept), or landscape. Changed, the shell turns at once (it
/// follows the system manager's report), the boot screen from the next
/// start.
pub const Orientation = enum {
    landscape,
    portrait,
    landscape_flipped,
    portrait_flipped,

    /// Whether it is taller than wide.
    pub fn isPortrait(o: Orientation) bool {
        return o == .portrait or o == .portrait_flipped;
    }

    /// Whether it is the other way up.
    pub fn isFlipped(o: Orientation) bool {
        return o == .landscape_flipped or o == .portrait_flipped;
    }

    /// Landscape or portrait (`portrait`), either way up (`flipped`).
    pub fn of2(portrait_: bool, flipped: bool) Orientation {
        return if (portrait_) (if (flipped) .portrait_flipped else .portrait) else (if (flipped) .landscape_flipped else .landscape);
    }

    /// How a display `width` by `height` is turned for it: a quarter if
    /// it is the other way (taller, for landscape), and half round more
    /// if flipped.
    pub fn turn(o: Orientation, width: u32, height: u32) Turn {
        const quarter: u2 = @intFromBool((height > width) != o.isPortrait());
        const half: u2 = if (o.isFlipped()) 2 else 0;
        return @enumFromInt(quarter +% half);
    }

    /// The orientations a kernel command line gives.
    pub fn of(cmdline: []const u8) Orientations {
        var all: Orientation = .landscape;
        var each: std.EnumArray(Port, ?Orientation) = .initFill(null);
        var it = std.mem.tokenizeAny(u8, cmdline, " \n");
        while (it.next()) |arg| {
            if (!std.mem.startsWith(u8, arg, orientation_arg)) continue;
            const rest = arg[orientation_arg.len..];
            if (std.mem.startsWith(u8, rest, "=")) {
                all = std.meta.stringToEnum(Orientation, rest[1..]) orelse all;
                continue;
            }
            if (!std.mem.startsWith(u8, rest, ".")) continue;
            const eq = std.mem.indexOfScalar(u8, rest, '=') orelse continue;
            const port = std.meta.stringToEnum(Port, rest[1..eq]) orelse continue;
            each.set(port, std.meta.stringToEnum(Orientation, rest[eq + 1 ..]) orelse continue);
        }
        var found: Orientations = .initFill(all);
        for (std.enums.values(Port)) |p| if (each.get(p)) |o| found.set(p, o);
        return found;
    }

    /// This start's (from /proc/cmdline).
    pub fn now() Orientations {
        var buf: [1024]u8 = undefined;
        const rc = linux.open("/proc/cmdline", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return .initFill(.landscape);
        const fd: linux.fd_t = @intCast(rc);
        defer _ = linux.close(fd);
        const n = linux.read(fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS) return .initFill(.landscape);
        return of(buf[0..n]);
    }

    /// Whether a display `width` by `height` is on its side for it (the
    /// screen as wide as the display is tall).
    pub fn turns(o: Orientation, width: u32, height: u32) bool {
        return o.turn(width, height).sideways();
    }
};

/// How the screen is turned on the display: by quarters, clockwise as the
/// display shows it (a quarter: the screen's left along the display's
/// bottom, its top along the display's left).
pub const Turn = enum(u2) {
    none,
    quarter,
    half,
    three_quarters,

    /// Whether the screen is on its side (as wide as the display is tall).
    pub fn sideways(t: Turn) bool {
        return t == .quarter or t == .three_quarters;
    }

    /// Where the screen's point (`x`, `y`) is on the display, `w` by `h`
    /// (as the display has them: its last pixel's, for pixels; its size,
    /// for edges).
    pub fn toDisplay(t: Turn, x: i32, y: i32, w: i32, h: i32) [2]i32 {
        return switch (t) {
            .none => .{ x, y },
            .quarter => .{ y, h - x },
            .half => .{ w - x, h - y },
            .three_quarters => .{ w - y, x },
        };
    }

    /// Where a point on the display (`x`, `y`, from 0 to 1 across and
    /// down it, as a touchscreen reports them) is on the screen (0 to 1).
    pub fn toScreen(t: Turn, x: f64, y: f64) [2]f64 {
        return switch (t) {
            .none => .{ x, y },
            .quarter => .{ 1 - y, x },
            .half => .{ 1 - x, 1 - y },
            .three_quarters => .{ y, 1 - x },
        };
    }

    /// The other way: where a point on the screen (0 to 1) is on the
    /// display (0 to 1).
    pub fn fromScreen(t: Turn, x: f64, y: f64) [2]f64 {
        return switch (t) {
            .none => .{ x, y },
            .quarter => .{ y, 1 - x },
            .half => .{ 1 - x, 1 - y },
            .three_quarters => .{ 1 - y, x },
        };
    }
};

/// The kernel command line's arguments for the orientations start so:
/// "dazzle.orientation.<port>=" (and "dazzle.orientation=", once kept for
/// every display).
pub const orientation_arg = "dazzle.orientation";

/// Whether `mib` may be chosen on a computer with `ram_mib` of memory (as
/// Linux has it): one of the sizes, and no more than half of it, so the
/// system and the apps keep enough.
pub fn videoMemoryAllowed(mib: u16, ram_mib: u64) bool {
    if (std.mem.indexOfScalar(u16, &video_memory_sizes, mib) == null) return false;
    return @as(u64, mib) * 2 <= ram_mib;
}

pub const StorageState = enum { none, unprepared, preparing, ready, failed };

pub const Failure = enum {
    none,
    /// Too little space after the system's partition.
    too_small,
    /// The partition table has no room for another partition.
    no_room,
    /// Reading or writing the card failed.
    io,
    /// The new filesystem could not be mounted.
    mount,

    pub fn label(f: Failure) []const u8 {
        return switch (f) {
            .none => "",
            .too_small => "there is too little free space on the card",
            .no_room => "the card's partition table is full",
            .io => "the card could not be written",
            .mount => "the new filesystem could not be used",
        };
    }
};

pub const Request = union(enum) {
    pub const Update = struct {
        /// The archive's SHA-256, in hex.
        sha256: [64]u8,
        /// The archive's Ed25519 signature, in hex.
        signature: [128]u8,
    };

    status,
    prepare,
    hostname: Hostname,
    finish: Hostname,
    update: Update,
    restart,
    /// Setup at the next start, and restart.
    setup_again,
    /// The OS slot to start next time.
    boot: u8,
    power_off,
    locale: locale.Settings,
    /// In MiB, one of `video_memory_sizes`.
    video_memory: u16,
    orientation: struct { port: Port, orientation: Orientation },
    /// Serve the log over HTTP, or not.
    log_server: bool,
    /// The keys trusted besides the built-in one (a custom software
    /// server's), replacing those kept.
    software_keys: SoftwareKeys,
    parental_on: struct { password: parental.Password, limits: parental.Limits },
    parental_off: parental.Password,
    parental_bonus: struct { password: parental.Password, minutes: u16 },

    /// Whether it is one the manager can do (its hostname a hostname, its
    /// slot a slot, ...): what comes over the socket is checked.
    pub fn valid(r: Request) bool {
        return switch (r) {
            .hostname, .finish => |h| h.len <= h.buf.len and Hostname.parse(h.slice()) != null,
            .boot => |slot| slot == 'a' or slot == 'b',
            .video_memory => |mib| std.mem.indexOfScalar(u16, &video_memory_sizes, mib) != null,
            .update => |u| hex(&u.sha256) and hex(&u.signature),
            .software_keys => |k| k.valid(),
            .parental_on => |on| on.password.valid() and on.limits.valid(),
            .parental_off => |password| password.valid(),
            .parental_bonus => |b| b.password.valid() and b.minutes > 0 and b.minutes <= parental.Limits.most_minutes,
            else => true,
        };
    }

    fn hex(digits: []const u8) bool {
        for (digits) |c| switch (c) {
            '0'...'9', 'a'...'f' => {},
            else => return false,
        };
        return true;
    }

    /// Whether `client` may ask this.
    pub fn allowedFor(r: Request, client: Client) bool {
        return switch (r) {
            .status => true,
            .prepare, .hostname, .finish => client == .setup,
            // The shell too: remote control installs updates and restarts.
            .update, .restart => client == .settings or client == .shell,
            // Remote control's (for trying setup).
            .setup_again => client == .shell,
            .boot, .video_memory, .orientation, .log_server, .parental_on, .parental_bonus => client == .settings,
            // The shell too: remote control's /source sets the key.
            .software_keys => client == .settings or client == .shell,
            // The shell's lock screen unlocks.
            .parental_off => client == .settings or client == .shell,
            .locale => client == .setup or client == .settings,
            .power_off => client == .shell or client == .settings,
        };
    }
};

pub const Client = enum { setup, settings, shell };

/// What an OS slot holds: when its source was committed (seconds since
/// 1970: newer systems have later times) and the commit (Dazzle's and the
/// kernel's, "<commit>-<kernel commit>"). The build writes it in the slot,
/// as "version": "<time> <commit>\n".
pub const Version = struct {
    time: u64 = 0,
    commit_buf: [40]u8 = @splat(0),
    commit_len: u8 = 0,

    pub const file_name = "version";

    pub fn commit(v: *const Version) []const u8 {
        return v.commit_buf[0..v.commit_len];
    }

    pub fn parse(text: []const u8) ?Version {
        var f = std.mem.tokenizeAny(u8, text, " \n");
        const time = std.fmt.parseInt(u64, f.next() orelse return null, 10) catch return null;
        return init(time, f.next() orelse return null);
    }

    pub fn init(time: u64, hash: []const u8) ?Version {
        if (hash.len == 0 or hash.len > 40) return null;
        for (hash) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-')) return null;
        var v: Version = .{ .time = time, .commit_len = @intCast(hash.len) };
        @memcpy(v.commit_buf[0..hash.len], hash);
        return v;
    }

    pub fn eql(a: *const Version, b: *const Version) bool {
        return std.mem.eql(u8, a.commit(), b.commit());
    }
};

pub const UpdateState = enum { none, installing, ready, failed };

/// How a tried system's shell stopped (see init's trial.zig): it exited,
/// with a status; it was killed, by a signal; or not known (the system
/// hung and the watchdog restarted it, the power went, or it stopped
/// before the shell ran).
pub const Stop = union(enum) {
    unknown,
    exited: u8,
    signal: u8,

    /// From the words after a trial's state ("exited 1", "signal 11").
    pub fn parse(f: anytype) Stop {
        const kind = f.next() orelse return .unknown;
        const n = std.fmt.parseInt(u8, f.next() orelse return .unknown, 10) catch return .unknown;
        if (std.mem.eql(u8, kind, "exited")) return .{ .exited = n };
        if (std.mem.eql(u8, kind, "signal")) return .{ .signal = n };
        return .unknown;
    }

    pub fn write(s: Stop, w: *std.Io.Writer) !void {
        switch (s) {
            .unknown => try w.writeAll("unknown"),
            .exited => |n| try w.print("exited {d}", .{n}),
            .signal => |n| try w.print("signal {d}", .{n}),
        }
    }

    /// In English, for the log.
    pub fn describe(s: Stop, buf: []u8) []const u8 {
        return switch (s) {
            .unknown => "it hung, lost power or stopped before its shell ran",
            .exited => |n| std.fmt.bufPrint(buf, "its shell exited with status {d}", .{n}) catch "its shell exited",
            .signal => |n| std.fmt.bufPrint(buf, "its shell was killed by {s}", .{signalName(n)}) catch "its shell was killed",
        };
    }
};

/// A signal's name ("SIGSEGV"); "a signal" if it is not a usual one.
pub fn signalName(n: u8) []const u8 {
    return switch (n) {
        1 => "SIGHUP",
        2 => "SIGINT",
        3 => "SIGQUIT",
        4 => "SIGILL",
        5 => "SIGTRAP",
        6 => "SIGABRT",
        7 => "SIGBUS",
        8 => "SIGFPE",
        9 => "SIGKILL",
        11 => "SIGSEGV",
        13 => "SIGPIPE",
        14 => "SIGALRM",
        15 => "SIGTERM",
        else => "a signal",
    };
}

/// The OS slot that last did not start properly, and how.
pub const FailedStart = struct {
    slot: u8,
    stop: Stop = .unknown,
};

pub const UpdateFailure = enum {
    none,
    /// The OS slots are not there (no card), or the other is still being made.
    busy,
    /// The archive is not there, or not what Settings downloaded.
    archive,
    /// Reading or writing the card failed.
    io,
    /// It was installed, but did not start properly: the system before it
    /// is running again.
    did_not_start,

    pub fn label(f: UpdateFailure) []const u8 {
        return switch (f) {
            .none => "",
            .busy => "the system cannot be updated yet",
            .archive => "the download was not right",
            .io => "the card could not be written",
            .did_not_start => "it did not start properly, so this version is running again",
        };
    }
};

/// A computer's name: 1 to 63 lowercase letters, digits and hyphens, not
/// starting or ending with a hyphen (a DNS label).
pub const Hostname = struct {
    buf: [63]u8 = @splat(0),
    len: u8 = 0,

    pub fn slice(h: *const Hostname) []const u8 {
        return h.buf[0..h.len];
    }

    pub fn parse(s: []const u8) ?Hostname {
        if (s.len == 0 or s.len > 63 or s[0] == '-' or s[s.len - 1] == '-') return null;
        for (s) |c| switch (c) {
            'a'...'z', '0'...'9', '-' => {},
            else => return null,
        };
        var h: Hostname = .{ .len = @intCast(s.len) };
        @memcpy(h.buf[0..s.len], s);
        return h;
    }
};

/// The public keys trusted besides the built-in one (`software_keys_file`),
/// as a request carries them: 64 hex digits each, one a line, none for
/// only the built-in key.
pub const SoftwareKeys = struct {
    buf: [max_keys * (key_hex_len + 1)]u8 = @splat(0),
    len: u16 = 0,

    pub fn slice(k: *const SoftwareKeys) []const u8 {
        return k.buf[0..k.len];
    }

    /// The keys in `text` (whitespace between them), or null if any is
    /// not a key, or there are too many.
    pub fn parse(text: []const u8) ?SoftwareKeys {
        var k: SoftwareKeys = .{};
        var n: usize = 0;
        var words = std.mem.tokenizeAny(u8, text, " \t\r\n");
        while (words.next()) |word| : (n += 1) {
            if (n >= max_keys or word.len != key_hex_len) return null;
            const from = k.len;
            for (word) |c| {
                if (!std.ascii.isHex(c)) return null;
                k.buf[k.len] = std.ascii.toLower(c);
                k.len += 1;
            }
            if (!isPublicKey(k.buf[from..k.len])) return null;
            k.buf[k.len] = '\n';
            k.len += 1;
        }
        return k;
    }

    /// Whether what came over the socket is keys as `parse` makes them.
    pub fn valid(k: SoftwareKeys) bool {
        if (k.len > k.buf.len) return false;
        const again = parse(k.buf[0..k.len]) orelse return false;
        return again.len == k.len and std.mem.eql(u8, again.slice(), k.buf[0..k.len]);
    }
};

/// Whether `hex` (64 hex digits) is an Ed25519 public key worth trusting:
/// a point on the curve, and not one of the few of small order (which
/// every signature would verify against).
fn isPublicKey(hex: []const u8) bool {
    const Ed25519 = std.crypto.sign.Ed25519;
    var bytes: [Ed25519.PublicKey.encoded_length]u8 = undefined;
    _ = std.fmt.hexToBytes(&bytes, hex) catch return false;
    _ = Ed25519.PublicKey.fromBytes(bytes) catch return false;
    const p = std.crypto.ecc.Edwards25519.fromBytes(bytes) catch return false;
    p.clearCofactor().rejectIdentity() catch return false;
    return true;
}

/// Parental controls, as the report says them (see `sys.parental`).
pub const Parental = struct {
    on: bool = false,
    limits: parental.Limits = .{},
    lock: parental.Lock = .none,
    /// When it will lock, while not locked; when it may be used again,
    /// while it is (seconds since 1970, by the manager's clock).
    lock_at: ?i64 = null,
    until: ?i64 = null,
    /// Minutes used today, and allowed (null: no limit), with the bonus
    /// minutes given.
    used: u32 = 0,
    allowed: ?u32 = null,
    bonus: u16 = 0,
    /// The manager's clock less the system's: not 0 while the clock is not
    /// set (it goes on from the last time the manager saw).
    clock_offset: i64 = 0,

    /// The manager's clock, by the system's.
    pub fn now(p: Parental, system_now: i64) i64 {
        return system_now + p.clock_offset;
    }
};

pub const Report = struct {
    storage: StorageState = .none,
    /// How far preparing has got, in percent.
    progress: u8 = 0,
    failure: Failure = .none,
    hostname: Hostname = .{},
    /// The OS slot running, and the one the firmware starts next.
    slot: ?u8 = null,
    next: ?u8 = null,
    /// What slots A and B hold.
    versions: [2]?Version = .{ null, null },
    update: UpdateState = .none,
    update_failure: UpdateFailure = .none,
    /// The slot that last did not start properly (its log is
    /// `failed_start_log`).
    failed_start: ?FailedStart = null,
    /// The language and keyboard chosen.
    locale: locale.Settings = .{},
    /// The memory the GPU may have now, and from the next start, in MiB.
    video_memory_now: ?u16 = null,
    video_memory_next: ?u16 = null,
    /// Each port's display's orientation (as kept for the next start,
    /// which the shell follows at once).
    orientations: Orientations = .initFill(.landscape),
    /// The log is served over HTTP (see `logServerOn`).
    log_server: bool = false,
    parental: Parental = .{},
    /// The password given with the request answered was right (or not);
    /// null if none was given.
    password: ?bool = null,
    /// The manager refused the client (as `ask` says; never sent).
    denied: bool = false,

    pub fn version(r: *const Report, slot: u8) ?*const Version {
        if (slot != 'a' and slot != 'b') return null;
        return if (r.versions[slot - 'a']) |*v| v else null;
    }

    /// Whether `v` is in either slot.
    pub fn holds(r: *const Report, v: *const Version) bool {
        for (&r.versions) |*s| if (s.*) |*have| if (have.eql(v)) return true;
        return false;
    }
};

/// The service's name.
pub const service = "system";

/// Sends the manager `request` and returns its report (`denied` if it was
/// refused); null if it cannot be reached, does not understand, or does
/// not answer within `timeout_ms`.
pub fn ask(request: Request, timeout_ms: u64) ?Report {
    return askAt(socket_path, request, timeout_ms);
}

pub fn askAt(path: []const u8, request: Request, timeout_ms: u64) ?Report {
    var mem: [8 * 1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&mem);
    var c = sys.ipc.Client.connect(fba.allocator(), path, service) catch return null;
    defer c.deinit();
    var scratch: [64]u8 = undefined;
    var arena: std.heap.FixedBufferAllocator = .init(&scratch);
    const answer = switch (request) {
        inline else => |args, tag| c.callWait(Report, @tagName(tag), args, arena.allocator(), timeout_ms),
    } catch return null;
    return switch (answer) {
        .ok => |r| r,
        .err => |e| if (std.mem.eql(u8, e.code, "denied")) .{ .denied = true } else null,
    };
}

/// A live connection to the system manager that receives a new `Report`
/// whenever the system state changes.
pub const Subscription = sys.ipc.Subscription(Report, socket_path, service, "status");

const testing = std.testing;

test "software keys: real public keys, and only so many" {
    const Ed25519 = std.crypto.sign.Ed25519;
    const kp = Ed25519.KeyPair.generateDeterministic("software-keys-test-seed-00000001".*) catch unreachable;
    var hex: [key_hex_len]u8 = undefined;
    _ = std.fmt.bufPrint(&hex, "{x}", .{&kp.public_key.toBytes()}) catch unreachable;

    const one = SoftwareKeys.parse(&hex).?;
    try testing.expectEqualStrings(&hex, std.mem.trimEnd(u8, one.slice(), "\n"));
    try testing.expect(one.valid());
    // No key: only the built-in one is trusted.
    try testing.expectEqual(@as(u16, 0), SoftwareKeys.parse("").?.len);
    try testing.expect((SoftwareKeys{}).valid());
    // Not hex, the wrong length, or not a point on the curve (00..00 has
    // order 4, 0100..00 is the identity: every signature verifies
    // against them).
    try testing.expect(SoftwareKeys.parse("nope") == null);
    try testing.expect(SoftwareKeys.parse(&@as([key_hex_len]u8, @splat('0'))) == null);
    try testing.expect(SoftwareKeys.parse("01" ++ &@as([key_hex_len - 2]u8, @splat('0'))) == null);
    // More than it keeps.
    var many: [max_keys + 1][key_hex_len + 1]u8 = undefined;
    for (&many) |*line| {
        @memcpy(line[0..key_hex_len], &hex);
        line[key_hex_len] = '\n';
    }
    try testing.expect(SoftwareKeys.parse(std.mem.sliceAsBytes(&many)) == null);

    // What came over the socket is checked as what `parse` makes: a
    // length past the buffer, or bytes that are not keys, are refused.
    var bad: SoftwareKeys = .{ .len = 3 };
    bad.buf[0..3].* = "abc".*;
    try testing.expect(!bad.valid());
    try testing.expect(!(SoftwareKeys{ .len = 9999 }).valid());

    // Settings sets them, and the shell for remote control's /source.
    try testing.expect(Request.allowedFor(.{ .software_keys = .{} }, .settings));
    try testing.expect(Request.allowedFor(.{ .software_keys = .{} }, .shell));
    try testing.expect(!Request.allowedFor(.{ .software_keys = .{} }, .setup));
    try testing.expect(Request.valid(.{ .software_keys = one }));
    try testing.expect(!Request.valid(.{ .software_keys = bad }));
}

test "hostnames" {
    try testing.expectEqualStrings("awesome-elephant", Hostname.parse("awesome-elephant").?.slice());
    try testing.expect(Hostname.parse("pi4") != null);
    try testing.expect(Hostname.parse("") == null);
    try testing.expect(Hostname.parse("-pi") == null);
    try testing.expect(Hostname.parse("pi-") == null);
    try testing.expect(Hostname.parse("My-Pi") == null);
    try testing.expect(Hostname.parse("pi.local") == null);
    try testing.expect(Hostname.parse(&@as([64]u8, @splat('a'))) == null);
}

test "requests checked, and who may ask what" {
    const h = Hostname.parse("awesome-elephant").?;
    try testing.expect((Request{ .hostname = h }).valid());
    var bad = h;
    bad.buf[0] = 'A';
    try testing.expect(!(Request{ .finish = bad }).valid());
    bad.len = 200;
    try testing.expect(!(Request{ .finish = bad }).valid());
    try testing.expect((Request{ .boot = 'b' }).valid());
    try testing.expect(!(Request{ .boot = 'c' }).valid());
    try testing.expect((Request{ .video_memory = 192 }).valid());
    try testing.expect(!(Request{ .video_memory = 100 }).valid());
    var upd: Request.Update = .{ .sha256 = @splat('f'), .signature = @splat('0') };
    try testing.expect((Request{ .update = upd }).valid());
    upd.sha256[3] = 'g';
    try testing.expect(!(Request{ .update = upd }).valid());
    const pw = parental.Password.of("sesaf").?;
    try testing.expect((Request{ .parental_on = .{ .password = pw, .limits = .{ .weekday = 60 } } }).valid());
    try testing.expect(!(Request{ .parental_on = .{ .password = pw, .limits = .{ .weekday = 2000 } } }).valid());
    try testing.expect(!(Request{ .parental_off = .{} }).valid());
    try testing.expect((Request{ .parental_bonus = .{ .password = pw, .minutes = 30 } }).valid());
    try testing.expect(!(Request{ .parental_bonus = .{ .password = pw, .minutes = 0 } }).valid());
    try testing.expect(Request.allowedFor(.setup_again, .shell));
    try testing.expect(!Request.allowedFor(.setup_again, .settings));
    try testing.expect(Request.allowedFor(.power_off, .shell));
    try testing.expect(Request.allowedFor(.power_off, .settings));
    try testing.expect(!Request.allowedFor(.power_off, .setup));
    try testing.expect(Request.allowedFor(.status, .settings));
    try testing.expect(!Request.allowedFor(.prepare, .settings));
    try testing.expect(!Request.allowedFor(.{ .locale = .{} }, .shell));
    try testing.expect(Request.allowedFor(.{ .locale = .{} }, .setup));
    try testing.expect(Request.allowedFor(.{ .hostname = h }, .setup));
    try testing.expect(!Request.allowedFor(.{ .hostname = h }, .settings));
    try testing.expect(!Request.allowedFor(.restart, .setup));
    try testing.expect(Request.allowedFor(.restart, .settings));
    try testing.expect(Request.allowedFor(.{ .boot = 'a' }, .settings));
    try testing.expect(!Request.allowedFor(.{ .boot = 'a' }, .shell));
    try testing.expect(!Request.allowedFor(.{ .video_memory = 128 }, .setup));
    try testing.expect(!Request.allowedFor(.{ .log_server = true }, .shell));
    try testing.expect(Request.allowedFor(.{ .parental_off = .{} }, .shell));
    try testing.expect(!Request.allowedFor(.{ .parental_on = .{ .password = pw, .limits = .{} } }, .shell));
}

test "orientations, slots and versions" {
    // Each port's from the command line; the one for all (as once kept)
    // where a port has none.
    try testing.expectEqual(Orientation.portrait, Orientation.of("cma=128M dazzle.orientation=portrait dazzle.slot=a").get(.hdmi0));
    try testing.expectEqual(Orientation.landscape, Orientation.of("cma=128M").get(.dsi));
    const each = Orientation.of("dazzle.orientation=portrait dazzle.orientation.hdmi0=landscape_flipped dazzle.orientation.vga=portrait dazzle.orientation.dsi=sideways");
    try testing.expectEqual(Orientation.landscape_flipped, each.get(.hdmi0));
    try testing.expectEqual(Orientation.portrait, each.get(.hdmi1));
    try testing.expectEqual(Orientation.portrait, each.get(.dsi));
    try testing.expectEqual(Port.hdmi0, Port.of(false, 1));
    try testing.expectEqual(Port.hdmi1, Port.of(false, 2));
    try testing.expectEqual(Port.dsi, Port.of(true, 1));
    // The Touch Display 2 (upright) is turned for landscape, a monitor for
    // portrait.
    try testing.expect(Orientation.landscape.turns(720, 1280));
    try testing.expect(!Orientation.landscape.turns(1920, 1080));
    try testing.expect(Orientation.portrait.turns(1920, 1080));
    // Flipped: half round more.
    try testing.expectEqual(Turn.half, Orientation.landscape_flipped.turn(1920, 1080));
    try testing.expectEqual(Turn.three_quarters, Orientation.portrait_flipped.turn(1920, 1080));
    try testing.expectEqual(Turn.three_quarters, Orientation.landscape_flipped.turn(720, 1280));
    try testing.expect(Orientation.portrait_flipped.turns(1920, 1080));
    try testing.expectEqual(Orientation.portrait_flipped, Orientation.of2(true, true));
    try testing.expectEqual(Orientation.landscape_flipped, Orientation.of("quiet dazzle.orientation=landscape_flipped").get(.dsi));

    const r: Report = .{ .slot = 'a', .next = 'b', .versions = .{ Version.parse("1791331200 de14aa2\n").?, Version.init(1791400000, "0123abc").? } };
    try testing.expectEqual(@as(u64, 1791331200), r.version('a').?.time);
    try testing.expectEqualStrings("0123abc", r.version('b').?.commit());
    try testing.expect(r.version('c') == null);
    try testing.expect(r.holds(&Version.init(5, "de14aa2").?));
    try testing.expect(!r.holds(&Version.init(5, "fffffff").?));
    try testing.expect(Version.parse("soon abc") == null);
    try testing.expect(Version.parse("12 a/b") == null);
    var how: [96]u8 = undefined;
    try testing.expectEqualStrings("its shell was killed by SIGSEGV", (Stop{ .signal = 11 }).describe(&how));
    try testing.expectEqualStrings("its shell exited with status 1", (Stop{ .exited = 1 }).describe(&how));
    try testing.expect(videoMemoryAllowed(256, 940));
    try testing.expect(!videoMemoryAllowed(256, 430));
    try testing.expect(videoMemoryAllowed(192, 430));
    try testing.expect(!videoMemoryAllowed(100, 940));
}

test "asked and subscribed to, through a manager" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-system-test-{d}", .{linux.getpid()}, 0);
    var server = try sys.ipc.Server.listen(testing.allocator, path, service, 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    // As the manager answers: a report after each request (a wrong
    // password said), "restart" refused, and the report published to
    // the subscriber once there is one.
    const Manager = struct {
        fn run(s: *sys.ipc.Server) void {
            var report: Report = .{ .storage = .preparing, .progress = 42, .hostname = Hostname.parse("awesome-elephant").?, .failed_start = .{ .slot = 'b', .stop = .{ .signal = 11 } } };
            report.orientations.set(.dsi, .portrait);
            report.parental = .{ .on = true, .limits = .{ .weekday = 90 }, .lock = .time, .until = 1794830400, .used = 90, .allowed = 90, .clock_offset = -5 };
            var answered: usize = 0;
            var published = false;
            while (answered < 3 or !published) {
                var fds: [1 + sys.ipc.Server.max_clients]linux.pollfd = undefined;
                const n = s.pollFds(&fds);
                _ = linux.poll(&fds, n, 50);
                s.ready(fds[0..n]);
                while (s.next()) |call| {
                    answered += 1;
                    var scratch: [64]u8 = undefined;
                    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
                    const tag = std.meta.stringToEnum(std.meta.Tag(Request), call.frame.name) orelse continue;
                    if (tag == .restart) {
                        s.fail(call, "denied", "");
                        continue;
                    }
                    if (tag == .parental_off) {
                        const pw = call.frame.as(parental.Password, fba.allocator()) catch unreachable;
                        report.password = std.mem.eql(u8, pw.slice(), "right");
                    }
                    s.reply(call, report);
                    report.password = null;
                }
                for (0..sys.ipc.Server.max_clients) |i| if (!published and s.subscribed(i, "status")) {
                    report.video_memory_next = 256;
                    s.publish("status", report);
                    published = true;
                };
            }
        }
    };
    const thread = try std.Thread.spawn(.{}, Manager.run, .{&server});
    const got = askAt(path, .status, 2000).?;
    try testing.expectEqual(StorageState.preparing, got.storage);
    try testing.expectEqual(@as(u8, 42), got.progress);
    try testing.expectEqualStrings("awesome-elephant", got.hostname.slice());
    try testing.expectEqual(FailedStart{ .slot = 'b', .stop = .{ .signal = 11 } }, got.failed_start.?);
    try testing.expectEqual(Orientation.portrait, got.orientations.get(.dsi));
    try testing.expectEqual(@as(?u16, 90), got.parental.limits.weekday);
    try testing.expectEqual(@as(i64, -5), got.parental.clock_offset);
    try testing.expect(got.password == null);
    try testing.expectEqual(@as(?bool, false), askAt(path, .{ .parental_off = parental.Password.of("wrong").? }, 2000).?.password);
    try testing.expect(askAt(path, .restart, 2000).?.denied);
    var sub: Subscription = .{};
    defer sub.deinit();
    _ = sub.connectTo(path).?;
    const deadline = sys.nowNs() + 2 * std.time.ns_per_s;
    const published = while (sys.nowNs() < deadline) {
        var pfd = [_]linux.pollfd{.{ .fd = sub.fd.?, .events = linux.POLL.IN, .revents = 0 }};
        _ = linux.poll(&pfd, 1, 100);
        if (sub.pollFrom(path)) |r| break r;
    } else null;
    thread.join();
    try testing.expectEqual(@as(?u16, 256), published.?.video_memory_next);
    // No manager: no answer.
    try testing.expect(askAt("/tmp/dazzle-system-test-none", .status, 200) == null);
}

test "video memory grows with the computer's memory until chosen" {
    try std.testing.expectEqual(@as(u16, 128), defaultVideoMemory(434));
    try std.testing.expectEqual(@as(u16, 128), defaultVideoMemory(948));
    try std.testing.expectEqual(@as(u16, 256), defaultVideoMemory(1900));
    try std.testing.expectEqual(@as(u16, 512), defaultVideoMemory(3800));
    try std.testing.expect(videoMemoryAllowed(defaultVideoMemory(3800), 3800));
    try std.testing.expect(videoMemoryAllowed(defaultVideoMemory(434), 434));
}

test "a screen turned on the display, and points on it back" {
    // A quarter: the screen's top left at the display's bottom left.
    try testing.expectEqual([2]i32{ 0, 1280 }, Turn.quarter.toDisplay(0, 0, 720, 1280));
    // Half: its top left at the display's bottom right.
    try testing.expectEqual([2]i32{ 1920, 1080 }, Turn.half.toDisplay(0, 0, 1920, 1080));
    // Three quarters: its top left at the display's top right.
    try testing.expectEqual([2]i32{ 720, 0 }, Turn.three_quarters.toDisplay(0, 0, 720, 1280));
    // And back, each way: a touch where the screen's point is shown is at
    // that point.
    for ([_]Turn{ .none, .quarter, .half, .three_quarters }) |t| {
        const on = t.fromScreen(0.25, 0.1);
        const back = t.toScreen(on[0], on[1]);
        try testing.expectApproxEqAbs(@as(f64, 0.25), back[0], 1e-9);
        try testing.expectApproxEqAbs(@as(f64, 0.1), back[1], 1e-9);
        // The same as the pixels go (the display 1 by 1).
        const px = t.toDisplay(1, 0, 4, 4);
        const scaled = t.fromScreen(0.25, 0);
        try testing.expectApproxEqAbs(@as(f64, @floatFromInt(px[0])) / 4, scaled[0], 1e-9);
        try testing.expectApproxEqAbs(@as(f64, @floatFromInt(px[1])) / 4, scaled[1], 1e-9);
    }
}
