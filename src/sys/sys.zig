//! Thin helpers over raw Linux system calls.
//!
//! Dazzle talks to the kernel directly through std.os.linux rather than
//! through a C library, so this module provides error mapping and a few
//! wrappers used throughout the program.
//!
//! * `network`: the network manager's protocol, shared by init, setup, settings and the shell
//! * `system`: the system manager's protocol, shared by init, setup and settings
//! * `media`: the media manager's protocol, shared by init and files
//! * `speech`: the speech service's protocol (dazzle-speech, src/speech, which init runs)
//! * `reader`: the screen reader's protocol (the shell's), and its setting
//! * `log`: reading the system log, shared by settings and the log server
//! * `apps`: reading and managing installed apps in /data/apps
//! * `gpio`, `i2c`, `serial`: Linux character device interfaces for the 40-pin header
//! * `shell`: the shell's IPC socket protocol (`/os/sockets/shell`)
//! * `files`: saving the user's files (numbered names, atomic writes)
//! * `archive`: tar and xz unpacking
//! * `v4l2`: Video4Linux2 ioctls for cameras and hardware video codecs
//! * `remote`: the remote control setting, written by settings and read by the shell

const std = @import("std");
const linux = std.os.linux;

pub const network = @import("network.zig");
pub const bluetooth = @import("bluetooth.zig");
pub const system = @import("system.zig");
pub const media = @import("media.zig");
pub const ipc = @import("ipc.zig");
pub const speech = @import("speech.zig");
pub const reader = @import("reader.zig");
pub const log = @import("log.zig");
pub const apps = @import("apps.zig");
pub const gpio = @import("gpio.zig");
pub const i2c = @import("i2c.zig");
pub const serial = @import("serial.zig");
pub const shell = @import("shell.zig");
pub const files = @import("files.zig");
pub const remote = @import("remote.zig");
pub const parental = @import("parental.zig");
pub const archive = @import("archive.zig");
pub const sandbox = @import("sandbox.zig");
pub const v4l2 = @import("v4l2.zig");
pub const evdev = @import("evdev.zig");

test {
    _ = network;
    _ = bluetooth;
    _ = system;
    _ = media;
    _ = ipc;
    _ = speech;
    _ = reader;
    _ = log;
    _ = apps;
    _ = gpio;
    _ = i2c;
    _ = serial;
    _ = shell;
    _ = files;
    _ = remote;
    _ = parental;
    _ = archive;
    _ = sandbox;
    _ = v4l2;
}

pub const Error = error{
    AccessDenied,
    NoDevice,
    NotFound,
    InvalidArgument,
    OutOfMemory,
    /// No room left where it is being written, which is not the same as
    /// no memory and does not send anyone to the same place to fix it.
    NoSpace,
    /// Mounted so that nothing can be written to it (/boot, and a drive
    /// someone brings).
    ReadOnly,
    /// A symbolic link where one is not followed, or a path through too
    /// many of them.
    SymbolicLink,
    /// A path that would leave the folder it is searched from, which is
    /// how the kernel refuses one under RESOLVE_BENEATH; or a rename from
    /// one filesystem to another.
    DifferentFilesystem,
    NotADirectory,
    IsADirectory,
    NameTooLong,
    /// This process, or the computer, has no descriptor left to give.
    TooManyFiles,
    /// The kernel has nothing to do this with: a feature it was built
    /// without, or a call it does not have.
    Unsupported,
    Busy,
    TimedOut,
    /// Something of that name is there already.
    Exists,
    Unexpected,
};

pub fn errorFromErrno(e: linux.E) Error {
    return switch (e) {
        .ACCES, .PERM => error.AccessDenied,
        .NODEV, .NXIO => error.NoDevice,
        .NOENT => error.NotFound,
        .INVAL => error.InvalidArgument,
        .NOMEM => error.OutOfMemory,
        .NOSPC, .DQUOT => error.NoSpace,
        .ROFS => error.ReadOnly,
        .LOOP => error.SymbolicLink,
        .XDEV => error.DifferentFilesystem,
        .NOTDIR => error.NotADirectory,
        .ISDIR => error.IsADirectory,
        .NAMETOOLONG => error.NameTooLong,
        .MFILE, .NFILE => error.TooManyFiles,
        .NOSYS => error.Unsupported,
        .BUSY => error.Busy,
        .TIME, .TIMEDOUT => error.TimedOut,
        .EXIST => error.Exists,
        else => error.Unexpected,
    };
}

