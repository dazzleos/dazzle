//! The system manager: on the first run, while the setup app runs, it
//! prepares the SD card's free space for files and names the computer;
//! later it installs updates of the system for the settings app.
//!
//! Init forks it at boot (and again if it stops). It runs as the Dazzle
//! user, keeping only the capabilities this needs: writing the card,
//! mounting it and setting the hostname (CAP_SYS_ADMIN), writing the card's
//! device, the root-owned /data and the boot partition (CAP_DAC_OVERRIDE),
//! giving /data/system to root (CAP_CHOWN), and restarting the computer
//! or turning it off (CAP_SYS_BOOT). It listens on /os/sockets/system (see
//! `sys.system` for the protocol) and answers only the setup and settings
//! apps and the shell, each only what is theirs to ask: the program the
//! connecting process runs must be /os/shell/dazzle-setup,
//! /os/shell/dazzle-settings or the shell.
//!
//! Preparing (asked for when setup starts, so it goes on while the user
//! fills in the pages): a partition after the system's to the end of the
//! card (storage.zig), an empty filesystem on it, written on a thread while
//! the manager answers the app (which shows how far it has got; mkfs.zig), then mounted at /data with /data/system and /data/user
//! in it. Finishing sets the hostname, keeps it in /data/system with a
//! mark that setup has finished, and ends the manager.
//!
//! Meanwhile, from the start, it copies the running OS slot to the other
//! (slots.zig), the image having only one, on another thread. (If setup has finished, as when the power went before the
//! copy did, it only copies.)
//!
//! It also keeps whether the log is served over HTTP (asked for by
//! Settings), telling the log server when it changes (see logserver.zig).
//!
//! Parental controls (`sys.parental`): it keeps them, in
//! /data/system/parental, counts the time the computer is used each day
//! (while it is on and not locked), and says in its report when it is
//! locked; Settings turns them on and off, and gives bonus time, with the
//! password, and the shell's lock screen turns them off with it. Its clock
//! for them never goes back, and goes on from the last time it saw until
//! the network sets the system's.
//!
//! Updating (update.zig): Settings downloads an update and asks for it to
//! be installed; a child process unpacks it into the OS slot not running
//! and has the firmware start that slot next time. Settings then offers to
//! restart, which the manager does.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const storage = @import("storage.zig");
const mkfs = @import("mkfs.zig");
const slots = @import("slots.zig");
const update = @import("update.zig");
const trial = @import("trial.zig");
const shutdown = @import("shutdown.zig");
const locale = @import("locale");

const proto = sys.system;
const parental = sys.parental;
const print = sys.print;

/// Work on a thread of its own (formatting, or copying the OS slot), so
/// the manager answers meanwhile.
const Work = struct {
    thread: std.Thread,
    done: std.atomic.Value(bool) = .init(false),
    /// How far it has got, in percent.
    percent: std.atomic.Value(u32) = .init(0),
    /// Why it failed (read once it is done).
    failure: proto.Failure = .io,
    err: ?anyerror = null,

    fn finished(w: *const Work) bool {
        return w.done.load(.acquire);
    }
};

/// `new`, unless it is within two seconds of `old`.
fn steady(old: ?i64, new: ?i64) ?i64 {
    if (old) |o| if (new) |n| if (@abs(o - n) <= 2) return o;
    return new;
}

/// Forks the manager. `card` says whether there is an SD card, `mounted`
/// whether /data is already there (prepared on an earlier run that did not
/// finish setting up), `slot` which OS slot is running, `setup_done`
/// whether setup has finished, and `log_server` is the log server's
/// process.
pub fn start(card: bool, mounted: bool, slot: ?u8, setup_done: bool, log_server: ?linux.pid_t) ?linux.pid_t {
    const rc = linux.fork();
    switch (linux.errno(rc)) {
        .SUCCESS => if (rc != 0) return @intCast(rc),
        else => |e| {
            print(sys.log_error ++ "dazzle: system: fork failed ({s})\n", .{@tagName(e)});
            return null;
        },
    }
    // Kill: to ask init to restart or turn off (see shutdown.zig).
    sys.dropPrivilegesKeeping(&.{ .sys_admin, .dac_override, .chown, .sys_boot, .kill }) catch |err| {
        print(sys.log_warning ++ "dazzle: system: cannot drop privileges ({s})\n", .{@errorName(err)});
        linux.exit(1);
    };
    sys.ignoreBrokenPipes();
    var m: Manager = .{ .report = .{ .storage = if (mounted) .ready else if (card) .unprepared else .none, .slot = if (card) slot orelse 'a' else null }, .finished = setup_done };
    // The log server, by a handle that cannot come to mean another process.
    if (log_server) |pid| {
        const fd = linux.pidfd_open(pid, 0);
        if (linux.errno(fd) == .SUCCESS) m.log_server = @intCast(fd);
    }
    m.run() catch |err| print("dazzle: system: {s}\n", .{@errorName(err)});
    linux.exit(1);
}

