//! Dazzle init: PID 1.
//!
//! Init is the only process that keeps root privileges. It:
//!
//! 1. mounts /proc, /sys and /dev, and sends its messages to the kernel log;
//! 2. waits a moment for the SD card and mounts its space for files at
//!    /data (if setup has prepared it), and names the computer as kept
//!    there (or "dazzle"); starts the SoC's watchdog, which restarts the
//!    Pi if the system hangs, and keeps this start's log in
//!    /data/system/log (see bootlog.zig);
//! 3. starts the network manager (see
//!    network.zig), which brings the wired and Wi-Fi network up in the
//!    background and answers the settings app, the Bluetooth manager (see
//!    bluetooth.zig), which connects Bluetooth keyboards and mice, and the
//!    log server (which
//!    drops to the Dazzle user once it has bound its port); boot never
//!    waits for the network;
//! 4. starts the device manager (see devices.zig), which gives the Dazzle
//!    user the input, camera, audio, GPIO, I2C and serial devices, now and
//!    when they are plugged in; waits for the vc4/v3d GPU and gives the
//!    Dazzle user access to its device nodes;
//! 5. starts the media manager (see media.zig), which mounts USB drives
//!    in /media as they are plugged in, and unmounts them when they are
//!    ejected;
//! 6. starts the system manager (see system.zig), which prepares the card
//!    and names the computer for the setup app, makes the second OS slot
//!    (also later, if that was cut off), and installs updates for the
//!    settings app;
//! 7. starts /os/shell/dazzle-shell, the Wayland compositor, as the Dazzle
//!    user (with --setup until setup has finished), with its output going
//!    to the kernel log; its dock starts the apps;
//! 8. reaps exited processes forever (PID 1 must never exit), restarting the
//!    shell and the network, Bluetooth, device, media and system managers if they ever
//!    stop; and, when this start tries an update, keeps it once the shell
//!    runs, or restarts into the system before if it cannot (see
//!    trial.zig).
//!
//! The Dazzle user is just a user ID (see `sys.user`): there are no
//! accounts, passwords or logins.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const logserver = @import("logserver.zig");
const bootlog = @import("bootlog.zig");
const lastboot = @import("lastboot.zig");
const network = @import("network.zig");
const bluetooth = @import("bluetooth.zig");
const devices = @import("devices.zig");
const media = @import("media.zig");
const speech = @import("speech.zig");
const sound = @import("sound.zig");
const storage = @import("storage.zig");
const system = @import("system.zig");
const trial = @import("trial.zig");
const splash = @import("splash.zig");
const shutdown = @import("shutdown.zig");
const build_info = @import("build_info");

const print = sys.print;

const shell_path = "/os/shell/dazzle-shell";