/// Converts a raw syscall return value into an error union.
pub fn check(rc: usize) Error!usize {
    return switch (linux.errno(rc)) {
        .SUCCESS => rc,
        else => |e| errorFromErrno(e),
    };
}

pub fn open(path: [*:0]const u8, flags: linux.O) Error!linux.fd_t {
    return @intCast(try check(linux.open(path, flags, 0)));
}

pub fn close(fd: linux.fd_t) void {
    _ = linux.close(fd);
}

/// Sleeps on the monotonic clock.
///
/// On 32-bit ARM this uses clock_nanosleep_time64, as Dazzle's time
/// functions use the 64-bit time syscalls (the 32-bit ones, which
/// std.os.linux uses there, are in the kernel only for the standard
/// library: see kernel/dazzle.config's CONFIG_COMPAT_32BIT_TIME).
pub fn sleepMs(ms: u32) void {
    var ts: linux.kernel_timespec = .{
        .sec = ms / 1000,
        .nsec = @as(i64, ms % 1000) * std.time.ns_per_ms,
    };
    const sys_nr = if (@hasField(linux.SYS, "clock_nanosleep_time64"))
        linux.SYS.clock_nanosleep_time64
    else
        linux.SYS.clock_nanosleep;
    while (true) {
        const rc = linux.syscall4(sys_nr, @intFromEnum(linux.CLOCK.MONOTONIC), 0, @intFromPtr(&ts), @intFromPtr(&ts));
        if (linux.errno(rc) != .INTR) return;
    }
}

/// Sleeps for `us` microseconds.
pub fn sleepUs(us: u32) void {
    sleepNs(@as(u64, us) * std.time.ns_per_us, false);
}

/// Sleeps until `ns` on the monotonic clock (see `nowNs`).
pub fn sleepUntil(ns: u64) void {
    sleepNs(ns, true);
}

fn sleepNs(ns: u64, absolute: bool) void {
    var ts: linux.kernel_timespec = .{ .sec = @intCast(ns / std.time.ns_per_s), .nsec = @intCast(ns % std.time.ns_per_s) };
    const sys_nr = if (@hasField(linux.SYS, "clock_nanosleep_time64"))
        linux.SYS.clock_nanosleep_time64
    else
        linux.SYS.clock_nanosleep;
    const flags: usize = if (absolute) 1 else 0; // TIMER_ABSTIME
    while (true) {
        const rc = linux.syscall4(sys_nr, @intFromEnum(linux.CLOCK.MONOTONIC), flags, @intFromPtr(&ts), if (absolute) 0 else @intFromPtr(&ts));
        if (linux.errno(rc) != .INTR) return;
    }
}

