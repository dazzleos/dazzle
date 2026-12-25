//! Landlock: a program bounds the files it may reach, for itself.
//!
//! A process asks the kernel to allow it a few places and nothing else,
//! and the bound holds for the program it goes on to run and for every
//! child after that. It needs no privilege, and there is no undoing it,
//! so a program can give up what it will never need before it reaches
//! anything it does not trust.
//!
//! The shell uses it on the apps, which are the part of the computer
//! Dazzle did not write: what one may reach is `holdApp`, in the
//! shell, since that is where an app's own folder is known.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

/// What may be done in a place. The kernel refuses a ruleset that speaks
/// of a right it does not know, so `handledBy` says which of these the
/// kernel at hand has.
pub const Access = struct {
    pub const execute = 1 << 0;
    pub const write_file = 1 << 1;
    pub const read_file = 1 << 2;
    pub const read_dir = 1 << 3;
    pub const remove_dir = 1 << 4;
    pub const remove_file = 1 << 5;
    pub const make_char = 1 << 6;
    pub const make_dir = 1 << 7;
    pub const make_reg = 1 << 8;
    pub const make_sock = 1 << 9;
    pub const make_fifo = 1 << 10;
    pub const make_block = 1 << 11;
    pub const make_sym = 1 << 12;
    /// Landlock 2: moving or linking out of one place into another.
    pub const refer = 1 << 13;
    /// Landlock 3: emptying a file that is already open.
    pub const truncate = 1 << 14;
    /// Landlock 5: ioctl on a device (the GPU's, a keyboard's).
    pub const ioctl_dev = 1 << 15;

    /// Reading a place, and running what is in it.
    pub const reading = execute | read_file | read_dir;
    /// Making, changing and removing what is in a place (`refer` and
    /// `truncate` come with the versions that know them).
    pub const writing = write_file | remove_dir | remove_file |
        make_char | make_dir | make_reg | make_sock | make_fifo | make_block | make_sym;
    /// A device: read and written, and asked things an ioctl asks.
    pub const device = read_file | write_file | read_dir | ioctl_dev;
};

/// A place, and what may be done in it. The place may be a directory,
/// and then everything beneath it, or a single file.
pub const Allowance = struct { path: [*:0]const u8, access: u64 };

/// Which Landlock this kernel has, or nothing if it has none (it was
/// left out of the build, or it is not among the modules turned on).
pub fn version() ?u32 {
    const create_ruleset_version = 1;
    const rc = linux.syscall3(.landlock_create_ruleset, 0, 0, create_ruleset_version);
    if (linux.errno(rc) != .SUCCESS) return null;
    return @intCast(rc);
}

/// Every file right `abi` knows. A ruleset must name the rights it
/// handles, and anything it leaves unhandled stays allowed everywhere,
/// so this names them all and the allowances give them back.
fn handledBy(abi: u32) u64 {
    var all: u64 = Access.reading | Access.writing;
    if (abi >= 2) all |= Access.refer;
    if (abi >= 3) all |= Access.truncate;
    if (abi >= 5) all |= Access.ioctl_dev;
    return all;
}