const Manager = struct {
    report: proto.Report,
    /// Formatting (on `formatting`'s thread), and the partition's device.
    formatter: ?mkfs.Formatter = null,
    formatting: ?Work = null,
    fd: ?linux.fd_t = null,
    /// Copying the OS slot (on `copying`'s thread).
    copier: ?slots.Copier = null,
    copying: ?Work = null,
    copier_started: bool = false,
    /// Installing an update.
    installer: ?update.Installer = null,
    /// Setup has finished.
    finished: bool = false,
    /// Settings asked to restart (once it has its answer).
    restart: bool = false,
    /// The shell (or Settings) asked to turn the computer off (once it has
    /// its answer).
    power_off: bool = false,
    /// The log server's process (a pidfd), told when its setting changes.
    log_server: ?linux.fd_t = null,
    /// Parental controls, once read from /data/system.
    parental: parental.State = .{},
    parental_loaded: bool = false,
    /// The clock parental controls go by (nanoseconds since 1970), and the
    /// monotonic clock when it last moved on.
    parental_wall_ns: i128 = 0,
    parental_mono: u64 = 0,
    parental_saved_at: u64 = 0,
    /// After a wrong password, none is tried until then (monotonic).
    wrong_until: u64 = 0,

    /// What the slots hold, and which starts next.
    fn readSlots(m: *Manager) void {
        const running = m.report.slot orelse return;
        m.report.next = slots.next();
        // While an update is tried, os_prefix names the system before it
        // (in case it does not work), but this one is what is installed.
        if (trial.read()) |t| if (t.slot == running and t.state == .started) {
            m.report.next = running;
        };
        for (&m.report.versions, "ab") |*v, s| v.* = slots.version(s);
        m.report.failed_start = if (trial.readFailed()) |t| .{ .slot = t.slot, .stop = t.stop } else null;
        m.report.video_memory_next = slots.videoMemory(m.report.next orelse running);
        m.report.orientations = slots.orientations(m.report.next orelse running);
    }

    fn run(m: *Manager) !void {
        var server: sys.ipc.Server = try .listen(std.heap.page_allocator, proto.socket_path, proto.service, 0o600);
        defer {
            server.deinit();
            _ = linux.unlink(proto.socket_path);
        }
        m.readSlots();
        var cmdline: [1024]u8 = undefined;
        if (sys.readFile("/proc/cmdline", &cmdline)) |text| {
            m.report.video_memory_now = slots.cmaMiB(text);
        }
        m.sizeVideoMemory();
        m.report.locale = locale.load();
        m.report.log_server = proto.logServerOn();
        dropOldSoftwareKeys();
        // The last update did not work (and the system before is running).
        if (storage.exists(trial.failed_marker)) {
            m.report.update = .failed;
            m.report.update_failure = .did_not_start;
        }
        var uts: linux.utsname = undefined;
        if (linux.errno(linux.uname(&uts)) == .SUCCESS) m.report.hostname = proto.Hostname.parse(std.mem.sliceTo(&uts.nodename, 0)) orelse .{};
        // On the first start, prepare the card's free space in the background
        // at once without waiting for the setup app to ask.
        if (!m.finished and m.report.storage == .unprepared) m.prepare();
        // The report last published, encoded (to see when it changes),
        // and the subscriber each slot last told (a new one is told it).
        var last: std.ArrayList(u8) = .empty;
        defer last.deinit(std.heap.page_allocator);
        var told: [sys.ipc.Server.max_clients]?u32 = @splat(null);
        while (true) {
            m.tickParental();
            // While formatting or copying, see how it goes now and then.
            if (m.formatting != null) m.checkFormatting();
            if (m.copying != null) m.checkCopying();
            m.maybeStartCopying();
            const busy = m.formatting != null or m.copying != null or m.installer != null;
            if (m.installer) |*i| if (i.finished()) |how| {
                m.installer = null;
                m.report.update = if (how == .none) .ready else .failed;
                m.report.update_failure = how;
                m.readSlots();
            };
            m.publish(&server, &last, &told);

            var fds: [1 + sys.ipc.Server.max_clients]linux.pollfd = undefined;
            const n = server.pollFds(&fds);
            _ = linux.poll(&fds, n, if (busy) 100 else 1000);
            server.ready(fds[0..n]);
            while (server.next()) |call| m.called(&server, call);
            if (m.restart) restart();
            if (m.power_off) powerOff();
        }
    }

    /// Sends subscribers the report if it changed, and new ones it as it is.
    fn publish(m: *Manager, server: *sys.ipc.Server, last: *std.ArrayList(u8), told: []?u32) void {
        var now: std.ArrayList(u8) = .empty;
        defer now.deinit(std.heap.page_allocator);
        sys.ipc.encode(&now, std.heap.page_allocator, m.report) catch return;
        if (!std.mem.eql(u8, now.items, last.items)) {
            last.clearRetainingCapacity();
            last.appendSlice(std.heap.page_allocator, now.items) catch {};
            server.publish("status", m.report);
            for (told, 0..) |*t, i| t.* = if (server.subscribed(i, "status")) server.serial(i) else null;
            return;
        }
        for (told, 0..) |*t, i| {
            if (!server.subscribed(i, "status") or t.* == server.serial(i)) continue;
            server.eventTo(i, "status", m.report);
            t.* = server.serial(i);
        }
    }

    /// A request: checked, done if the client may ask it, and answered
    /// with the report after it.
    fn called(m: *Manager, server: *sys.ipc.Server, call: sys.ipc.Server.Call) void {
        const who = client(call.peer) orelse return server.fail(call, "denied", "");
        var scratch: [64]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&scratch);
        const req = request(call.frame, fba.allocator()) orelse return server.fail(call, "bad_arguments", call.frame.name);
        if (!req.allowedFor(who)) return server.fail(call, "denied", "");
        m.handle(req);
        server.reply(call, m.report);
        // Said only to the one who gave it.
        m.report.password = null;
    }

    fn handle(m: *Manager, req: proto.Request) void {
        switch (req) {
            .status => {},
            .prepare => switch (m.report.storage) {
                .unprepared, .failed => m.prepare(),
                else => {},
            },
            .hostname => |h| m.setHostname(h),
            .finish => |h| m.finish(h),
            .update => |u| m.startUpdate(u),
            .restart => m.restart = true,
            .setup_again => {
                // Unfinished: init starts setup next time (the card's
                // files are kept; finishing it marks it done again).
                _ = linux.unlink(proto.setup_done_file);
                print("dazzle: system: setup runs at the next start\n", .{});
                m.restart = true;
            },
            .boot => |slot| m.setBoot(slot),
            .power_off => m.power_off = true,
            .locale => |l| {
                m.report.locale = l;
                if (m.report.storage == .ready) m.keepLocale();
            },
            .video_memory => |mib| {
                m.setVideoMemory(mib);
                // Kept as chosen from now on (see `sizeVideoMemory`).
                if (storage.exists(proto.config_dir)) writeFile(proto.video_memory_chosen_file, "");
            },
            .orientation => |o| m.setOrientation(o.port, o.orientation),
            .log_server => |on| m.setLogServer(on),
            .software_keys => |k| Manager.setSoftwareKeys(k),
            .parental_on => |r| if (m.parental_loaded) {
                m.parental.enable(r.password.slice(), r.limits, parental.freshSalt());
                m.parental.usage.roll(m.parentalLocal().day);
                m.report.password = true;
                print("dazzle: system: parental controls on\n", .{});
                m.saveParental();
            },
            .parental_off => |pw| {
                const ok = !m.parental.on or m.passwordRight(pw.slice());
                m.report.password = ok;
                if (ok and m.parental.on) {
                    m.parental.on = false;
                    print("dazzle: system: parental controls off\n", .{});
                    m.saveParental();
                }
            },
            .parental_bonus => |b| {
                const ok = m.parental.on and m.passwordRight(b.password.slice());
                m.report.password = ok;
                if (ok) {
                    m.parental.usage.roll(m.parentalLocal().day);
                    m.parental.usage.bonus +|= b.minutes;
                    print("dazzle: system: {d} minutes more today\n", .{b.minutes});
                    m.saveParental();
                }
            },
        }
        m.tickParental();
    }

    /// Whether `password` unlocks; a wrong one, and none is tried for a
    /// while (so guessing is slow).
    fn passwordRight(m: *Manager, password: []const u8) bool {
        const now = sys.nowNs();
        if (now < m.wrong_until) return false;
        if (m.parental.check(password)) return true;
        m.wrong_until = sys.nowNs() + 2 * std.time.ns_per_s;
        print(sys.log_warning ++ "dazzle: system: wrong parental controls password\n", .{});
        return false;
    }

    fn parentalNow(m: *const Manager) i64 {
        return @intCast(@divFloor(m.parental_wall_ns, std.time.ns_per_s));
    }

    fn parentalLocal(m: *const Manager) parental.Local {
        return .in(m.parentalNow(), m.report.locale.timezone);
    }

    /// Moves parental controls' clock on, counts the time used (while not
    /// locked), and says how they stand in the report.
    fn tickParental(m: *Manager) void {
        const mono = sys.nowNs();
        const dt = if (m.parental_mono == 0) 0 else mono - m.parental_mono;
        m.parental_mono = mono;
        if (!m.parental_loaded) {
            // Once there is a /data (set up), what was kept.
            if (!storage.exists(proto.config_dir)) return;
            var buf: [1024]u8 = undefined;
            if (sys.readFile(parental.file, &buf)) |text| m.parental = .parse(text);
            m.parental_loaded = true;
            m.parental_wall_ns = @as(i128, m.parental.usage.wall) * std.time.ns_per_s;
            if (m.parental.on) print("dazzle: system: parental controls on\n", .{});
        }
        const real = sys.realtimeNs();
        m.parental_wall_ns = @max(real, m.parental_wall_ns + dt);
        const now = m.parentalNow();
        const p = &m.parental;
        p.usage.wall = now;
        const local = m.parentalLocal();
        if (p.on) p.usage.roll(local.day);
        var st = p.status(now, m.report.locale.timezone);
        if (p.on and st.lock == .none) {
            p.usage.used_ms +|= @intCast(@min(dt / std.time.ns_per_ms, 60_000));
            st = p.status(now, m.report.locale.timezone);
        }
        const r = &m.report.parental;
        const was_locked = r.lock;
        r.on = p.on;
        r.limits = p.limits;
        r.lock = st.lock;
        // Times a second or two off (the count goes on in milliseconds):
        // the same, so the report is not sent again each second.
        r.lock_at = steady(r.lock_at, st.lock_at);
        r.until = steady(r.until, st.until);
        r.used = st.used / 60;
        r.allowed = st.allowed;
        r.bonus = p.usage.bonusOn(local.day);
        const offset = now - @as(i64, @intCast(@divFloor(real, std.time.ns_per_s)));
        if (@abs(offset - r.clock_offset) > 2) r.clock_offset = offset;
        if (r.lock != was_locked) print("dazzle: system: parental controls: {s}\n", .{switch (r.lock) {
            .none => "unlocked",
            .time => "locked: the day's time is up",
            .downtime => "locked: downtime",
        }});
        if (p.on and mono -| m.parental_saved_at > 30 * std.time.ns_per_s) m.saveParental();
    }

    /// Keeps parental controls in /data/system (only the manager can write
    /// there), readable by it alone.
    fn saveParental(m: *Manager) void {
        m.parental_saved_at = sys.nowNs();
        if (!m.parental_loaded) return;
        var buf: [1024]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        m.parental.write(&w) catch return;
        const tmp = parental.file ++ ".new";
        const fd = sys.check(linux.open(tmp, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o600)) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot keep parental controls ({s})\n", .{@errorName(err)});
            return;
        };
        const data = w.buffered();
        const n = linux.write(@intCast(fd), data.ptr, data.len);
        _ = linux.fsync(@intCast(fd));
        sys.close(@intCast(fd));
        if (linux.errno(n) != .SUCCESS or n != data.len) return;
        _ = linux.rename(tmp, parental.file);
    }

    /// Keeps the public keys trusted besides the built-in one (a custom
    /// software server's). They are the manager's because they say what it
    /// will install as the system, so they are kept where only it can
    /// write: /data/system, so not before setup has made it. Written
    /// before the request is answered, so whoever asked can read them
    /// back at once.
    fn setSoftwareKeys(keys: proto.SoftwareKeys) void {
        dropOldSoftwareKeys();
        if (!storage.exists(proto.config_dir)) return;
        if (keys.len == 0) {
            _ = linux.unlink(proto.software_keys_file);
            print("dazzle: system: only the built-in software key is trusted\n", .{});
            return;
        }
        writeFile(proto.software_keys_file, keys.slice());
        print("dazzle: system: {d} software key(s) trusted besides the built-in one\n", .{std.mem.count(u8, keys.slice(), "\n")});
    }

    /// Serves the log over HTTP, or stops: keeps the setting and tells the
    /// log server. Kept in /data/system, so not before setup has made it;
    /// the report says what the server does now.
    fn setLogServer(m: *Manager, on: bool) void {
        defer m.report.log_server = proto.logServerOn();
        if (!storage.exists(proto.config_dir)) return;
        writeFile(proto.log_server_file, if (on) "on\n" else "off\n");
        print("dazzle: system: log server {s}\n", .{if (on) "on" else "off"});
        const fd = m.log_server orelse return;
        if (linux.errno(linux.pidfd_send_signal(fd, .HUP, null, 0)) != .SUCCESS)
            print(sys.log_warning ++ "dazzle: system: cannot tell the log server\n", .{});
    }

    /// Has the next start give the GPU `mib` MiB (in both slots'
    /// cmdline.txt). Not while the boot partition is being written for
    /// something else (making the other slot, or an update); the report
    /// says what the next start has, whether it changed or not.
    fn setVideoMemory(m: *Manager, mib: u16) void {
        var info: linux.Sysinfo = undefined;
        if (linux.errno(linux.sysinfo(&info)) != .SUCCESS) return;
        const ram_mib = @as(u64, info.totalram) * @max(info.mem_unit, 1) >> 20;
        if (!proto.videoMemoryAllowed(mib, ram_mib)) return;
        if (m.copier != null or m.installer != null) return;
        slots.remount(false) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot write the boot partition: {s}\n", .{@errorName(err)});
            return;
        };
        defer slots.remount(true) catch {};
        defer m.readSlots();
        slots.setVideoMemory(mib) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot set the video memory: {s}\n", .{@errorName(err)});
            return;
        };
        print("dazzle: system: video memory {d} MiB from the next start\n", .{mib});
    }

    /// Until someone chooses the video memory, has the next start give the
    /// GPU as much as this computer's memory calls for
    /// (`defaultVideoMemory`), if it would have less.
    fn sizeVideoMemory(m: *Manager) void {
        if (storage.exists(proto.video_memory_chosen_file)) return;
        const next = m.report.video_memory_next orelse return;
        var info: linux.Sysinfo = undefined;
        if (linux.errno(linux.sysinfo(&info)) != .SUCCESS) return;
        const ram_mib = @as(u64, info.totalram) * @max(info.mem_unit, 1) >> 20;
        const want = proto.defaultVideoMemory(ram_mib);
        if (want <= next) return;
        print("dazzle: system: {d} MiB of memory: video memory {d} MiB\n", .{ ram_mib, want });
        m.setVideoMemory(want);
    }

    /// Keeps `port`'s display's orientation as `o` (in both slots'
    /// cmdline.txt, as `setVideoMemory` does video memory): the shell
    /// follows the report at once, the boot screen from the next start.
    fn setOrientation(m: *Manager, port: proto.Port, o: proto.Orientation) void {
        if (m.copier != null or m.installer != null) return;
        slots.remount(false) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot write the boot partition: {s}\n", .{@errorName(err)});
            return;
        };
        defer slots.remount(true) catch {};
        defer m.readSlots();
        slots.setOrientation(port, o) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot set the orientation: {s}\n", .{@errorName(err)});
            return;
        };
        print("dazzle: system: the {s} display {s}\n", .{ @tagName(port), @tagName(o) });
    }

    /// Has `slot` start next time. Another slot than the running one is
    /// tried (see trial.zig), as an update is: if it does not start
    /// properly, the running one starts again. The running one undoes
    /// that (and an update installed but not yet started). Not while a
    /// slot is being written, or this one is still being tried.
    fn setBoot(m: *Manager, slot: u8) void {
        const running = m.report.slot orelse return;
        if (m.copier != null or m.installer != null) return;
        if (slots.version(slot) == null) return;
        const tried = trial.read();
        if (tried) |t| if (t.slot == running and t.state == .started) {
            print(sys.log_warning ++ "dazzle: system: OS slot {c} is still being tried: cannot choose the slot to start yet\n", .{std.ascii.toUpper(running)});
            return;
        };
        slots.remount(false) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot write the boot partition: {s}\n", .{@errorName(err)});
            return;
        };
        defer slots.remount(true) catch {};
        defer m.readSlots();
        if (slot == running) {
            if (tried != null) _ = linux.unlink(trial.marker);
            slots.startNext(running) catch |err| {
                print(sys.log_warning ++ "dazzle: system: cannot keep OS slot {c}: {s}\n", .{ std.ascii.toUpper(running), @errorName(err) });
                return;
            };
            if (m.report.update == .ready) m.report.update = .none;
            print("dazzle: system: OS slot {c} starts next time\n", .{std.ascii.toUpper(running)});
            return;
        }
        trial.write(.{ .slot = slot, .state = .pending }) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot mark OS slot {c} to be tried: {s}\n", .{ std.ascii.toUpper(slot), @errorName(err) });
            return;
        };
        slots.startNext(slot) catch |err| {
            _ = linux.unlink(trial.marker);
            print(sys.log_warning ++ "dazzle: system: cannot start OS slot {c}: {s}\n", .{ std.ascii.toUpper(slot), @errorName(err) });
            return;
        };
        print("dazzle: system: OS slot {c} is tried next time\n", .{std.ascii.toUpper(slot)});
    }

    /// Keeps the language and keyboard in /data/system (if it is there
    /// yet: setup chooses them before, and they are kept when it
    /// finishes).
    fn keepLocale(m: *Manager) void {
        if (!storage.exists(proto.config_dir)) return;
        var buf: [64]u8 = undefined;
        writeFile(locale.settings_file, m.report.locale.write(&buf));
        print("dazzle: system: language {s}, keyboard {s}, time zone {s}\n", .{ m.report.locale.language.code(), m.report.locale.keyboard.code(), m.report.locale.timezone.name() });
    }

    /// Starts installing the update Settings downloaded.
    fn startUpdate(m: *Manager, u: proto.Request.Update) void {
        if (m.installer != null) return;
        const running = m.report.slot orelse return m.updateFailed(.busy);
        // Not while the other slot is being made.
        if (m.copier != null) return m.updateFailed(.busy);
        m.installer = update.Installer.start(u.sha256, u.signature, running) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot start installing the update: {s}\n", .{@errorName(err)});
            return m.updateFailed(.io);
        };
        m.report.update = .installing;
        m.report.update_failure = .none;
    }

    fn updateFailed(m: *Manager, why: proto.UpdateFailure) void {
        m.report.update = .failed;
        m.report.update_failure = why;
    }

    fn fail(m: *Manager, why: proto.Failure, err: anyerror) void {
        print(sys.log_warning ++ "dazzle: system: cannot prepare the card: {s} ({s})\n", .{ @tagName(why), @errorName(err) });
        m.stopFormatting();
        m.report.storage = .failed;
        m.report.failure = why;
    }

    /// Makes the partition for files and starts formatting it on a
    /// background thread so the socket loop stays responsive.
    fn prepare(m: *Manager) void {
        if (m.formatting != null) return;
        m.report.failure = .none;
        m.report.storage = .preparing;
        m.report.progress = 0;
        m.formatting = .{ .thread = undefined };
        m.formatting.?.thread = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, formatAll, .{m}) catch |err| {
            m.formatting = null;
            return m.fail(.io, err);
        };
    }

    /// The formatting thread: partitions the card, formats the new
    /// partition, and mounts it at /data.
    fn formatAll(m: *Manager) void {
        const w = &m.formatting.?;
        defer w.done.store(true, .release);
        m.partitionAndFormat(w) catch |err| {
            w.err = err;
        };
    }

    fn partitionAndFormat(m: *Manager, w: *Work) !void {
        const disk = try sys.open(storage.card, .{ .ACCMODE = .RDWR, .CLOEXEC = true });
        defer sys.close(disk);
        var mbr: [512]u8 = undefined;
        const n = try sys.check(linux.pread(disk, &mbr, mbr.len, 0));
        if (n != mbr.len) return error.ShortRead;
        const sectors = try storage.diskSectors(disk);
        const plan = storage.planPartition(&mbr, sectors) catch |err| {
            w.failure = switch (err) {
                error.TooSmall => .too_small,
                error.NoRoom, error.NotMbr => .no_room,
                else => .io,
            };
            return err;
        };
        print("dazzle: system: partition {d} for files: {d} MiB from {d} MiB\n", .{ @as(u32, plan.entry) + 1, plan.sectors / 2048, plan.start / 2048 });
        storage.addPartition(&mbr, plan);
        _ = try sys.check(linux.pwrite(disk, &mbr, mbr.len, 0));
        _ = linux.fsync(disk);
        try storage.announcePartition(disk, plan);
        // The device node comes a moment after.
        var waited: u32 = 0;
        while (!storage.exists(storage.data_partition) and waited < 3000) : (waited += 50) sys.sleepMs(50);
        const fd = try sys.open(storage.data_partition, .{ .ACCMODE = .RDWR, .CLOEXEC = true });
        var uuid: [16]u8 = undefined;
        random(&uuid);
        // A random (version 4) UUID.
        uuid[6] = (uuid[6] & 0x0f) | 0x40;
        uuid[8] = (uuid[8] & 0x3f) | 0x80;
        m.formatter = mkfs.Formatter.init(std.heap.page_allocator, fd, @as(u64, plan.sectors) * 512, uuid, @intCast(@max(sys.realtimeSec(), 0))) catch |err| {
            sys.close(fd);
            if (err == error.TooSmall) w.failure = .too_small;
            return err;
        };
        m.fd = fd;
        const f = &m.formatter.?;
        while (true) {
            const done = try f.step();
            w.percent.store(@intFromFloat(@min(f.progress() * 100, 100)), .monotonic);
            if (done) break;
        }
        print("dazzle: system: formatted {s} ({d} MiB)\n", .{ storage.data_partition, @as(u64, f.layout.blocks) * mkfs.block_size >> 20 });
        m.stopFormatting();
        if (!storage.mountData()) {
            w.failure = .mount;
            return error.MountFailed;
        }
        // The system's settings belong to root; the user's files to the user.
        _ = linux.mkdir(proto.config_dir, 0o755);
        _ = linux.chown(proto.config_dir, 0, 0);
        _ = linux.mkdir(proto.user_dir, 0o700);
        // The apps go there too, and updates.
        storage.makeUserDirs();
    }

    /// The copying thread.
    fn copyAll(m: *Manager) void {
        const w = &m.copying.?;
        defer w.done.store(true, .release);
        m.copier.?.run() catch |err| {
            w.err = err;
        };
    }

    fn maybeStartCopying(m: *Manager) void {
        if (m.copier_started or m.report.slot == null or !m.finished) return;
        if (m.report.storage == .unprepared or m.report.storage == .preparing) return;
        m.copier_started = true;
        m.copier = slots.Copier.start(m.report.slot.?) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot copy the OS slot: {s}\n", .{@errorName(err)});
            return;
        };
        if (m.copier == null) return;
        m.copying = .{ .thread = undefined };
        m.copying.?.thread = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, copyAll, .{m}) catch |err| {
            print(sys.log_warning ++ "dazzle: system: cannot copy the OS slot: {s}\n", .{@errorName(err)});
            m.copying = null;
            m.copier.?.deinit();
            m.copier = null;
            return;
        };
    }

    /// How formatting goes; once it is done, marks /data ready.
    fn checkFormatting(m: *Manager) void {
        const w = &(m.formatting orelse return);
        m.report.progress = @intCast(w.percent.load(.monotonic));
        if (!w.finished()) return;
        w.thread.join();
        const err = w.err;
        const failure = w.failure;
        m.formatting = null;
        if (err) |e| return m.fail(failure, e);
        m.report.storage = .ready;
        m.keepLocale();
    }

    /// Whether the OS slot has been copied.
    fn checkCopying(m: *Manager) void {
        const w = &(m.copying orelse return);
        if (!w.finished()) return;
        w.thread.join();
        if (w.err) |err| print(sys.log_warning ++ "dazzle: system: cannot copy the OS slot: {s}\n", .{@errorName(err)});
        m.copying = null;
        m.copier = null;
        m.readSlots();
    }

    fn stopFormatting(m: *Manager) void {
        if (m.formatter) |*f| f.deinit();
        m.formatter = null;
        if (m.fd) |fd| sys.close(fd);
        m.fd = null;
    }

    /// Names the computer.
    fn setHostname(m: *Manager, h: proto.Hostname) void {
        const name = h.slice();
        if (sys.check(linux.syscall2(.sethostname, @intFromPtr(name.ptr), name.len))) |_| {
            m.report.hostname = h;
            print("dazzle: system: named {s}\n", .{name});
        } else |err| print(sys.log_warning ++ "dazzle: system: cannot set the hostname: {s}\n", .{@errorName(err)});
    }

    /// Names the computer and, if the card is ready, keeps the name and
    /// marks setup finished there.
    fn finish(m: *Manager, h: proto.Hostname) void {
        if (!std.mem.eql(u8, m.report.hostname.slice(), h.slice())) m.setHostname(h);
        if (m.report.storage == .ready) {
            var line: [80]u8 = undefined;
            const name = h.slice();
            writeFile(proto.hostname_file, std.fmt.bufPrint(&line, "{s}\n", .{name}) catch name);
            m.keepLocale();
            writeFile(proto.setup_done_file, "");
        }
        m.finished = true;
    }
};