/// Nanoseconds on the monotonic clock. Like sleepMs, uses the 64-bit time
/// syscall on 32-bit targets.
pub fn nowNs() u64 {
    const ts = clockTime(.MONOTONIC);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

/// The time of day: seconds since 1970 (counting from 1970 at boot until
/// the network manager sets the clock).
pub fn realtimeSec() i64 {
    return clockTime(.REALTIME).sec;
}

/// The time of day, in nanoseconds since 1970.
pub fn realtimeNs() i128 {
    const ts = clockTime(.REALTIME);
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}

/// Sets the time of day, to `ns` nanoseconds since 1970 (CAP_SYS_TIME).
pub fn setRealtimeNs(ns: i128) Error!void {
    const ts: linux.kernel_timespec = .{ .sec = @intCast(@divFloor(ns, std.time.ns_per_s)), .nsec = @intCast(@mod(ns, std.time.ns_per_s)) };
    const sys_nr = if (@hasField(linux.SYS, "clock_settime64"))
        linux.SYS.clock_settime64
    else
        linux.SYS.clock_settime;
    _ = try check(linux.syscall2(sys_nr, @intFromEnum(linux.CLOCK.REALTIME), @intFromPtr(&ts)));
}

/// Sets a file's access and modification times to `sec`.`nsec` (since
/// 1970): the file open as `fd` if `path` is null, otherwise `path`
/// (relative to `fd`, which may be AT.FDCWD).
pub fn setFileTimes(fd: linux.fd_t, path: ?[*:0]const u8, sec: i64, nsec: i64) Error!void {
    const times = [2]linux.kernel_timespec{ .{ .sec = sec, .nsec = nsec }, .{ .sec = sec, .nsec = nsec } };
    const sys_nr = if (@hasField(linux.SYS, "utimensat_time64"))
        linux.SYS.utimensat_time64
    else
        linux.SYS.utimensat;
    _ = try check(linux.syscall4(sys_nr, @as(usize, @bitCast(@as(isize, fd))), @intFromPtr(path), @intFromPtr(&times), 0));
}

/// A clock's time, by the 64-bit time syscall on 32-bit targets (the
/// kernel has no other: see sleepMs).
fn clockTime(clock: linux.CLOCK) linux.kernel_timespec {
    var ts: linux.kernel_timespec = .{ .sec = 0, .nsec = 0 };
    const sys_nr = if (@hasField(linux.SYS, "clock_gettime64"))
        linux.SYS.clock_gettime64
    else
        linux.SYS.clock_gettime;
    _ = linux.syscall2(sys_nr, @intFromEnum(clock), @intFromPtr(&ts));
    return ts;
}

test "no room left is not the computer being out of memory" {
    // /dev/full answers every write with ENOSPC, the one a full card
    // gives. It used to come back as OutOfMemory, so Software told anyone
    // whose card was full that there was not enough memory and sent them
    // looking in the wrong place.
    const fd = open("/dev/full", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }) catch return;
    defer close(fd);
    try std.testing.expectError(error.NoSpace, check(linux.write(fd, "x", 1)));
}

test "the time of day, and setting a file's times" {
    // Some time after this was written.
    try std.testing.expect(realtimeSec() > 1_700_000_000);
    try std.testing.expect(@divFloor(realtimeNs(), std.time.ns_per_s) >= realtimeSec() - 1);
    const name = "/tmp/dazzle-sys-times-test";
    const fd = try open(name, .{ .ACCMODE = .RDWR, .CREAT = true, .TRUNC = true, .CLOEXEC = true });
    defer {
        close(fd);
        _ = linux.unlink(name);
    }
    try setFileTimes(fd, null, 1_000_000_000, 5);
    var st: linux.Statx = undefined;
    _ = try check(linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .MTIME = true }, &st));
    try std.testing.expectEqual(@as(i64, 1_000_000_000), st.mtime.sec);
    try setFileTimes(linux.AT.FDCWD, name, 2_000_000_000, 0);
    _ = try check(linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .MTIME = true }, &st));
    try std.testing.expectEqual(@as(i64, 2_000_000_000), st.mtime.sec);
}

var kmsg_fd: ?linux.fd_t = null;

/// Sends `print` output to the kernel log (/dev/kmsg) instead of stderr.
/// The kernel still echoes it to the console, and the log server can then
/// serve init's messages together with the kernel's.
pub fn logToKmsg() void {
    kmsg_fd = open("/dev/kmsg", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }) catch null;
}

/// The kernel log descriptor `print` writes to, if any.
pub fn kmsgFd() ?linux.fd_t {
    return kmsg_fd;
}

/// Sends `print` output to the kernel log if stderr is /dev/kmsg, as it is
/// for programs started by init. (Opening /dev/kmsg for writing needs root;
/// an inherited descriptor does not.)
pub fn logToKmsgIfStderr() void {
    var stx: linux.Statx = undefined;
    const rc = linux.statx(2, "", linux.AT.EMPTY_PATH, .{ .TYPE = true }, &stx);
    if (linux.errno(rc) != .SUCCESS) return;
    // /dev/kmsg is character device 1:11.
    if (stx.mode & linux.S.IFMT == linux.S.IFCHR and stx.rdev_major == 1 and stx.rdev_minor == 11) kmsg_fd = 2;
}

/// Log levels, as the kernel log has them: start a message with one to
/// log it at that level (`print(sys.log_warning ++ "...", ...)`), so the
/// log's readers (Settings) can pick out what went wrong. Without one, a
/// message is a notice.
pub const log_error = "<3>";
pub const log_warning = "<4>";
pub const log_notice = "<5>";