pub fn main() void {
    if (linux.getpid() != 1) {
        print("dazzle-init must run as PID 1\n", .{});
        linux.exit(1);
    }
    mountPseudoFilesystems();
    prepareRoot();
    sys.logToKmsg();
    print("dazzle: starting as init (build {s})\n", .{build_info.commit});
    lastboot.logIfCrashed();
    // The boot screen, until the shell shows its first frame.
    const screen = splash.start("Starting");
    // Asked to restart or turn off (by the system manager): see shutdown.zig.
    shutdown.listen();
    // The card's files (and the computer's name, kept there once setup has
    // finished; until then, setup names it).
    const card = storage.boot(screen);
    // From here on, a system that hangs (runs out of memory, say) restarts
    // by itself rather than sitting there with nothing on the screen.
    var watchdog = trial.Watchdog.start();
    // This start's log, on the card (see bootlog.zig); after a slot tried
    // did not start properly, its log is kept too.
    if (card.mounted) _ = bootlog.start(card.trial == .failed);
    const name = card.hostname.slice();
    if (name.len > 0) _ = linux.syscall2(.sethostname, @intFromPtr(name.ptr), name.len);
    const network_pid = network.start();
    // Bluetooth keyboards and mice.
    const bluetooth_pid = bluetooth.start();
    const log_server_pid = logserver.start();
    const devices_pid = devices.start();
    grantGpuAccess();
    const media_pid = media.start();
    // Sound: every app's, mixed (the one program with the sound card).
    const sound_pid = sound.start();
    // Speech, for the apps that speak (Reo, a program of its own).
    const speech_pid = speech.start();
    // Until setup has finished, the shell runs the setup app (and nothing
    // else), and the system manager prepares the card and names the
    // computer for it. It also makes the second OS slot, if that is still
    // to be made, and later installs updates.
    const system_pid = system.start(card.card, card.mounted, card.slot, card.setup_done, log_server_pid);
    if (screen) |s| s.handOver();
    const shell = startShell(!card.setup_done);
    // Trying an update: it has worked if the shell runs. If it cannot,
    // back to the system before (which the next start already is).
    if (card.trial == .trying) {
        if (shell.ran) {
            trial.commit(card.slot orelse 'a');
        } else {
            trial.markStopped(card.slot orelse 'a', .{ .exited = 127 });
            print(sys.log_error ++ "dazzle: OS slot {c} does not work (its shell does not run): restarting into the system before\n", .{std.ascii.toUpper(card.slot orelse 'a')});
            // A moment for the log to reach the card.
            sys.sleepMs(1500);
            shutdown.now(.restart, null);
        }
    }
    reapForever(shell.pid, network_pid, bluetooth_pid, devices_pid, media_pid, sound_pid, speech_pid, system_pid, log_server_pid, card, &watchdog);
}

fn mountPseudoFilesystems() void {
    const mounts = [_]struct { src: [*:0]const u8, dir: [*:0]const u8, fstype: [*:0]const u8, flags: u32 }{
        .{ .src = "proc", .dir = "/proc", .fstype = "proc", .flags = linux.MS.NOSUID | linux.MS.NODEV | linux.MS.NOEXEC },
        .{ .src = "sysfs", .dir = "/sys", .fstype = "sysfs", .flags = linux.MS.NOSUID | linux.MS.NODEV | linux.MS.NOEXEC },
        .{ .src = "devtmpfs", .dir = "/dev", .fstype = "devtmpfs", .flags = linux.MS.NOSUID },
    };
    for (mounts) |m| {
        _ = linux.mkdir(m.dir, 0o755);
        _ = sys.check(linux.mount(m.src, m.dir, m.fstype, m.flags, 0)) catch |err|
            print("dazzle: mount {s}: {s}\n", .{ m.dir, @errorName(err) });
    }
}

/// The kernel unpacks a default initramfs of its own before ours, which
/// makes an empty /root; nothing uses it. (Dazzle's own files are in /os,
/// with the Dazzle user's sockets in /os/sockets, which is the user's.)
fn prepareRoot() void {
    _ = linux.rmdir("/root");
}

const max_cards = 4;

/// Whether DRM card `n` is bound to `driver_suffix` (e.g. "/vc4-drm" or "/v3d").
fn isDrmDriverCard(n: usize, driver_suffix: []const u8) bool {
    var path_buf: [64]u8 = undefined;
    const path = std.mem.printSentinel(&path_buf, "/sys/class/drm/card{d}/device/driver", .{n}, 0) catch return false;
    var link: [256]u8 = undefined;
    const len = sys.check(linux.readlink(path.ptr, &link, link.len)) catch return false;
    return std.mem.endsWith(u8, link[0..len], driver_suffix);
}

/// Whether the board is a BCM2711 (Raspberry Pi 4) or BCM2712 (Raspberry Pi 5),
/// where 3D rendering is driven by the separate `v3d` DRM driver alongside
/// `vc4-drm` for display.
fn needsV3d() bool {
    var buf: [128]u8 = undefined;
    const compat = sys.readFile("/sys/firmware/devicetree/base/compatible", &buf) orelse return false;
    return std.mem.indexOf(u8, compat, "brcm,bcm2711") != null or
        std.mem.indexOf(u8, compat, "brcm,bcm2712") != null;
}