/// Removes the keys left where the apps' folder used to keep them. They
/// are not taken over: the user can write that folder, so a program
/// running as the user could have put its own there, and the manager
/// installs what these keys sign. A custom server's key is given again in
/// Settings.
fn dropOldSoftwareKeys() void {
    if (linux.errno(linux.unlink(proto.old_software_keys_file)) != .SUCCESS) return;
    print(sys.log_warning ++ "dazzle: system: dropped the keys in {s} (the apps' folder is the user's): give a custom server's key again in Settings\n", .{proto.old_software_keys_file});
}

/// Writes a small root-owned file.
fn writeFile(path: [*:0]const u8, data: []const u8) void {
    const fd = sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }) catch |err| {
        print(sys.log_warning ++ "dazzle: system: cannot write {s}: {s}\n", .{ path, @errorName(err) });
        return;
    };
    defer sys.close(fd);
    _ = linux.write(fd, data.ptr, data.len);
    _ = linux.fsync(fd);
    // The mode first: once it is root's, this process cannot change it.
    _ = linux.fchmod(fd, 0o644);
    _ = linux.fchown(fd, 0, 0);
}

fn random(buf: []u8) void {
    var at: usize = 0;
    while (at < buf.len) {
        const rc = linux.getrandom(buf[at..].ptr, buf.len - at, 0);
        if (linux.errno(rc) == .SUCCESS) at += rc;
    }
}