/// Writes formatted text to the kernel log if `logToKmsg` was called,
/// otherwise to stderr (without the level).
pub fn print(comptime fmt: []const u8, args: anytype) void {
    const level = comptime logLevel(fmt);
    const text = fmt[level.len..];
    var buf: [512]u8 = undefined;
    const prefix = if (level.len > 0) level else log_notice;
    @memcpy(buf[0..prefix.len], prefix);
    const msg = std.fmt.bufPrint(buf[prefix.len..], text, args) catch blk: {
        const trunc = "...(truncated)\n";
        @memcpy(buf[buf.len - trunc.len ..], trunc);
        break :blk buf[prefix.len..];
    };
    if (kmsg_fd) |fd| {
        // Each write to /dev/kmsg is one log record.
        _ = linux.write(fd, &buf, prefix.len + msg.len);
        return;
    }
    var rest: []const u8 = msg;
    while (rest.len > 0) {
        const rc = linux.write(2, rest.ptr, rest.len);
        if (linux.errno(rc) != .SUCCESS) return;
        rest = rest[rc..];
    }
}

/// The level a message starts with ("<3>" and so on), if any.
fn logLevel(comptime fmt: []const u8) []const u8 {
    if (fmt.len >= 3 and fmt[0] == '<' and std.ascii.isDigit(fmt[1]) and fmt[2] == '>') return fmt[0..3];
    return "";
}

test "a message's level is what it starts with, else a notice" {
    try std.testing.expectEqualStrings("<3>", comptime logLevel(log_error ++ "dazzle-files: error: {s}\n"));
    try std.testing.expectEqualStrings("<4>", comptime logLevel(log_warning ++ "dazzle: cannot mount {s}\n"));
    // Words in a message do not make it one (nothing is guessed).
    try std.testing.expectEqualStrings("", comptime logLevel("dazzle: system: fork failed ({s})\n"));
    try std.testing.expectEqualStrings("", comptime logLevel("dazzle: mounted {s} at {s}\n"));
}

/// Dazzle has a single user, which everything but init runs as.
pub const user = struct {
    pub const uid: linux.uid_t = 1000;
    pub const gid: linux.gid_t = 1000;
    pub const name = "dazzle";
};

/// Switches a root process to the user: no supplementary groups, then the
/// group, then the user ID (after which the others cannot be changed).
pub fn dropPrivileges() Error!void {
    return dropPrivilegesKeeping(&.{});
}

/// Capabilities (see capability.h) a process can keep when it drops to the
/// user.
pub const Capability = enum(u5) {
    chown = 0,
    dac_override = 1,
    dac_read_search = 2,
    kill = 5,
    net_bind_service = 10,
    net_admin = 12,
    net_raw = 13,
    sys_admin = 21,
    sys_boot = 22,
    sys_time = 25,
    sys_nice = 23,
};

/// For a server: a client that hangs up before it has its answer must not
/// stop the server (writing to its socket then raises SIGPIPE, which would).
pub fn ignoreBrokenPipes() void {
    const ignore: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.IGN }, .mask = linux.sigemptyset(), .flags = 0 };
    _ = linux.sigaction(.PIPE, &ignore, null);
}