/// The display's and GPU's parts in the device tree (platform devices
/// named for their nodes), which the vc4 and v3d drivers bind together.
const display_parts = [_][]const u8{ ".hdmi", ".hvs", ".v3d", ".txp", ".pixelvalve", ".mop", ".moplet", ".dvp", ".cprman", ":gpu", ":firmware", ":clocks", ":power", ".i2c", ".dma", ".dma-controller", ".gpio", ".mailbox" };

/// Says which of the display's parts have no driver, and what each waits
/// for (its suppliers, by device link, that are not ready), so a log shows
/// why vc4 did not come.
fn reportDisplayDevices() void {
    // Whether the device tree has vc4 on at all: config.txt's
    // dtoverlay=vc4-kms-v3d turns it on, if the firmware applied it.
    var buf: [32]u8 = undefined;
    const status = sys.readFile("/sys/firmware/devicetree/base/soc/gpu/status", &buf) orelse
        sys.readFile("/sys/firmware/devicetree/base/gpu/status", &buf);
    print("dazzle: device tree: vc4 (gpu) is {s}\n", .{if (status) |st| std.mem.sliceTo(st, 0) else "not there"});
    const base = "/sys/bus/platform/devices";
    const dir = sys.open(base, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }) catch return;
    defer sys.close(dir);
    var dents: [8192]u8 align(8) = undefined;
    while (true) {
        const n = sys.check(linux.getdents64(dir, &dents, dents.len)) catch return;
        if (n == 0) return;
        var at: usize = 0;
        while (at < n) {
            const reclen = std.mem.readInt(u16, dents[at + 16 ..][0..2], .little);
            const name = std.mem.sliceTo(dents[at + 19 .. at + reclen], 0);
            at += reclen;
            const part = for (display_parts) |suffix| {
                if (std.mem.endsWith(u8, name, suffix)) break true;
            } else false;
            if (part) reportDevice(base, name);
        }
    }
}

fn reportDevice(base: []const u8, name: []const u8) void {
    var path_buf: [256]u8 = undefined;
    var link: [256]u8 = undefined;
    const driver = std.mem.printSentinel(&path_buf, "{s}/{s}/driver", .{ base, name }, 0) catch return;
    if (sys.check(linux.readlink(driver.ptr, &link, link.len))) |len| {
        const d = link[0..len];
        print("dazzle: display part {s}: driver {s}\n", .{ name, d[(std.mem.lastIndexOfScalar(u8, d, '/') orelse 0) + 1 ..] });
        return;
    } else |_| {}
    var buf: [32]u8 = undefined;
    const waiting_path = std.mem.printSentinel(&path_buf, "{s}/{s}/waiting_for_supplier", .{ base, name }, 0) catch return;
    const waiting = std.mem.trim(u8, sys.readFile(waiting_path.ptr, &buf) orelse "?", " \n");
    print(sys.log_warning ++ "dazzle: display part {s}: no driver (waiting for a supplier: {s})\n", .{ name, waiting });
    // Its suppliers: links named supplier:<bus>:<device>, each with a
    // status ("available" once the supplier has its driver).
    const dev_path = std.mem.printSentinel(&path_buf, "{s}/{s}", .{ base, name }, 0) catch return;
    const dir = sys.open(dev_path.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }) catch return;
    defer sys.close(dir);
    var dents: [4096]u8 align(8) = undefined;
    while (true) {
        const n = sys.check(linux.getdents64(dir, &dents, dents.len)) catch return;
        if (n == 0) return;
        var at: usize = 0;
        while (at < n) {
            const reclen = std.mem.readInt(u16, dents[at + 16 ..][0..2], .little);
            const entry = std.mem.sliceTo(dents[at + 19 .. at + reclen], 0);
            at += reclen;
            if (!std.mem.startsWith(u8, entry, "supplier:")) continue;
            var status_path_buf: [320]u8 = undefined;
            const status_path = std.mem.printSentinel(&status_path_buf, "{s}/{s}/{s}/status", .{ base, name, entry }, 0) catch continue;
            var status_buf: [32]u8 = undefined;
            const status = std.mem.trim(u8, sys.readFile(status_path.ptr, &status_buf) orelse "?", " \n");
            print("dazzle:   {s}: {s}\n", .{ entry["supplier:".len..], status });
        }
    }
}

