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
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, report(crash), "\n"), '\n');
        while (lines.next()) |line| print("dazzle: (last time) {s}\n", .{line});
        _ = linux.unlink(dir ++ "/dmesg-ramoops-0");
    }
}

/// The end of a file (as much as fits in `buf`).
fn readEnd(path: [*:0]const u8, buf: []u8) ?[]const u8 {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch return null;
    defer sys.close(fd);
    var st: linux.Statx = undefined;
    _ = sys.check(linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .SIZE = true }, &st)) catch return null;
    const start = st.size -| buf.len;
    var len: usize = 0;
    while (len < buf.len) {
        const rc = linux.pread(fd, buf[len..].ptr, buf.len - len, @intCast(start + len));
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        len += rc;
    }
    return if (len == 0) null else buf[0..len];
}

/// A crash record's report: from its first "cut here" (where the kernel
/// starts saying what went wrong), or its last lines if it has none.
fn report(crash: []const u8) []const u8 {
    const start = std.mem.indexOf(u8, crash, "8<--- cut here") orelse std.mem.indexOf(u8, crash, "------------[ cut here ]") orelse return lastLines(crash, lines_logged).buffer;
    return crash[std.mem.lastIndexOfScalar(u8, crash[0..start], '\n') orelse 0 ..];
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

test "a file's end: its last bytes when it is bigger than the buffer, all of it when not" {
    const name = "/tmp/dazzle-lastboot-test";
    const fd: linux.fd_t = @intCast(try sys.check(linux.open(name, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o600)));
    defer _ = linux.unlink(name);
    var data: [100]u8 = undefined;
    for (&data, 0..) |*b, i| b.* = @intCast(i);
    _ = try sys.check(linux.write(fd, &data, data.len));
    sys.close(fd);
    var small: [30]u8 = undefined;
    try std.testing.expectEqualSlices(u8, data[70..], readEnd(name, &small).?);
    var big: [256]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &data, readEnd(name, &big).?);
    try std.testing.expect(readEnd("/tmp/dazzle-lastboot-none", &big) == null);
}

test "a crash record's report starts where the kernel says what went wrong" {
    const crash = "Panic#1 Part1\n<6>[ 1.0] usb 1-1: hub\n<1>[ 2.0] 8<--- cut here ---\n<1>[ 2.0] Unable to handle kernel paging request\n<0>[ 2.1] Kernel panic\n";
    try std.testing.expect(std.mem.startsWith(u8, std.mem.trimStart(u8, report(crash), "\n"), "<1>[ 2.0] 8<--- cut here"));
    try std.testing.expect(std.mem.endsWith(u8, report(crash), "Kernel panic\n"));
    // None: its last lines (here, all of them).
    try std.testing.expectEqualStrings("a\nb\nc", report("a\nb\nc"));
}