/// Like `dropPrivileges`, but keeps the given capabilities and no others.
pub fn dropPrivilegesKeeping(caps: []const Capability) Error!void {
    // First of all: no privileges beyond these, ever. A program run from
    // here on gets nothing from being setuid or from capabilities of its
    // own. It cannot be turned off again, and every child keeps it
    // through fork and exec, so the apps the shell starts have it too.
    _ = try check(linux.prctl(@intFromEnum(linux.PR.SET_NO_NEW_PRIVS), 1, 0, 0, 0));
    if (caps.len > 0) _ = try check(linux.prctl(@intFromEnum(linux.PR.SET_KEEPCAPS), 1, 0, 0, 0));
    const no_groups = [_]linux.gid_t{};
    _ = try check(linux.setgroups(0, &no_groups));
    _ = try check(linux.setgid(user.gid));
    _ = try check(linux.setuid(user.uid));
    // Without CONFIG_MULTIUSER the calls above are not even available;
    // make sure the switch really happened.
    if (linux.getuid() != user.uid or linux.geteuid() != user.uid) return error.Unexpected;
    if (caps.len == 0) return;

    // Keep only the wanted capabilities, and make them effective (changing
    // user clears the effective set).
    var mask: u32 = 0;
    for (caps) |c| mask |= @as(u32, 1) << @intFromEnum(c);
    const Header = extern struct { version: u32, pid: i32 };
    const Data = extern struct { effective: u32, permitted: u32, inheritable: u32 };
    var header: Header = .{ .version = 0x20080522, .pid = 0 }; // _LINUX_CAPABILITY_VERSION_3
    const data = [2]Data{ .{ .effective = mask, .permitted = mask, .inheritable = 0 }, .{ .effective = 0, .permitted = 0, .inheritable = 0 } };
    _ = try check(linux.syscall2(.capset, @intFromPtr(&header), @intFromPtr(&data)));
}

/// A child process, held by a handle on the process itself rather than by
/// its number. A number says which process only until the child is reaped,
/// and whoever started it need not be the one who reaps it: the shell
/// reaps every child it has, the store's downloads among them. Once a
/// child is reaped its number is free again, and signalling the number
/// would reach whatever process has since been given it. A handle cannot
/// go wrong that way: it means the one process for as long as it is held,
/// and nothing at all once that process has gone.
pub const Child = struct {
    /// The handle on the process: a pidfd, made with the child itself.
    fd: linux.fd_t,
    /// The child's number. For saying which process it is, and for
    /// matching what a reaper of every child hands back; never to
    /// signal by.
    pid: linux.pid_t,

    /// How a child ended.
    pub const Exit = union(enum) {
        /// It exited, with this status.
        code: u8,
        /// A signal ended it.
        signal: linux.SIG,
    };

    /// Starts a copy of this process, with a handle on it: the child in
    /// the process that started it, nothing in the child, so a caller
    /// reads
    ///
    ///     const child = (try sys.Child.start()) orelse doTheWork();
    ///
    /// The handle is made along with the process (clone3 and
    /// CLONE_PIDFD), so there is no moment in which the number is all
    /// there is.
    pub fn start() Error!?Child {
        // struct clone_args as it was first defined (the fields added
        // since are not wanted, so the kernel is given the first size).
        const Args = extern struct {
            flags: u64 align(8),
            pidfd: u64,
            child_tid: u64,
            parent_tid: u64,
            exit_signal: u64,
            stack: u64,
            stack_size: u64,
            tls: u64,
        };
        var fd: linux.fd_t = -1;
        // No stack of its own and the memory not shared: a fork, which
        // returns in both processes and 0 in the child. Still a child in
        // the ordinary way, so SIGCHLD comes when it ends and it can be
        // reaped as ever.
        var args: Args = .{
            .flags = linux.CLONE.PIDFD,
            .pidfd = @intFromPtr(&fd),
            .child_tid = 0,
            .parent_tid = 0,
            .exit_signal = @intFromEnum(linux.SIG.CHLD),
            .stack = 0,
            .stack_size = 0,
            .tls = 0,
        };
        const rc = try check(linux.syscall2(.clone3, @intFromPtr(&args), @sizeOf(Args)));
        if (rc == 0) return null;
        return .{ .fd = fd, .pid = @intCast(rc) };
    }

    /// Sends `sig` to the child, if it is still there to take it.
    pub fn signal(c: Child, sig: linux.SIG) void {
        _ = linux.pidfd_send_signal(c.fd, sig, null, 0);
    }

    /// Whether the child has ended. True once it has, whether or not it
    /// has been reaped: the handle goes on saying so.
    pub fn ended(c: Child) bool {
        var pfd = [_]linux.pollfd{.{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 }};
        return linux.poll(&pfd, 1, 0) == 1;
    }

    /// Waits for the child to end, and reaps it: how it ended, or nothing
    /// if something else reaped it first (only that reaper was told).
    pub fn wait(c: Child) ?Exit {
        var info: linux.siginfo_t = std.mem.zeroes(linux.siginfo_t);
        if (linux.errno(linux.waitid(.PIDFD, c.fd, &info, linux.W.EXITED, null)) != .SUCCESS) return null;
        if (info.fields.common.first.piduid.pid == 0) return null;
        const status = info.fields.common.second.sigchld.status;
        if (info.code == @intFromEnum(linux.CLD.EXITED)) return .{ .code = @truncate(@as(u32, @bitCast(status))) };
        return .{ .signal = @enumFromInt(@as(u32, @bitCast(status)) & 0x7f) };
    }

    /// Lets the handle go: the child itself is left as it is.
    pub fn release(c: *Child) void {
        if (c.fd >= 0) close(c.fd);
        c.fd = -1;
    }
};