/// DRM device nodes are created root-only (0600). Once the vc4 driver (and
/// v3d on the Pi 4 and 5) has probed (it may still be loading firmware or
/// waiting for other devices when init starts), hand every DRM node to the
/// Dazzle user. The first process to open a card becomes its DRM master,
/// which it needs for mode setting; init itself never opens them.
fn grantGpuAccess() void {
    const needs_v3d = needsV3d();
    var found_vc4 = false;
    var found_v3d = !needs_v3d;
    var attempt: u32 = 0;
    while ((!found_vc4 or !found_v3d) and attempt < 100) : (attempt += 1) {
        for (0..max_cards) |n| {
            found_vc4 = found_vc4 or isDrmDriverCard(n, "/vc4-drm");
            found_v3d = found_v3d or isDrmDriverCard(n, "/v3d");
        }
        if (!found_vc4 or !found_v3d) sys.sleepMs(100);
    }
    if (!found_vc4 or !found_v3d) {
        print(sys.log_error ++ "dazzle: no vc4/v3d DRM device after 10 s\n", .{});
        reportDisplayDevices();
    }

    keepGpuAwake();

    var path_buf: [32]u8 = undefined;
    for (0..max_cards) |n| {
        for ([_]struct { []const u8, usize }{ .{ "card", n }, .{ "renderD", 128 + n } }) |node| {
            const path = std.mem.printSentinel(&path_buf, "/dev/dri/{s}{d}", .{ node[0], node[1] }, 0) catch continue;
            _ = sys.check(linux.chown(path.ptr, sys.user.uid, sys.user.gid)) catch continue;
            _ = linux.fchmodat(linux.AT.FDCWD, path.ptr, 0o660);
        }
    }
}

/// How long the GPU is left on after it was last used, in milliseconds.
/// The vc4 driver turns it off after 40 ms (a little over two frames),
/// and turning it on again (through the firmware) takes some 25 ms, which
/// the next frame waits for: so a frame after any pause (the pointer
/// coming to rest, a key typed) would be late. Left on for a few seconds,
/// it is turned on again only after a real rest.
const gpu_idle_ms = 5000;

/// Gives the GPU (vc4's 3D part, the platform device named for its node,
/// "<address>.v3d") `gpu_idle_ms` before the driver turns it off.
fn keepGpuAwake() void {
    const base = "/sys/bus/platform/devices";
    const dir = sys.open(base, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }) catch return;
    defer sys.close(dir);
    var dents: [8192]u8 align(8) = undefined;
    while (true) {
        const n = sys.check(linux.getdents64(dir, &dents, dents.len)) catch return;
        if (n == 0) return;
        var at: usize = 0;
        while (at < n) {
            const reclen = std.mem.readInt(u16, dents[at + 16 ..][0..2], .little);
            const name = std.mem.sliceTo(dents[at + 19 .. at + reclen], 0);
            at += reclen;
            if (!std.mem.endsWith(u8, name, ".v3d")) continue;
            var path_buf: [128]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}/power/autosuspend_delay_ms", .{ base, name }, 0) catch continue;
            const fd = sys.open(path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }) catch |err| {
                print(sys.log_warning ++ "dazzle: cannot keep the GPU on ({s}): {s}\n", .{ name, @errorName(err) });
                continue;
            };
            defer sys.close(fd);
            const value = std.fmt.comptimePrint("{d}", .{gpu_idle_ms});
            _ = linux.write(fd, value, value.len);
        }
    }
}

