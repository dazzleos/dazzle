//! What the kernel said last time, if the system did not end properly
//! (it hung and the watchdog restarted it, or it crashed): the kernel
//! keeps its log in memory set aside for it (ramoops, which the device
//! trees have), and pstore gives it back after the restart. Its end is
//! logged, so the log server shows what happened.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");

const print = sys.print;

const dir = "/sys/fs/pstore";
/// How many of its last lines are logged.
const lines_logged = 40;

/// Logs the end of the last start's kernel log if it did not end by
/// restarting or turning off, and any crash the kernel recorded.
pub fn logIfCrashed() void {
    _ = sys.check(linux.mount("pstore", dir, "pstore", linux.MS.NOSUID | linux.MS.NODEV | linux.MS.NOEXEC, 0)) catch return;
    var buf: [16 * 1024]u8 = undefined;
    if (readEnd(dir ++ "/console-ramoops-0", &buf)) |console| if (!endedProperly(console)) {
        print(sys.log_warning ++ "dazzle: the last start did not restart or turn off (it hung, or crashed); its log ended:\n", .{});
        logLast(console);
    };
    // The kernel's own record of a crash (an oops, a panic): logged once.
    var crash_buf: [16 * 1024]u8 = undefined;
    if (readEnd(dir ++ "/dmesg-ramoops-0", &crash_buf)) |crash| {
        print(sys.log_warning ++ "dazzle: the kernel crashed last time:\n", .{});
        logLast(crash);
        _ = linux.unlink(dir ++ "/dmesg-ramoops-0");
    }
}

/// The end of a file (as much as fits in `buf`), read through to it.
fn readEnd(path: [*:0]const u8, buf: []u8) ?[]const u8 {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch return null;
    defer sys.close(fd);
    const half = buf.len / 2;
    var len: usize = 0;
    while (true) {
        // Full: the older half goes.
        if (len == buf.len) {
            @memcpy(buf[0..half], buf[half..]);
            len = half;
        }
        const rc = linux.read(fd, buf[len..].ptr, buf.len - len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        len += rc;
    }
    return if (len == 0) null else buf[0..len];
}

/// Whether a start's log ends with it restarting or turning off
/// (shutdown.zig says so last).
fn endedProperly(log: []const u8) bool {
    const tail = log[log.len -| 4096..];
    return std.mem.indexOf(u8, tail, "dazzle: restarting\n") != null or std.mem.indexOf(u8, tail, "dazzle: turning off\n") != null;
}

fn logLast(log: []const u8) void {
    var lines = lastLines(log, lines_logged);
    while (lines.next()) |line| print("dazzle: (last time) {s}\n", .{line});
}

/// The last `n` lines of `text` (fewer if it has fewer).
fn lastLines(text: []const u8, n: usize) std.mem.SplitIterator(u8, .scalar) {
    const trimmed = std.mem.trimEnd(u8, text, "\n");
    var start = trimmed.len;
    var count: usize = 0;
    while (start > 0) : (start -= 1) if (trimmed[start - 1] == '\n') {
        count += 1;
        if (count == n) break;
    };
    return std.mem.splitScalar(u8, trimmed[start..], '\n');
}

test "a start that restarted ended properly; one that hung did not" {
    try std.testing.expect(endedProperly("[ 1.0] a\n[ 2.0] dazzle: restarting\n[ 2.1] reboot: Restarting system\n"));
    try std.testing.expect(endedProperly("[ 2.0] dazzle: turning off\n"));
    try std.testing.expect(!endedProperly("[ 1.0] a\n[ 73.8] kete_vc4: too many files to wake for\n"));
}

test "the last lines" {
    var it = lastLines("one\ntwo\nthree\n", 2);
    try std.testing.expectEqualStrings("two", it.next().?);
    try std.testing.expectEqualStrings("three", it.next().?);
    try std.testing.expect(it.next() == null);
    var all = lastLines("one\ntwo", 5);
    try std.testing.expectEqualStrings("one", all.next().?);
    try std.testing.expectEqualStrings("two", all.next().?);
    try std.testing.expect(all.next() == null);
}