test "a child is held by a handle, which says it has gone even to another reaper" {
    // Ends by itself.
    {
        var c = (try Child.start()) orelse linux.exit(7);
        defer c.release();
        try std.testing.expect(c.pid > 0);
        try std.testing.expectEqual(Child.Exit{ .code = 7 }, c.wait().?);
    }
    // Ended through the handle.
    {
        var c = (try Child.start()) orelse while (true) sleepMs(50);
        defer c.release();
        c.signal(.KILL);
        try std.testing.expectEqual(Child.Exit{ .signal = .KILL }, c.wait().?);
    }
    // Reaped by something else, as the shell reaps whatever child it has.
    // The handle still says the child has ended, and waiting on it waits
    // for nothing rather than for a process that is no longer there.
    {
        var c = (try Child.start()) orelse linux.exit(0);
        defer c.release();
        var status: u32 = 0;
        while (linux.errno(linux.wait4(-1, @ptrCast(&status), 0, null)) == .INTR) {}
        try std.testing.expect(c.ended());
        try std.testing.expect(c.wait() == null);
    }
    // The handle is the starter's own and no one else's: a process forked
    // from it has it too (the system manager is given the log server's
    // that way), but a program run with exec does not.
    {
        var c = (try Child.start()) orelse linux.exit(0);
        defer c.release();
        const fd_cloexec = 1;
        try std.testing.expect(try check(linux.fcntl(c.fd, linux.F.GETFD, 0)) & fd_cloexec != 0);
        _ = c.wait();
    }
}

test "dropping privileges refuses new ones first of all, and children keep it" {
    var c = (try Child.start()) orelse {
        // A test does not run as root, so the drop itself fails partway;
        // what matters is that the refusal is already in place by then,
        // and that it cannot be undone.
        dropPrivilegesKeeping(&.{}) catch {};
        const on = check(linux.prctl(@intFromEnum(linux.PR.GET_NO_NEW_PRIVS), 0, 0, 0, 0)) catch 0;
        if (on != 1) linux.exit(1);
        // A child of its own has it too, without asking.
        const grandchild = (Child.start() catch linux.exit(1)) orelse {
            const still = check(linux.prctl(@intFromEnum(linux.PR.GET_NO_NEW_PRIVS), 0, 0, 0, 0)) catch 0;
            linux.exit(if (still == 1) 0 else 1);
        };
        switch (grandchild.wait() orelse Child.Exit{ .code = 1 }) {
            .code => |code| linux.exit(code),
            .signal => linux.exit(1),
        }
    };
    defer c.release();
    try std.testing.expectEqual(Child.Exit{ .code = 0 }, c.wait().?);
}

/// The space on the filesystem holding `path`, in bytes, and its type.
pub const DiskSpace = struct { kind: u32, total: u64, free: u64 };

pub fn diskSpace(path: [*:0]const u8) ?DiskSpace {
    if (@sizeOf(usize) == 4) {
        // struct statfs64, as 32-bit ARM packs it (84 bytes).
        const Statfs64 = extern struct { kind: u32, bsize: u32, blocks: u64, bfree: u64, bavail: u64, files: u64, ffree: u64, fsid: [2]i32, namelen: u32, frsize: u32, flags: u32, spare: [4]u32 };
        var st: Statfs64 = undefined;
        _ = check(linux.syscall3(.statfs64, @intFromPtr(path), 84, @intFromPtr(&st))) catch return null;
        return .{ .kind = st.kind, .total = st.blocks * st.bsize, .free = st.bavail * st.bsize };
    }
    // struct statfs, with words for most fields.
    const Statfs = extern struct { kind: isize, bsize: isize, blocks: u64, bfree: u64, bavail: u64, files: u64, ffree: u64, fsid: [2]i32, namelen: isize, frsize: isize, flags: isize, spare: [4]isize };
    var st: Statfs = undefined;
    _ = check(linux.syscall2(.statfs, @intFromPtr(path), @intFromPtr(&st))) catch return null;
    const bsize: u64 = @intCast(st.bsize);
    return .{ .kind = @truncate(@as(usize, @bitCast(st.kind))), .total = st.blocks * bsize, .free = st.bavail * bsize };
}