/// Starts the shell as the Dazzle user. Returns its PID, or null if it
/// could not be started.
/// The shell started: its process, and whether its program runs (it was
/// started, and nothing stopped it before).
const Started = struct { pid: ?linux.pid_t = null, ran: bool = false };

fn startShell(setup: bool) Started {
    // Closed when the shell's program runs (close on exec); written to if
    // it cannot be.
    var told: [2]linux.fd_t = .{ -1, -1 };
    const have_pipe = linux.errno(linux.pipe2(&told, .{ .CLOEXEC = true })) == .SUCCESS;
    const rc = linux.fork();
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        else => |e| {
            print(sys.log_error ++ "dazzle: cannot start the shell: fork failed ({s})\n", .{@tagName(e)});
            if (have_pipe) {
                sys.close(told[0]);
                sys.close(told[1]);
            }
            return .{};
        },
    }
    if (rc != 0) {
        const pid: linux.pid_t = @intCast(rc);
        print("dazzle: started {s} (pid {d}) as uid {d}\n", .{ shell_path, pid, sys.user.uid });
        // Nothing read (the end closed by running it): it runs.
        var ran = true;
        if (have_pipe) {
            sys.close(told[1]);
            var byte: [1]u8 = undefined;
            while (true) {
                const n = linux.read(told[0], &byte, 1);
                if (linux.errno(n) == .INTR) continue;
                ran = linux.errno(n) == .SUCCESS and n == 0;
                break;
            }
            sys.close(told[0]);
        }
        return .{ .pid = pid, .ran = ran };
    }

    // The child. Its output goes to the kernel log: it inherits init's
    // /dev/kmsg descriptor, since only root may open that for writing.
    if (have_pipe) sys.close(told[0]);
    if (sys.kmsgFd()) |kmsg| {
        _ = linux.dup2(kmsg, 1);
        _ = linux.dup2(kmsg, 2);
    }
    sys.dropPrivileges() catch |err| {
        print(sys.log_warning ++ "dazzle: cannot drop privileges ({s}); not starting the shell\n", .{@errorName(err)});
        if (have_pipe) _ = linux.write(told[1], "x", 1);
        linux.exit(126);
    };
    const argv = [_:null]?[*:0]const u8{ shell_path, if (setup) "--setup" else null };
    const envp = [_:null]?[*:0]const u8{ "HOME=/", "USER=" ++ sys.user.name };
    const err = linux.errno(linux.execve(shell_path, &argv, &envp));
    print(sys.log_warning ++ "dazzle: cannot run {s} ({s})\n", .{ shell_path, @tagName(err) });
    if (have_pipe) _ = linux.write(told[1], "x", 1);
    linux.exit(127);
}