/// Restarts the computer: init stops everything and puts the card's
/// filesystems away first (or, if it cannot be asked, what is written
/// goes to the card).
fn restart() noreturn {
    print("dazzle: system: restarting\n", .{});
    shutdown.request(.restart);
    linux.sync();
    _ = linux.reboot(.MAGIC1, .MAGIC2, .RESTART, null);
    print(sys.log_warning ++ "dazzle: system: cannot restart\n", .{});
    linux.exit(1);
}

/// Turns the computer off, as `restart` does.
fn powerOff() noreturn {
    print("dazzle: system: turning off\n", .{});
    shutdown.request(.power_off);
    linux.sync();
    _ = linux.reboot(.MAGIC1, .MAGIC2, .POWER_OFF, null);
    print(sys.log_warning ++ "dazzle: system: cannot turn off\n", .{});
    linux.exit(1);
}

/// Which app the process at the other end of `fd` runs, if it is one the
/// manager serves.
fn client(peer: *const sys.ipc.Peer) ?proto.Client {
    const exe = peer.program();
    if (std.mem.eql(u8, exe, proto.setup_program)) return .setup;
    if (std.mem.eql(u8, exe, proto.settings_program)) return .settings;
    if (std.mem.eql(u8, exe, proto.shell_program)) return .shell;
    print("dazzle: system: refused {s} (pid {d})\n", .{ exe, peer.pid });
    return null;
}