test "disk space" {
    const root = diskSpace("/").?;
    try std.testing.expect(root.total > 0 and root.free <= root.total);
    try std.testing.expect(diskSpace("/nonexistent") == null);
}

/// Memory, in bytes: the system's, and the contiguous pool (CMA) the GPU's
/// buffers come from. Of the pool, free is what no buffer has: the kernel
/// lends what is free to the file cache meanwhile (/proc/meminfo counts
/// that as used), and takes it back for a buffer (see `meminfo`).
pub const Meminfo = struct { total: u64 = 0, available: u64 = 0, cma_total: u64 = 0, cma_free: u64 = 0 };

/// /proc/meminfo's figures, in bytes.
pub fn parseMeminfo(text: []const u8) Meminfo {
    var out: Meminfo = .{};
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        var fields = std.mem.tokenizeScalar(u8, line[colon + 1 ..], ' ');
        const kb = std.fmt.parseInt(u64, fields.next() orelse continue, 10) catch continue;
        const key = line[0..colon];
        const field: ?*u64 = if (std.mem.eql(u8, key, "MemTotal")) &out.total else if (std.mem.eql(u8, key, "MemAvailable")) &out.available else if (std.mem.eql(u8, key, "CmaTotal")) &out.cma_total else if (std.mem.eql(u8, key, "CmaFree")) &out.cma_free else null;
        if (field) |f| f.* = kb * 1024;
    }
    return out;
}

/// /proc/meminfo's figures now, or null if it cannot be read; the pool's
/// free memory what its buffers leave of it, as the kernel's CMA counts
/// them (`cma_dir`; /proc/meminfo's, if they cannot be read).
pub fn meminfo() ?Meminfo {
    var buf: [4096]u8 = undefined;
    var mi = parseMeminfo(readFile("/proc/meminfo", &buf) orelse return null);
    if (cmaAllocated(cma_dir)) |given| mi.cma_free = mi.cma_total -| given;
    return mi;
}

/// Where the kernel counts each CMA area's pages given out and back (with
/// CONFIG_CMA_SYSFS), a folder an area.
pub const cma_dir = "/sys/kernel/mm/cma";

/// The bytes given out of the CMA areas in `dir` (to buffers: not lent to
/// the file cache), or null if they cannot be read.
pub fn cmaAllocated(dir_path: [*:0]const u8) ?u64 {
    const dir = open(dir_path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }) catch return null;
    defer close(dir);
    var pages: u64 = 0;
    var areas: usize = 0;
    var dents: [1024]u8 align(8) = undefined;
    while (true) {
        const n = check(linux.getdents64(dir, &dents, dents.len)) catch break;
        if (n == 0) break;
        var at: usize = 0;
        while (at < n) {
            const reclen = std.mem.readInt(u16, dents[at + 16 ..][0..2], .little);
            const name = std.mem.sliceTo(dents[at + 19 .. at + reclen], 0);
            at += reclen;
            if (name.len == 0 or name[0] == '.') continue;
            const given = counter(dir_path, name, "alloc_pages_success") orelse continue;
            const back = counter(dir_path, name, "release_pages_success") orelse continue;
            pages += given -| back;
            areas += 1;
        }
    }
    if (areas == 0) return null;
    return pages * std.heap.pageSize();
}

/// A CMA area's counter (a number in a file of its folder).
fn counter(dir_path: [*:0]const u8, area: []const u8, name: []const u8) ?u64 {
    var path_buf: [256]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}/{s}", .{ std.mem.span(dir_path), area, name }, 0) catch return null;
    var buf: [32]u8 = undefined;
    const text = readFile(path, &buf) orelse return null;
    return std.fmt.parseInt(u64, std.mem.trim(u8, text, " \n"), 10) catch null;
}