/// Waits for child processes, logging how the shell ends and restarting it.
/// Processes whose parent exits are re-parented to init, so this also
/// collects those.
fn reapForever(first_shell_pid: ?linux.pid_t, first_network_pid: ?linux.pid_t, first_bluetooth_pid: ?linux.pid_t, first_devices_pid: ?linux.pid_t, first_media_pid: ?linux.pid_t, first_sound_pid: ?linux.pid_t, first_speech_pid: ?linux.pid_t, first_system_pid: ?linux.pid_t, log_server_pid: ?linux.pid_t, card: storage.Boot, watchdog: *?trial.Watchdog) noreturn {
    var shell_pid = first_shell_pid;
    var network_pid = first_network_pid;
    var bluetooth_pid = first_bluetooth_pid;
    var devices_pid = first_devices_pid;
    var media_pid = first_media_pid;
    var sound_pid = first_sound_pid;
    var speech_pid = first_speech_pid;
    var system_pid = first_system_pid;
    while (true) {
        var status: u32 = 0;
        const rc = linux.wait4(-1, @ptrCast(&status), 0, null);
        if (shutdown.requested()) |kind| shutdown.now(kind, shell_pid);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            // No children left: wait for signals forever.
            .CHILD => {
                _ = linux.pause();
                continue;
            },
            else => continue,
        }
        const pid: linux.pid_t = @intCast(rc);
        if (pid == network_pid) {
            print("dazzle: network manager stopped (status 0x{x}); restarting it in 5 s\n", .{status});
            sys.sleepMs(5000);
            network_pid = network.start();
            continue;
        }
        if (pid == bluetooth_pid) {
            print("dazzle: Bluetooth manager stopped (status 0x{x}); restarting it in 5 s\n", .{status});
            sys.sleepMs(5000);
            bluetooth_pid = bluetooth.start();
            continue;
        }
        if (pid == devices_pid) {
            print("dazzle: device manager stopped (status 0x{x}); restarting it in 5 s\n", .{status});
            sys.sleepMs(5000);
            devices_pid = devices.start();
            continue;
        }
        if (pid == media_pid) {
            print("dazzle: media manager stopped (status 0x{x}); restarting it in 5 s\n", .{status});
            sys.sleepMs(5000);
            media_pid = media.start();
            continue;
        }
        if (pid == sound_pid) {
            print("dazzle: sound manager stopped (status 0x{x}); restarting it in 1 s\n", .{status});
            sys.sleepMs(1000);
            sound_pid = sound.start();
            continue;
        }
        if (pid == speech_pid) {
            print("dazzle: speech service stopped (status 0x{x}); restarting it in 5 s\n", .{status});
            sys.sleepMs(5000);
            speech_pid = speech.start();
            continue;
        }
        if (pid == system_pid) {
            print("dazzle: system manager stopped (status 0x{x}); restarting it in 5 s\n", .{status});
            sys.sleepMs(5000);
            // What it did meanwhile (setup, say) is on the card.
            const now = storage.state(card);
            system_pid = system.start(now.card, now.mounted, now.slot, now.setup_done, log_server_pid);
            continue;
        }
        if (watchdog.* != null and pid == watchdog.*.?.pid) {
            // Its feeder stopped: the watchdog still runs, so another must
            // take over within its timeout.
            watchdog.*.?.end();
            watchdog.* = null;
            if (linux.W.IFEXITED(status) and linux.W.EXITSTATUS(status) == trial.Watchdog.absent) continue;
            print(sys.log_warning ++ "dazzle: watchdog feeder stopped (status 0x{x}); restarting it\n", .{status});
            watchdog.* = trial.Watchdog.start();
            continue;
        }
        if (pid != shell_pid) continue;
        if (linux.W.IFEXITED(status)) {
            print(sys.log_error ++ "dazzle: shell exited with status {d}\n", .{linux.W.EXITSTATUS(status)});
        } else if (linux.W.IFSIGNALED(status)) {
            const sig: u8 = @truncate(@intFromEnum(linux.W.TERMSIG(status)));
            print(sys.log_error ++ "dazzle: shell killed by {s} (signal {d})\n", .{ sys.system.signalName(sig), sig });
        }
        print("dazzle: restarting the shell in 1 s\n", .{});
        sys.sleepMs(1000);
        shell_pid = startShell(!storage.state(card).setup_done).pid;
    }
}

test {
    _ = @import("logserver.zig");
    _ = @import("bootlog.zig");
    _ = @import("lastboot.zig");
    _ = @import("network.zig");
    _ = @import("bluetooth.zig");
    _ = @import("dhcp.zig");
    _ = @import("netconf.zig");
    _ = @import("devices.zig");
    _ = @import("media.zig");
    _ = @import("speech.zig");
    _ = @import("sound.zig");
    _ = @import("volume.zig");
    _ = @import("nl80211.zig");
    _ = @import("nat.zig");
    _ = @import("supplicant.zig");
    _ = @import("mkfs.zig");
    _ = @import("storage.zig");
    _ = @import("system.zig");
    _ = @import("slots.zig");
    _ = @import("trial.zig");
    _ = @import("update.zig");
    _ = @import("splash.zig");
    _ = @import("shutdown.zig");
}