/// Holds this process to `allowed`, and with it the program it runs next
/// and every child after that: no file outside those places can be
/// opened at all, and inside them only as each allowance says. Rights
/// the kernel does not know are dropped from the allowances, so an older
/// Landlock bounds what it can and allows the rest.
///
/// It cannot be undone, and it cannot be loosened later: a second call
/// only narrows what the first allowed.
pub fn holdTo(allowed: []const Allowance) sys.Error!void {
    const abi = version() orelse return error.Unsupported;
    const handled = handledBy(abi);
    const RulesetAttr = extern struct {
        handled_access_fs: u64 align(8),
        handled_access_net: u64 = 0,
        scoped: u64 = 0,
    };
    // Only as much of it as this kernel knows: the size says which.
    const attr_len: usize = if (abi >= 6) @sizeOf(RulesetAttr) else if (abi >= 4) 16 else 8;
    var attr: RulesetAttr = .{ .handled_access_fs = handled };
    const ruleset: linux.fd_t = @intCast(try sys.check(linux.syscall3(.landlock_create_ruleset, @intFromPtr(&attr), attr_len, 0)));
    defer sys.close(ruleset);

    // struct landlock_path_beneath_attr, which the kernel packs: the
    // descriptor sits right after the rights, with no gap.
    const PathBeneath = extern struct {
        allowed_access: u64 align(4),
        parent_fd: i32,
    };
    comptime std.debug.assert(@sizeOf(PathBeneath) == 12);
    const rule_path_beneath = 1;
    for (allowed) |a| {
        // A place that is not there is not an error: a drive may not be
        // mounted, and an app may never have been given a folder.
        const fd = sys.open(a.path, .{ .ACCMODE = .RDONLY, .PATH = true, .CLOEXEC = true }) catch continue;
        defer sys.close(fd);
        var beneath: PathBeneath = .{ .allowed_access = a.access & handled, .parent_fd = fd };
        if (beneath.allowed_access == 0) continue;
        _ = try sys.check(linux.syscall4(.landlock_add_rule, @bitCast(@as(isize, ruleset)), rule_path_beneath, @intFromPtr(&beneath), 0));
    }
    _ = try sys.check(linux.prctl(@intFromEnum(linux.PR.SET_NO_NEW_PRIVS), 1, 0, 0, 0));
    _ = try sys.check(linux.syscall2(.landlock_restrict_self, @bitCast(@as(isize, ruleset)), 0));
}

test "a program held to a place cannot reach outside it" {
    if (version() == null) return error.SkipZigTest;
    var root_buf: [64]u8 = undefined;
    const root = try std.fmt.bufPrintSentinel(&root_buf, "/tmp/dazzle-sandbox-test-{d}", .{linux.getpid()}, 0);
    _ = linux.mkdir(root, 0o755);
    defer _ = linux.rmdir(root);
    var in_buf: [96]u8 = undefined;
    var out_buf: [96]u8 = undefined;
    const in_dir = try std.fmt.bufPrintSentinel(&in_buf, "{s}/its own", .{root}, 0);
    const out_dir = try std.fmt.bufPrintSentinel(&out_buf, "{s}/another's", .{root}, 0);
    for ([_][:0]const u8{ in_dir, out_dir }) |d| _ = linux.mkdir(d.ptr, 0o755);
    defer for ([_][:0]const u8{ in_dir, out_dir }) |d| {
        _ = linux.rmdir(d.ptr);
    };
    var in_file_buf: [128]u8 = undefined;
    var out_file_buf: [128]u8 = undefined;
    const in_file = try std.fmt.bufPrintSentinel(&in_file_buf, "{s}/f", .{in_dir}, 0);
    const out_file = try std.fmt.bufPrintSentinel(&out_file_buf, "{s}/f", .{out_dir}, 0);
    for ([_][:0]const u8{ in_file, out_file }) |f| {
        // With a mode of its own: `sys.open` makes a file no one can read.
        const fd: linux.fd_t = @intCast(try sys.check(linux.open(f.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644)));
        sys.close(fd);
    }
    defer for ([_][:0]const u8{ in_file, out_file }) |f| {
        _ = linux.unlink(f.ptr);
    };

    // It cannot be undone, so the holding happens in a child.
    var c = (try sys.Child.start()) orelse {
        holdTo(&.{.{ .path = in_dir.ptr, .access = Access.read_file | Access.read_dir }}) catch linux.exit(2);
        // Its own: still there. Another's: as if it were not.
        const mine = sys.open(in_file.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch linux.exit(3);
        sys.close(mine);
        if (sys.open(out_file.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true })) |fd| {
            sys.close(fd);
            linux.exit(4);
        } else |err| if (err != error.AccessDenied) linux.exit(5);
        // Its own, but written: the holding allowed reading alone.
        if (sys.open(in_file.ptr, .{ .ACCMODE = .WRONLY, .CLOEXEC = true })) |fd| {
            sys.close(fd);
            linux.exit(6);
        } else |err| if (err != error.AccessDenied) linux.exit(7);
        linux.exit(0);
    };
    defer c.release();
    try std.testing.expectEqual(sys.Child.Exit{ .code = 0 }, c.wait().?);
}