test "the CMA areas' pages given out (and back), in bytes" {
    var root_buf: [64]u8 = undefined;
    const root = try std.fmt.bufPrintSentinel(&root_buf, "/tmp/dazzle-cma-test-{d}", .{linux.getpid()}, 0);
    _ = linux.mkdir(root, 0o755);
    defer files.removeTree(root);
    // Two areas: 30 pages out and 10 back; 5 out.
    for ([_][]const u8{ "reserved", "linux,cma" }, [_][2][]const u8{ .{ "30\n", "10\n" }, .{ "5\n", "0\n" } }) |area, counts| {
        var dir_buf: [128]u8 = undefined;
        const dir = try std.fmt.bufPrintSentinel(&dir_buf, "{s}/{s}", .{ root, area }, 0);
        _ = linux.mkdir(dir, 0o755);
        for ([_][]const u8{ "alloc_pages_success", "release_pages_success" }, counts) |name, text| {
            var path_buf: [160]u8 = undefined;
            try files.writeNew(try std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ dir, name }, 0), text);
        }
    }
    try std.testing.expectEqual(@as(?u64, 25 * std.heap.pageSize()), cmaAllocated(root));
    // None there: not known.
    try std.testing.expect(cmaAllocated("/nonexistent") == null);
}

/// Reads a small file (such as a sysfs attribute) into `buf`. Returns null
/// if it cannot be read.
pub fn readFile(path: [*:0]const u8, buf: []u8) ?[]const u8 {
    const fd = open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch return null;
    defer close(fd);
    const n = check(linux.read(fd, buf.ptr, buf.len)) catch return null;
    return buf[0..n];
}

/// Reads a whole file into memory from `gpa`.
pub fn readFileAlloc(gpa: std.mem.Allocator, path: [*:0]const u8, max_size: usize) ![]u8 {
    const fd = try open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    defer close(fd);
    var stx: linux.Statx = undefined;
    _ = try check(linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .SIZE = true }, &stx));
    if (stx.size > max_size) return error.OutOfMemory;
    const buf = try gpa.alloc(u8, @intCast(stx.size));
    errdefer gpa.free(buf);
    var at: usize = 0;
    while (at < buf.len) {
        const n = try check(linux.read(fd, buf[at..].ptr, buf.len - at));
        if (n == 0) return error.Unexpected;
        at += n;
    }
    return buf;
}

/// Where Dazzle's fonts are, shared by every program.
pub const fonts_dir = "/os/fonts";

/// The path of the font file `name`: in /os/fonts, or (run elsewhere, as on
/// Raspberry Pi OS) beside the running program.
pub fn fontFile(buf: []u8, name: []const u8) [:0]const u8 {
    const shared = std.mem.printSentinel(buf, "{s}/{s}", .{ fonts_dir, name }, 0) catch return fonts_dir;
    if (linux.errno(linux.access(shared, linux.F_OK)) == .SUCCESS) return shared;
    return appFile(buf, name) catch shared;
}

/// The path of language pack `code`'s file `name` ("ja", "ja.dict"), if
/// the pack is installed.
pub fn packFile(buf: []u8, code: []const u8, name: []const u8) ?[:0]const u8 {
    const path = std.mem.printSentinel(buf, "{s}/dazzle-language-{s}/{s}", .{ system.apps_dir, code, name }, 0) catch return null;
    if (linux.errno(linux.access(path, linux.F_OK)) != .SUCCESS) return null;
    return path;
}

/// The path of a file in the running program's own directory. Each app
/// lives in a directory of its own with the assets it needs (besides the
/// shared fonts in /os/fonts).
pub fn appFile(buf: []u8, name: []const u8) ![:0]const u8 {
    var exe: [512]u8 = undefined;
    const n = try check(linux.readlink("/proc/self/exe", &exe, exe.len));
    const dir = std.fs.path.dirname(exe[0..n]) orelse "/";
    return std.mem.printSentinel(buf, "{s}/{s}", .{ dir, name }, 0) catch error.OutOfMemory;
}