/// The request a call makes, if it is one (and a right one).
fn request(frame: sys.ipc.Frame, arena: std.mem.Allocator) ?proto.Request {
    const tag = std.meta.stringToEnum(std.meta.Tag(proto.Request), frame.name) orelse return null;
    const req = switch (tag) {
        inline else => |t| @unionInit(proto.Request, @tagName(t), frame.as(@FieldType(proto.Request, @tagName(t)), arena) catch return null),
    };
    return if (req.valid()) req else null;
}

test "a process running another program is refused" {
    var pair: [2]linux.fd_t = undefined;
    try std.testing.expectEqual(@as(usize, 0), linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &pair));
    defer sys.close(pair[0]);
    defer sys.close(pair[1]);
    try std.testing.expect(client(&sys.ipc.Peer.of(pair[0])) == null);
}

test "calls are requests, if they are right ones" {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    const h = proto.Hostname.parse("my-pi").?;
    try sys.ipc.encode(&bytes, std.testing.allocator, h);
    var scratch: [64]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
    const frame: sys.ipc.Frame = .{ .kind = .call, .id = 1, .name = "finish", .payload = bytes.items };
    try std.testing.expectEqualStrings("my-pi", request(frame, fba.allocator()).?.finish.slice());
    try std.testing.expect(request(.{ .kind = .call, .id = 1, .name = "status", .payload = "" }, fba.allocator()).? == .status);
    try std.testing.expect(request(.{ .kind = .call, .id = 1, .name = "reboot", .payload = "" }, fba.allocator()) == null);
    // Not a hostname; and too short to be one.
    bytes.items[0] = 'M';
    try std.testing.expect(request(frame, fba.allocator()) == null);
    try std.testing.expect(request(.{ .kind = .call, .id = 1, .name = "finish", .payload = "my" }, fba.allocator()) == null);
}
